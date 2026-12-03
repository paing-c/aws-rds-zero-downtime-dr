BEGIN;

UPDATE public.sales_orders
SET status = CASE status WHEN 'pending' THEN 'paid' ELSE 'fulfilled' END
WHERE order_id IN (
    SELECT order_id
    FROM public.sales_orders
    WHERE status IN ('pending', 'paid')
    ORDER BY ordered_at, order_id
    LIMIT 6
);

INSERT INTO public.sales_orders (customer_id, product_id, quantity, unit_price, status)
SELECT sale.customer_id, sale.product_id, sale.quantity, p.unit_price, sale.status
FROM (VALUES (1, 2, 2, 'paid'), (3, 4, 1, 'pending'), (5, 1, 3, 'paid'),
             (6, 5, 1, 'pending'), (2, 3, 2, 'paid')) AS sale(customer_id, product_id, quantity, status)
JOIN public.products AS p ON p.product_id = sale.product_id;

COMMIT;
