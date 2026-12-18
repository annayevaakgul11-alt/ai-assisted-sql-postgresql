-- AI-assisted SQL | Retail analytics workshop
-- Run the entire file in a fresh PostgreSQL session. Temporary objects only.
BEGIN;
SET LOCAL search_path = pg_temp, pg_catalog;

CREATE TEMP TABLE customers (customer_id int PRIMARY KEY, customer_name text, email text);
CREATE TEMP TABLE suppliers (supplier_id int PRIMARY KEY, supplier_name text);
CREATE TEMP TABLE employees (employee_id int PRIMARY KEY, employee_name text);
CREATE TEMP TABLE products (product_id int PRIMARY KEY, product_name text, supplier_id int REFERENCES suppliers);
CREATE TEMP TABLE orders (
  order_id int PRIMARY KEY, customer_id int REFERENCES customers,
  employee_id int REFERENCES employees, ordered_on date, status text
);
CREATE TEMP TABLE order_items (
  order_id int REFERENCES orders, product_id int REFERENCES products,
  qty int CHECK (qty > 0), price numeric(10,2), unit_cost numeric(10,2),
  PRIMARY KEY (order_id, product_id)
);
CREATE TEMP TABLE payments (payment_id int PRIMARY KEY, order_id int REFERENCES orders, amount numeric(10,2));
CREATE TEMP TABLE inventory (product_id int PRIMARY KEY REFERENCES products, on_hand int, reorder_at int);

INSERT INTO customers VALUES
 (1,'Mira','mira@example.com'), (2,'Sam','sam@example.com'),
 (3,'M.',' MIRA@example.com '), (4,'Ada',NULL), (5,'Ira',NULL);
INSERT INTO suppliers VALUES (1,'Lake'),(2,'Hill');
INSERT INTO employees VALUES (1,'Alex'),(2,'Nina');
INSERT INTO products VALUES (1,'Serum',1),(2,'Soap',1),(3,'Cream',2),(4,'Mask',2);
INSERT INTO inventory VALUES (1,4,5),(2,6,6),(3,12,4),(4,0,2);
INSERT INTO orders VALUES
 (101,1,1,'2026-01-07','completed'), (102,2,2,'2026-01-22','completed'),
 (103,3,1,'2026-02-12','cancelled'), (104,1,2,'2026-03-15','completed'),
 (105,2,1,'2026-04-02','completed');
INSERT INTO order_items VALUES
 (101,1,2,20,12),(101,2,1,10,4),(102,3,2,15,9),
 (103,4,9,5,2),(104,2,3,10,4),(104,1,1,20,12),(105,3,1,15,9);
INSERT INTO payments VALUES (1,101,30),(2,101,20),(3,102,30),(4,104,50),(5,105,15);

CREATE TEMP VIEW sales AS
SELECT o.order_id, o.ordered_on, o.employee_id, i.product_id, i.qty,
       i.qty*i.price AS revenue, i.qty*(i.price-i.unit_cost) AS profit
FROM orders o JOIN order_items i USING (order_id)
WHERE o.status='completed';

CREATE TEMP TABLE checks (exercise int, result text);

-- 01 Monthly revenue
-- Show completed sales for every month from January to April, including empty months.
-- Grouping only existing transactions omits February. Generate the calendar first.
CREATE TEMP VIEW q01 AS
SELECT m::date AS month_start, coalesce(sum(s.revenue),0) AS total
FROM generate_series(timestamp '2026-01-01', timestamp '2026-04-01',
                     interval '1 month') AS cal(m)
LEFT JOIN sales s ON s.ordered_on >= m AND s.ordered_on < m + interval '1 month'
GROUP BY m ORDER BY m;
SELECT * FROM q01;
-- January is 50 + 30. February has only a cancelled order. The four totals are 80, 0, 50 and 15.
DO $test$
BEGIN
  IF (SELECT array_agg(total ORDER BY month_start)=ARRAY[80,0,50,15]::numeric[] FROM q01) IS NOT TRUE THEN RAISE EXCEPTION 'Check 1 failed'; END IF;
END $test$;
INSERT INTO checks VALUES (1, 'PASS');

-- 02 Best sellers by units
-- List products sold, ordered by units sold. Include current stock.
-- Counting lines misses quantities. One soap line contains three units.
CREATE TEMP VIEW q02 AS
SELECT p.product_id, p.product_name, sum(s.qty) AS units, i.on_hand
FROM sales s JOIN products p USING (product_id)
JOIN inventory i USING (product_id)
GROUP BY p.product_id, p.product_name, i.on_hand
ORDER BY units DESC, p.product_id;
SELECT * FROM q02;
-- Soap leads with 4 units. Serum and cream each sold 3.
DO $test$
BEGIN
  IF (SELECT array_agg(units ORDER BY product_id)=ARRAY[3,4,3]::bigint[] FROM q02) IS NOT TRUE THEN RAISE EXCEPTION 'Check 2 failed'; END IF;
END $test$;
INSERT INTO checks VALUES (2, 'PASS');

-- 03 Customers without completed orders
-- Include customers who only cancelled.
-- Filtering on status in WHERE removes the unmatched rows. Restrict the match in ON.
CREATE TEMP VIEW q03 AS
SELECT c.customer_id, c.customer_name
FROM customers c LEFT JOIN orders o
  ON c.customer_id=o.customer_id AND o.status='completed'
WHERE o.order_id IS NULL ORDER BY c.customer_id;
SELECT * FROM q03;
-- Customer 3 cancelled. Customers 4 and 5 never ordered.
DO $test$
BEGIN
  IF (SELECT array_agg(customer_id ORDER BY customer_id)=ARRAY[3,4,5] FROM q03) IS NOT TRUE THEN RAISE EXCEPTION 'Check 3 failed'; END IF;
END $test$;
INSERT INTO checks VALUES (3, 'PASS');

-- 04 Possible duplicate accounts
-- Flag repeated emails regardless of case and surrounding spaces.
-- Raw grouping misses a spelling variant and groups missing emails together. Flag matches for review only.
CREATE TEMP VIEW q04 AS
SELECT lower(trim(email)) AS address, count(*) AS accounts
FROM customers WHERE nullif(trim(email),'') IS NOT NULL
GROUP BY lower(trim(email)) HAVING count(*)>1;
SELECT * FROM q04;
-- One address matches two accounts. Two NULL values do not identify a person.
DO $test$
BEGIN
  IF (SELECT count(*)=1 AND min(address)='mira@example.com' AND min(accounts)=2 FROM q04) IS NOT TRUE THEN RAISE EXCEPTION 'Check 4 failed'; END IF;
END $test$;
INSERT INTO checks VALUES (4, 'PASS');

-- 05 Ranking with ties
-- Compare both ranking methods for all products, including unsold stock.
-- ROW_NUMBER separates ties. Start from the catalog to keep products without sales.
CREATE TEMP VIEW q05 AS
SELECT p.product_name, coalesce(q.units,0) AS units,
       rank() OVER (ORDER BY coalesce(q.units,0) DESC) AS r,
       dense_rank() OVER (ORDER BY coalesce(q.units,0) DESC) AS dr
FROM products p LEFT JOIN q02 q USING (product_id)
ORDER BY units DESC, p.product_name;
SELECT * FROM q05;
-- Mask ranks fourth with RANK and third with DENSE_RANK.
DO $test$
BEGIN
  IF (SELECT array_agg(r ORDER BY units DESC)=ARRAY[1,2,2,4]::bigint[] AND array_agg(dr ORDER BY units DESC)=ARRAY[1,2,2,3]::bigint[] FROM q05) IS NOT TRUE THEN RAISE EXCEPTION 'Check 5 failed'; END IF;
END $test$;
INSERT INTO checks VALUES (5, 'PASS');

-- 06 Month-over-month change
-- Calculate percentage growth. Leave it undefined after a zero month.
-- March would divide by zero. Use NULLIF and label the result as a percentage.
CREATE TEMP VIEW q06 AS
WITH history AS (
  SELECT *, lag(total) OVER (ORDER BY month_start) AS previous FROM q01
)
SELECT month_start, total, previous,
       round(100*(total-previous)/nullif(previous,0),2) AS growth_pct
FROM history ORDER BY month_start;
SELECT * FROM q06;
-- January lacks a prior month. February drops 100%. March has no valid denominator. April drops 70%.
DO $test$
BEGIN
  IF (SELECT array_agg(growth_pct ORDER BY month_start)=ARRAY[NULL,-100,NULL,-70]::numeric[] FROM q06) IS NOT TRUE THEN RAISE EXCEPTION 'Check 6 failed'; END IF;
END $test$;
INSERT INTO checks VALUES (6, 'PASS');

-- 07 Cumulative revenue
-- Calculate the running sales total in calendar order.
-- Without ordering, every row shows the full period. An explicit frame makes the accumulation clear.
CREATE TEMP VIEW q07 AS
SELECT month_start, sum(total) OVER (
  ORDER BY month_start ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
) AS running_total FROM q01 ORDER BY month_start;
SELECT * FROM q07;
-- Totals rise from 80 to 145 and stay flat in February.
DO $test$
BEGIN
  IF (SELECT array_agg(running_total ORDER BY month_start)=ARRAY[80,80,130,145]::numeric[] FROM q07) IS NOT TRUE THEN RAISE EXCEPTION 'Check 7 failed'; END IF;
END $test$;
INSERT INTO checks VALUES (7, 'PASS');

-- 08 Gross profit by supplier
-- Compare gross profit and margin by supplier using historical costs.
-- An average of line margins weights small and large sales equally. Divide total profit by total revenue per supplier.
CREATE TEMP VIEW q08 AS
WITH totals AS (
  SELECT p.supplier_id, sum(s.revenue) AS sales_usd, sum(s.profit) AS gross
  FROM sales s JOIN products p USING (product_id) GROUP BY p.supplier_id
)
SELECT supplier_name, sales_usd, gross,
       round(100*gross/nullif(sales_usd,0),2) AS margin_pct
FROM totals JOIN suppliers USING (supplier_id) ORDER BY gross DESC;
SELECT * FROM q08;
-- Lake earns 48 on 100. Hill earns 18 on 45. Combined gross profit is 66.
DO $test$
BEGIN
  IF (SELECT array_agg(gross ORDER BY supplier_name)=ARRAY[18,48]::numeric[] AND array_agg(margin_pct ORDER BY supplier_name)=ARRAY[40,48]::numeric[] FROM q08) IS NOT TRUE THEN RAISE EXCEPTION 'Check 8 failed'; END IF;
END $test$;
INSERT INTO checks VALUES (8, 'PASS');

-- Deliberately wrong demonstration. Expect four rows and two inflated sums.
SELECT order_id, count(*) AS joined_rows, sum(revenue) AS billed, sum(amount) AS paid
FROM sales JOIN payments USING (order_id)
WHERE order_id=101 GROUP BY order_id;

-- 09 Reconcile sales and payments
-- Compare billed and paid amounts per completed order. Keep unpaid orders.
-- The two independent one-to-many relationships multiply the rows. Even a zero balance can hide two inflated totals.
CREATE TEMP VIEW q09 AS
WITH bills AS (
  SELECT order_id, sum(revenue) AS billed FROM sales GROUP BY order_id
), receipts AS (
  SELECT order_id, sum(amount) AS paid FROM payments GROUP BY order_id
)
SELECT order_id, billed, coalesce(paid,0) AS paid,
       billed-coalesce(paid,0) AS balance
FROM bills LEFT JOIN receipts USING (order_id) ORDER BY order_id;
SELECT * FROM q09;
-- Order 101 returns 50 billed and 50 paid. All four orders reconcile to 145. As a follow-up, remove payment 5 from the fixture and predict the new balance before adjusting the test.
DO $test$
BEGIN
  IF (SELECT count(*)=4 AND sum(billed)=145 AND sum(paid)=145 AND bool_and(balance=0) AND max(billed) FILTER (WHERE order_id=101)=50 FROM q09) IS NOT TRUE THEN RAISE EXCEPTION 'Check 9 failed'; END IF;
END $test$;
INSERT INTO checks VALUES (9, 'PASS');

CREATE TEMP TABLE order_probe AS
SELECT g AS id, date '2025-01-01'+(g % 1000) AS ordered_on
FROM generate_series(1,100000) AS seq(g);
ANALYZE order_probe;
CREATE INDEX probe_date_idx ON order_probe(ordered_on);
ANALYZE order_probe;
EXPLAIN (ANALYZE, BUFFERS) SELECT count(*) FROM order_probe
WHERE to_char(ordered_on,'YYYY-MM-DD')='2026-01-07';
EXPLAIN (ANALYZE, BUFFERS) SELECT count(*) AS matches FROM order_probe
WHERE ordered_on=date '2026-01-07';

-- 10 Read a query plan
-- Find orders on a single date. Compare the two plans on the same indexed table.
-- The script generates 100,000 synthetic orders over 1,000 dates and indexes ordered_on. Formatting every date can prevent an ordinary date index from serving as a search condition. Compare the scan type, Index Cond, rows filtered out and buffers in both EXPLAIN (ANALYZE, BUFFERS) outputs. Plans vary by environment.
CREATE TEMP VIEW q10 AS
SELECT count(*) AS matches FROM order_probe
WHERE ordered_on=date '2026-01-07';
SELECT * FROM q10;
-- Both queries must return 100. A matching count checks this fixture only. Compare plans before claiming a speedup.
DO $test$
BEGIN
  IF (SELECT matches=100 AND matches=(SELECT count(*) FROM order_probe
WHERE to_char(ordered_on,'YYYY-MM-DD')='2026-01-07') FROM q10) IS NOT TRUE THEN RAISE EXCEPTION 'Check 10 failed'; END IF;
END $test$;
INSERT INTO checks VALUES (10, 'PASS');

SELECT * FROM checks ORDER BY exercise;
ROLLBACK;
