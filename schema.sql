-- Enable necessary extensions
CREATE EXTENSION IF NOT EXISTS "uuid-ossp";
CREATE EXTENSION IF NOT EXISTS "citext";

-- Create Custom Enum Types
CREATE TYPE user_role AS ENUM ('customer', 'merchant', 'admin', 'support');
CREATE TYPE order_status AS ENUM ('pending', 'processing', 'shipped', 'delivered', 'cancelled', 'refunded');

-- =========================================================================
-- TABLES
-- =========================================================================

-- 1. Users Table
CREATE TABLE users (
    user_id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
    email citext UNIQUE NOT NULL,
    password_hash VARCHAR(255) NOT NULL,
    role user_role NOT NULL DEFAULT 'customer',
    preferences JSONB DEFAULT '{"theme": "system", "notifications": {"email": true, "sms": false}}'::jsonb,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT CURRENT_TIMESTAMP,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT CURRENT_TIMESTAMP
);

-- Indexes for Users Table
CREATE INDEX idx_users_preferences_notifications ON users USING gin ((preferences -> 'notifications'));
CREATE INDEX idx_users_admins ON users (role) WHERE role = 'admin';


-- 2. Products Table
CREATE TABLE products (
    product_id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
    sku VARCHAR(50) UNIQUE NOT NULL,
    name VARCHAR(255) NOT NULL,
    description TEXT,
    price NUMERIC(12, 2) NOT NULL CHECK (price >= 0),
    tags TEXT[] DEFAULT '{}',
    metadata JSONB,
    search_vector tsvector GENERATED ALWAYS AS (
        to_tsvector('english', coalesce(name, '') || ' ' || coalesce(description, ''))
    ) STORED,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT CURRENT_TIMESTAMP
);

-- Indexes for Products Table
CREATE INDEX idx_products_tags ON products USING GIN (tags);
CREATE INDEX idx_products_search ON products USING GIN (search_vector);


-- 3. Orders Table (Partitioned by Range on order_date)
CREATE TABLE orders (
    order_id UUID DEFAULT uuid_generate_v4(),
    user_id UUID NOT NULL,
    status order_status NOT NULL DEFAULT 'pending',
    total_amount NUMERIC(12, 2) NOT NULL CHECK (total_amount >= 0),
    order_date TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT CURRENT_TIMESTAMP,
    PRIMARY KEY (order_id, order_date)
) PARTITION BY RANGE (order_date);

-- Partitions for 2026
CREATE TABLE orders_2026_q1 PARTITION OF orders
    FOR VALUES FROM ('2026-01-01 00:00:00+00') TO ('2026-04-01 00:00:00+00');

CREATE TABLE orders_2026_q2 PARTITION OF orders
    FOR VALUES FROM ('2026-04-01 00:00:00+00') TO ('2026-07-01 00:00:00+00');

CREATE TABLE orders_2026_q3 PARTITION OF orders
    FOR VALUES FROM ('2026-07-01 00:00:00+00') TO ('2026-10-01 00:00:00+00');

CREATE TABLE orders_2026_q4 PARTITION OF orders
    FOR VALUES FROM ('2026-10-01 00:00:00+00') TO ('2027-01-01 00:00:00+00');
	
	
CREATE TABLE sales.customers (
    customer_id INT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    first_name VARCHAR(100) NOT NULL,
    last_name VARCHAR(100) NOT NULL,
    email VARCHAR(255) UNIQUE NOT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT CURRENT_TIMESTAMP
);


-- 4. Order Items Table
CREATE TABLE order_items (
    order_item_id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
    order_id UUID NOT NULL,
    order_date TIMESTAMP WITH TIME ZONE NOT NULL,
    product_id UUID REFERENCES products(product_id),
    quantity INT NOT NULL CHECK (quantity > 0),
    unit_price NUMERIC(12, 2) NOT NULL,
    discount NUMERIC(5, 2) DEFAULT 0.00 CHECK (discount BETWEEN 0.00 AND 100.00),
    FOREIGN KEY (order_id, order_date) REFERENCES orders(order_id, order_date) ON DELETE CASCADE
);

-- Index for Order Items Table
CREATE INDEX idx_order_items_order_id ON order_items(order_id);


-- =========================================================================
-- VIEWS & MATERIALIZED VIEWS
-- =========================================================================

-- 1. Standard View: Nested Order Details in JSON format
CREATE OR REPLACE VIEW view_order_details AS
WITH aggregated_items AS (
    SELECT 
        oi.order_id,
        jsonb_agg(
            jsonb_build_object(
                'item_id', oi.order_item_id,
                'product_name', p.name,
                'sku', p.sku,
                'quantity', oi.quantity,
                'unit_price', oi.unit_price,
                'discount', oi.discount,
                'final_item_price', round((oi.unit_price * oi.quantity) * (1 - oi.discount / 100.0), 2)
            )
        ) AS items_list
    FROM order_items oi
    JOIN products p ON oi.product_id = p.product_id
    GROUP BY oi.order_id
)
SELECT 
    o.order_id,
    o.order_date,
    o.status AS order_status,
    o.total_amount,
    jsonb_build_object(
        'user_id', u.user_id,
        'email', u.email,
        'role', u.role
    ) AS customer,
    coalesce(ai.items_list, '[]'::jsonb) AS items
FROM orders o
JOIN users u ON o.user_id = u.user_id
LEFT JOIN aggregated_items ai ON o.order_id = ai.order_id;


-- 2. Materialized View: Customer Lifetime Value (LTV) Analytics
CREATE MATERIALIZED VIEW mv_customer_analytics_dashboard AS
WITH customer_order_stats AS (
    SELECT 
        user_id,
        COUNT(order_id) AS total_orders,
        SUM(total_amount) AS lifetime_spend,
        AVG(total_amount) AS average_order_value,
        MIN(order_date) AS first_order_date,
        MAX(order_date) AS most_recent_order_date
    FROM orders
    WHERE status NOT IN ('cancelled', 'refunded')
    GROUP BY user_id
),
ranked_customers AS (
    SELECT 
        user_id,
        lifetime_spend,
        DENSE_RANK() OVER (ORDER BY lifetime_spend DESC) AS spending_rank,
        ROUND(
            (lifetime_spend / SUM(lifetime_spend) OVER ()) * 100, 
            2
        ) AS pct_of_total_revenue
    FROM customer_order_stats
)
SELECT 
    u.user_id,
    u.email,
    cos.total_orders,
    cos.lifetime_spend,
    ROUND(cos.average_order_value, 2) AS average_order_value,
    cos.first_order_date,
    cos.most_recent_order_date,
    rc.spending_rank,
    rc.pct_of_total_revenue,
    CASE 
        WHEN rc.spending_rank <= 10 THEN 'VIP (Top 10)'
        WHEN rc.pct_of_total_revenue > 2.0 THEN 'High Value'
        WHEN cos.total_orders > 5 THEN 'Repeat Customer'
        ELSE 'Casual Buyer'
    END AS customer_cohort
FROM users u
JOIN customer_order_stats cos ON u.user_id = cos.user_id
JOIN ranked_customers rc ON u.user_id = rc.user_id
WITH DATA;

-- Create unique index to support CONCURRENT refreshes
CREATE UNIQUE INDEX idx_mv_customer_analytics_user ON mv_customer_analytics_dashboard (user_id);