-- ============================================
-- DATABASE FUNCTIONS
-- ============================================

-- Function to update the updated_at timestamp
CREATE OR REPLACE FUNCTION update_updated_at_column()
RETURNS TRIGGER AS $$
BEGIN
    NEW.updated_at = CURRENT_TIMESTAMP;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

-- Function to generate order number
CREATE OR REPLACE FUNCTION generate_order_number()
RETURNS VARCHAR(50) AS $$
DECLARE
    new_order_number VARCHAR(50);
    counter INTEGER;
BEGIN
    SELECT COUNT(*) + 1 INTO counter FROM orders;
    new_order_number := 'ORD-' || TO_CHAR(CURRENT_DATE, 'YYYYMMDD') || '-' || LPAD(counter::TEXT, 6, '0');
    RETURN new_order_number;
END;
$$ LANGUAGE plpgsql;

-- Function to calculate order total
CREATE OR REPLACE FUNCTION calculate_order_total(p_order_id INTEGER)
RETURNS NUMERIC(10, 2) AS $$
DECLARE
    total NUMERIC(10, 2);
BEGIN
    SELECT COALESCE(SUM(subtotal), 0)
    INTO total
    FROM order_items
    WHERE order_id = p_order_id;

    RETURN total;
END;
$$ LANGUAGE plpgsql;

-- Function to get product average rating
CREATE OR REPLACE FUNCTION get_product_avg_rating(p_product_id INTEGER)
RETURNS NUMERIC(3, 2) AS $$
DECLARE
    avg_rating NUMERIC(3, 2);
BEGIN
    SELECT COALESCE(ROUND(AVG(rating)::NUMERIC, 2), 0)
    INTO avg_rating
    FROM reviews
    WHERE product_id = p_product_id;

    RETURN avg_rating;
END;
$$ LANGUAGE plpgsql;

-- Function to check product availability
CREATE OR REPLACE FUNCTION check_product_availability(
    p_product_id INTEGER,
    p_quantity INTEGER
)
RETURNS BOOLEAN AS $$
DECLARE
    available_stock INTEGER;
    is_active BOOLEAN;
BEGIN
    SELECT stock_quantity, is_active
    INTO available_stock, is_active
    FROM products
    WHERE product_id = p_product_id;

    IF NOT FOUND THEN
        RETURN FALSE;
    END IF;

    RETURN is_active AND available_stock >= p_quantity;
END;
$$ LANGUAGE plpgsql;

-- Function to get user's total spent
CREATE OR REPLACE FUNCTION get_user_total_spent(p_user_id INTEGER)
RETURNS NUMERIC(10, 2) AS $$
DECLARE
    total_spent NUMERIC(10, 2);
BEGIN
    SELECT COALESCE(SUM(total_amount), 0)
    INTO total_spent
    FROM orders
    WHERE user_id = p_user_id
    AND status IN ('delivered', 'shipped');

    RETURN total_spent;
END;
$$ LANGUAGE plpgsql;

-- Function to get user's order count
CREATE OR REPLACE FUNCTION get_user_order_count(p_user_id INTEGER)
RETURNS INTEGER AS $$
DECLARE
    order_count INTEGER;
BEGIN
    SELECT COUNT(*)
    INTO order_count
    FROM orders
    WHERE user_id = p_user_id;

    RETURN order_count;
END;
$$ LANGUAGE plpgsql;

-- Function to search products (full-text search)
CREATE OR REPLACE FUNCTION search_products(search_query TEXT)
RETURNS TABLE (
    product_id INTEGER,
    name VARCHAR(200),
    description TEXT,
    price NUMERIC(10, 2),
    rank REAL
) AS $$
BEGIN
    RETURN QUERY
    SELECT
        p.product_id,
        p.name,
        p.description,
        p.price,
        ts_rank(
            to_tsvector('english', p.name || ' ' || COALESCE(p.description, '')),
            plainto_tsquery('english', search_query)
        ) AS rank
    FROM products p
    WHERE
        to_tsvector('english', p.name || ' ' || COALESCE(p.description, ''))
        @@ plainto_tsquery('english', search_query)
        AND p.is_active = TRUE
    ORDER BY rank DESC;
END;
$$ LANGUAGE plpgsql;

-- Function to get product profit margin
CREATE OR REPLACE FUNCTION calculate_profit_margin(p_product_id INTEGER)
RETURNS NUMERIC(5, 2) AS $$
DECLARE
    product_price NUMERIC(10, 2);
    product_cost NUMERIC(10, 2);
    margin NUMERIC(5, 2);
BEGIN
    SELECT price, cost_price
    INTO product_price, product_cost
    FROM products
    WHERE product_id = p_product_id;

    IF product_cost IS NULL OR product_cost = 0 THEN
        RETURN NULL;
    END IF;

    margin := ((product_price - product_cost) / product_price) * 100;
    RETURN ROUND(margin, 2);
END;
$$ LANGUAGE plpgsql;

-- Function to get low stock products
CREATE OR REPLACE FUNCTION get_low_stock_products(threshold INTEGER DEFAULT 10)
RETURNS TABLE (
    product_id INTEGER,
    name VARCHAR(200),
    sku VARCHAR(50),
    stock_quantity INTEGER
) AS $$
BEGIN
    RETURN QUERY
    SELECT
        p.product_id,
        p.name,
        p.sku,
        p.stock_quantity
    FROM products p
    WHERE p.stock_quantity < threshold
    AND p.is_active = TRUE
    ORDER BY p.stock_quantity ASC;
END;
$$ LANGUAGE plpgsql;

-- Function to get top selling products
CREATE OR REPLACE FUNCTION get_top_selling_products(
    limit_count INTEGER DEFAULT 10,
    days_back INTEGER DEFAULT 30
)
RETURNS TABLE (
    product_id INTEGER,
    product_name VARCHAR(200),
    total_quantity_sold BIGINT,
    total_revenue NUMERIC
) AS $$
BEGIN
    RETURN QUERY
    SELECT
        p.product_id,
        p.name,
        SUM(oi.quantity)::BIGINT AS total_quantity_sold,
        SUM(oi.subtotal) AS total_revenue
    FROM products p
    INNER JOIN order_items oi ON p.product_id = oi.product_id
    INNER JOIN orders o ON oi.order_id = o.order_id
    WHERE o.created_at >= CURRENT_DATE - days_back
    AND o.status NOT IN ('cancelled')
    GROUP BY p.product_id, p.name
    ORDER BY total_quantity_sold DESC
    LIMIT limit_count;
END;
$$ LANGUAGE plpgsql;

-- Function to calculate order statistics for a date range
CREATE OR REPLACE FUNCTION get_order_statistics(
    start_date DATE,
    end_date DATE
)
RETURNS TABLE (
    total_orders BIGINT,
    total_revenue NUMERIC,
    average_order_value NUMERIC,
    completed_orders BIGINT,
    cancelled_orders BIGINT
) AS $$
BEGIN
    RETURN QUERY
    SELECT
        COUNT(*)::BIGINT AS total_orders,
        COALESCE(SUM(o.total_amount), 0) AS total_revenue,
        COALESCE(AVG(o.total_amount), 0) AS average_order_value,
        COUNT(CASE WHEN o.status = 'delivered' THEN 1 END)::BIGINT AS completed_orders,
        COUNT(CASE WHEN o.status = 'cancelled' THEN 1 END)::BIGINT AS cancelled_orders
    FROM orders o
    WHERE o.created_at::DATE BETWEEN start_date AND end_date;
END;
$$ LANGUAGE plpgsql;

-- Function to get customer lifetime value
CREATE OR REPLACE FUNCTION get_customer_lifetime_value(p_user_id INTEGER)
RETURNS TABLE (
    total_orders INTEGER,
    total_spent NUMERIC,
    average_order_value NUMERIC,
    first_order_date TIMESTAMP,
    last_order_date TIMESTAMP,
    customer_since_days INTEGER
) AS $$
BEGIN
    RETURN QUERY
    SELECT
        COUNT(*)::INTEGER AS total_orders,
        COALESCE(SUM(o.total_amount), 0) AS total_spent,
        COALESCE(AVG(o.total_amount), 0) AS average_order_value,
        MIN(o.created_at) AS first_order_date,
        MAX(o.created_at) AS last_order_date,
        EXTRACT(DAY FROM CURRENT_TIMESTAMP - MIN(o.created_at))::INTEGER AS customer_since_days
    FROM orders o
    WHERE o.user_id = p_user_id
    AND o.status NOT IN ('cancelled');
END;
$$ LANGUAGE plpgsql;

-- Function to validate and sanitize email
CREATE OR REPLACE FUNCTION validate_email(email_address TEXT)
RETURNS BOOLEAN AS $$
BEGIN
    RETURN email_address ~* '^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$';
END;
$$ LANGUAGE plpgsql IMMUTABLE;

-- Function to get category hierarchy (recursive)
CREATE OR REPLACE FUNCTION get_category_hierarchy(p_category_id INTEGER)
RETURNS TABLE (
    category_id INTEGER,
    name VARCHAR(100),
    level INTEGER,
    path TEXT
) AS $$
BEGIN
    RETURN QUERY
    WITH RECURSIVE category_tree AS (
        SELECT
            c.category_id,
            c.name,
            c.parent_category_id,
            1 AS level,
            c.name::TEXT AS path
        FROM categories c
        WHERE c.category_id = p_category_id

        UNION ALL

        SELECT
            c.category_id,
            c.name,
            c.parent_category_id,
            ct.level + 1,
            ct.path || ' > ' || c.name
        FROM categories c
        INNER JOIN category_tree ct ON c.parent_category_id = ct.category_id
    )
    SELECT
        ct.category_id,
        ct.name,
        ct.level,
        ct.path
    FROM category_tree ct
    ORDER BY ct.level;
END;
$$ LANGUAGE plpgsql;
