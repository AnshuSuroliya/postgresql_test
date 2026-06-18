CREATE OR REPLACE PROCEDURE create_user(
    p_username VARCHAR(50),
    p_email VARCHAR(100),
    p_password TEXT,
    p_first_name VARCHAR(50),
    p_last_name VARCHAR(50),
    p_role user_role DEFAULT 'customer'
)
LANGUAGE plpgsql
AS $$
DECLARE
    v_user_id INTEGER;
BEGIN
    -- Validate email format
    IF NOT validate_email(p_email) THEN
        RAISE EXCEPTION 'Invalid email format: %', p_email;
    END IF;

    -- Insert user
    INSERT INTO users (username, email, password_hash, first_name, last_name, role)
    VALUES (p_username, p_email, crypt(p_password, gen_salt('bf')), p_first_name, p_last_name, p_role)
    RETURNING user_id INTO v_user_id;

    -- If customer role, create customer record
    IF p_role = 'customer' THEN
        INSERT INTO customers (user_id) VALUES (v_user_id);
    END IF;

    RAISE NOTICE 'User created successfully with ID: %', v_user_id;
END;
$$;

-- Procedure to place an order
CREATE OR REPLACE PROCEDURE place_order(
    p_user_id INTEGER,
    p_items JSONB,
    p_billing_address_id INTEGER,
    p_shipping_address_id INTEGER,
    p_payment_method payment_method,
    OUT p_order_id INTEGER
)
LANGUAGE plpgsql
AS $$
DECLARE
    v_order_number VARCHAR(50);
    v_item JSONB;
    v_product_id INTEGER;
    v_quantity INTEGER;
    v_unit_price NUMERIC(10, 2);
    v_subtotal NUMERIC(10, 2);
    v_total_amount NUMERIC(10, 2) := 0;
    v_product_available BOOLEAN;
BEGIN
    -- Generate order number
    v_order_number := generate_order_number();

    -- Create order
    INSERT INTO orders (
        user_id, order_number, total_amount, billing_address_id,
        shipping_address_id, payment_method, status
    )
    VALUES (
        p_user_id, v_order_number, 0, p_billing_address_id,
        p_shipping_address_id, p_payment_method, 'pending'
    )
    RETURNING order_id INTO p_order_id;

    -- Process each item
    FOR v_item IN SELECT * FROM jsonb_array_elements(p_items)
    LOOP
        v_product_id := (v_item->>'product_id')::INTEGER;
        v_quantity := (v_item->>'quantity')::INTEGER;

        -- Check product availability
        v_product_available := check_product_availability(v_product_id, v_quantity);

        IF NOT v_product_available THEN
            RAISE EXCEPTION 'Product % is not available in requested quantity', v_product_id;
        END IF;

        -- Get current price
        SELECT price INTO v_unit_price
        FROM products
        WHERE product_id = v_product_id;

        v_subtotal := v_unit_price * v_quantity;

        -- Insert order item
        INSERT INTO order_items (order_id, product_id, quantity, unit_price, subtotal)
        VALUES (p_order_id, v_product_id, v_quantity, v_unit_price, v_subtotal);

        -- Update product stock
        UPDATE products
        SET stock_quantity = stock_quantity - v_quantity
        WHERE product_id = v_product_id;

        v_total_amount := v_total_amount + v_subtotal;
    END LOOP;

    -- Update order total
    UPDATE orders
    SET total_amount = v_total_amount
    WHERE order_id = p_order_id;

    RAISE NOTICE 'Order placed successfully. Order ID: %, Order Number: %', p_order_id, v_order_number;
END;
$$;

-- Procedure to cancel order
CREATE OR REPLACE PROCEDURE cancel_order(
    p_order_id INTEGER,
    p_reason TEXT DEFAULT NULL
)
LANGUAGE plpgsql
AS $$
DECLARE
    v_current_status order_status;
    v_item RECORD;
BEGIN
    -- Get current order status
    SELECT status INTO v_current_status
    FROM orders
    WHERE order_id = p_order_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Order % not found', p_order_id;
    END IF;

    -- Check if order can be cancelled
    IF v_current_status IN ('shipped', 'delivered', 'cancelled') THEN
        RAISE EXCEPTION 'Order % cannot be cancelled. Current status: %', p_order_id, v_current_status;
    END IF;

    -- Restore product stock
    FOR v_item IN
        SELECT product_id, quantity
        FROM order_items
        WHERE order_id = p_order_id
    LOOP
        UPDATE products
        SET stock_quantity = stock_quantity + v_item.quantity
        WHERE product_id = v_item.product_id;
    END LOOP;

    -- Update order status
    UPDATE orders
    SET status = 'cancelled',
        notes = COALESCE(notes || ' | ', '') || 'Cancelled: ' || COALESCE(p_reason, 'No reason provided')
    WHERE order_id = p_order_id;

    RAISE NOTICE 'Order % cancelled successfully', p_order_id;
END;
$$;

-- Procedure to update product stock
CREATE OR REPLACE PROCEDURE update_product_stock(
    p_product_id INTEGER,
    p_quantity_change INTEGER,
    p_reason VARCHAR(100) DEFAULT NULL,
    p_user_id INTEGER DEFAULT NULL
)
LANGUAGE plpgsql
AS $$
DECLARE
    v_previous_quantity INTEGER;
    v_new_quantity INTEGER;
BEGIN
    -- Get current stock
    SELECT stock_quantity INTO v_previous_quantity
    FROM products
    WHERE product_id = p_product_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Product % not found', p_product_id;
    END IF;

    v_new_quantity := v_previous_quantity + p_quantity_change;

    IF v_new_quantity < 0 THEN
        RAISE EXCEPTION 'Insufficient stock. Current: %, Requested change: %', v_previous_quantity, p_quantity_change;
    END IF;

    -- Update product stock
    UPDATE products
    SET stock_quantity = v_new_quantity
    WHERE product_id = p_product_id;

    -- Log the change
    INSERT INTO inventory_log (
        product_id, quantity_change, previous_quantity,
        new_quantity, reason, created_by
    )
    VALUES (
        p_product_id, p_quantity_change, v_previous_quantity,
        v_new_quantity, p_reason, p_user_id
    );

    RAISE NOTICE 'Stock updated for product %. Previous: %, New: %', p_product_id, v_previous_quantity, v_new_quantity;
END;
$$;

-- Procedure to process order shipment
CREATE OR REPLACE PROCEDURE process_shipment(
    p_order_id INTEGER
)
LANGUAGE plpgsql
AS $$
DECLARE
    v_current_status order_status;
BEGIN
    SELECT status INTO v_current_status
    FROM orders
    WHERE order_id = p_order_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Order % not found', p_order_id;
    END IF;

    IF v_current_status != 'processing' THEN
        RAISE EXCEPTION 'Order % cannot be shipped. Current status: %', p_order_id, v_current_status;
    END IF;

    UPDATE orders
    SET status = 'shipped',
        shipped_at = CURRENT_TIMESTAMP
    WHERE order_id = p_order_id;

    RAISE NOTICE 'Order % marked as shipped', p_order_id;
END;
$$;

-- Procedure to mark order as delivered
CREATE OR REPLACE PROCEDURE mark_order_delivered(
    p_order_id INTEGER
)
LANGUAGE plpgsql
AS $$
DECLARE
    v_current_status order_status;
    v_user_id INTEGER;
    v_order_amount NUMERIC(10, 2);
BEGIN
    SELECT status, user_id, total_amount
    INTO v_current_status, v_user_id, v_order_amount
    FROM orders
    WHERE order_id = p_order_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Order % not found', p_order_id;
    END IF;

    IF v_current_status != 'shipped' THEN
        RAISE EXCEPTION 'Order % cannot be marked as delivered. Current status: %', p_order_id, v_current_status;
    END IF;

    UPDATE orders
    SET status = 'delivered',
        delivered_at = CURRENT_TIMESTAMP
    WHERE order_id = p_order_id;

    -- Award loyalty points (1 point per dollar spent)
    UPDATE customers
    SET loyalty_points = loyalty_points + FLOOR(v_order_amount)
    WHERE user_id = v_user_id;

    RAISE NOTICE 'Order % marked as delivered', p_order_id;
END;
$$;

-- Procedure to add product review
CREATE OR REPLACE PROCEDURE add_product_review(
    p_product_id INTEGER,
    p_user_id INTEGER,
    p_rating INTEGER,
    p_title VARCHAR(200),
    p_comment TEXT
)
LANGUAGE plpgsql
AS $$
DECLARE
    v_has_purchased BOOLEAN;
BEGIN
    -- Validate rating
    IF p_rating < 1 OR p_rating > 5 THEN
        RAISE EXCEPTION 'Rating must be between 1 and 5';
    END IF;

    -- Check if user has purchased this product
    SELECT EXISTS(
        SELECT 1
        FROM order_items oi
        INNER JOIN orders o ON oi.order_id = o.order_id
        WHERE oi.product_id = p_product_id
        AND o.user_id = p_user_id
        AND o.status = 'delivered'
    ) INTO v_has_purchased;

    -- Insert review
    INSERT INTO reviews (
        product_id, user_id, rating, title,
        comment, is_verified_purchase
    )
    VALUES (
        p_product_id, p_user_id, p_rating, p_title,
        p_comment, v_has_purchased
    )
    ON CONFLICT (product_id, user_id)
    DO UPDATE SET
        rating = EXCLUDED.rating,
        title = EXCLUDED.title,
        comment = EXCLUDED.comment,
        updated_at = CURRENT_TIMESTAMP;

    RAISE NOTICE 'Review added for product %', p_product_id;
END;
$$;

-- Procedure to cleanup old audit logs
CREATE OR REPLACE PROCEDURE cleanup_old_audit_logs(
    p_days_to_keep INTEGER DEFAULT 365
)
LANGUAGE plpgsql
AS $$
DECLARE
    v_deleted_count INTEGER;
BEGIN
    DELETE FROM audit_log
    WHERE changed_at < CURRENT_TIMESTAMP - (p_days_to_keep || ' days')::INTERVAL;

    GET DIAGNOSTICS v_deleted_count = ROW_COUNT;

    RAISE NOTICE 'Deleted % old audit log entries', v_deleted_count;
END;
$$;

-- Procedure to bulk update product prices
CREATE OR REPLACE PROCEDURE bulk_update_prices(
    p_category_id INTEGER,
    p_percentage_change NUMERIC
)
LANGUAGE plpgsql
AS $$
DECLARE
    v_updated_count INTEGER;
BEGIN
    UPDATE products
    SET price = price * (1 + p_percentage_change / 100)
    WHERE category_id = p_category_id
    AND is_active = TRUE;

    GET DIAGNOSTICS v_updated_count = ROW_COUNT;

    RAISE NOTICE 'Updated prices for % products in category %', v_updated_count, p_category_id;
END;
$$;

-- Procedure to deactivate inactive users
CREATE OR REPLACE PROCEDURE deactivate_inactive_users(
    p_inactive_days INTEGER DEFAULT 365
)
LANGUAGE plpgsql
AS $$
DECLARE
    v_deactivated_count INTEGER;
BEGIN
    UPDATE users
    SET is_active = FALSE
    WHERE last_login < CURRENT_TIMESTAMP - (p_inactive_days || ' days')::INTERVAL
    AND is_active = TRUE
    AND role = 'customer';

    GET DIAGNOSTICS v_deactivated_count = ROW_COUNT;

    RAISE NOTICE 'Deactivated % inactive users', v_deactivated_count;
END;
$$;
