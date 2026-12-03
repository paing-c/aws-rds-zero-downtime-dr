BEGIN;

CREATE TABLE IF NOT EXISTS public.customers (
    customer_id integer PRIMARY KEY,
    name text NOT NULL,
    email text NOT NULL UNIQUE,
    city text NOT NULL
);

CREATE TABLE IF NOT EXISTS public.products (
    product_id integer PRIMARY KEY,
    sku text NOT NULL UNIQUE,
    name text NOT NULL,
    unit_price numeric(10, 2) NOT NULL CHECK (unit_price > 0)
);

CREATE TABLE IF NOT EXISTS public.sales_orders (
    order_id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    customer_id integer NOT NULL REFERENCES public.customers,
    product_id integer NOT NULL REFERENCES public.products,
    quantity integer NOT NULL CHECK (quantity > 0),
    unit_price numeric(10, 2) NOT NULL CHECK (unit_price > 0),
    status text NOT NULL CHECK (status IN ('pending', 'paid', 'fulfilled', 'cancelled')),
    ordered_at timestamptz NOT NULL DEFAULT now()
);

INSERT INTO public.customers (customer_id, name, email, city) VALUES
    (1, 'Maya Chen', 'maya.chen@example.com', 'Boston'),
    (2, 'Eli Carter', 'eli.carter@example.com', 'Providence'),
    (3, 'Sofia Rivera', 'sofia.rivera@example.com', 'New York'),
    (4, 'Noah Kim', 'noah.kim@example.com', 'Newark'),
    (5, 'Amina Brooks', 'amina.brooks@example.com', 'Hartford'),
    (6, 'Lucas Silva', 'lucas.silva@example.com', 'Philadelphia')
ON CONFLICT (customer_id) DO NOTHING;

INSERT INTO public.products (product_id, sku, name, unit_price) VALUES
    (1, 'MUG-350', 'Ceramic travel mug', 18.50),
    (2, 'BAG-018', 'Canvas tote bag', 12.00),
    (3, 'NTB-A5', 'A5 hardcover notebook', 9.75),
    (4, 'PEN-004', 'Gel pen set', 6.40),
    (5, 'BOT-750', 'Insulated water bottle', 24.90)
ON CONFLICT (product_id) DO NOTHING;

INSERT INTO public.sales_orders
    (order_id, customer_id, product_id, quantity, unit_price, status, ordered_at)
SELECT md5('seed-order-' || n)::uuid,
       1 + (n * 5 % 6),
       p.product_id,
       1 + (n % 4),
       p.unit_price,
       CASE WHEN n <= 36 THEN 'fulfilled'
            WHEN n <= 48 THEN 'paid'
            WHEN n <= 57 THEN 'pending'
            ELSE 'cancelled' END,
       TIMESTAMPTZ '2025-01-06 13:00:00+00' + n * INTERVAL '47 minutes'
FROM generate_series(1, 60) AS seed(n)
JOIN public.products AS p ON p.product_id = 1 + (n % 5)
ON CONFLICT (order_id) DO NOTHING;

COMMIT;
