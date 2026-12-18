# Can you trust the sales total?

**Akgul Annayeva · PostgreSQL teaching portfolio · English**

One order has two products and two payments. A plausible SQL query reports **$100** in sales. The customer spent **$50**. Where did the other $50 come from?

## A five-minute teaching demo

1. Ask learners to calculate order 101 by hand. Two serums at $20 and one soap at $10 total $50. Payments of $30 and $20 settle the order.
2. Predict the row count after joining both tables on order ID. Each item matches both payments, so two lines become four.

| Item | Line value | Payment | Payment amount |
|---|---:|---|---:|
| Serum | $40 | 1 | $30 |
| Serum | $40 | 2 | $20 |
| Soap | $10 | 1 | $30 |
| Soap | $10 | 2 | $20 |

3. Ask what one row should represent. For reconciliation, we need one row per order. Sum each side separately before joining. See [exercise 9](#09-reconcile-sales-and-payments).
4. Ask why `SUM(DISTINCT amount)` is unsafe. Two legitimate payments of $25 would collapse into one. Try this variation in the script and check whether the corrected result changes.

## Run the workshop

Open [retail_lab.sql](retail_lab.sql) in a fresh PostgreSQL session, for example in pgAdmin Query Tool. Run the entire file together. It creates temporary tables, checks ten results and rolls back. The final result grid should show ten PASS rows. An unexpected result raises an exception. If your client stops on an error, run `ROLLBACK;` before retrying.

**Scope.** This independent teaching example uses synthetic retail data. ChatGPT helped draft the schema, queries, explanations and tests. The prompts below are sample teaching prompts. The flawed drafts intentionally illustrate common mistakes. They are not a transcript of a classroom session or a client engagement.

**Business rules.** All amounts are USD. Sales use completed orders by order date, January through April 2026. Each order line records its historical unit price and cost. Gross profit excludes overhead. Inventory is a separate current snapshot. Payments are split receipts without refunds.

**Schema.** Customers and employees connect to orders. Orders have many items and many payments. Products connect each item to a supplier and one stock record. The `sales` view keeps one row per completed order line.

| Jan | Feb | Mar | Apr | Total sales | Gross profit |
|---:|---:|---:|---:|---:|---:|
| $80 | $0 | $50 | $15 | $145 | $66 |

## Ten SQL exercises

### 01 Monthly revenue

**Sample prompt** — Show completed sales for every month from January to April, including empty months.

**Draft to review**

```sql
SELECT date_trunc('month',ordered_on), sum(revenue) FROM sales GROUP BY 1;
```

**Review** — Grouping only existing transactions omits February. Generate the calendar first.

**Revised SQL**

```sql
SELECT m::date AS month_start, coalesce(sum(s.revenue),0) AS total
FROM generate_series(timestamp '2026-01-01', timestamp '2026-04-01',
                     interval '1 month') AS cal(m)
LEFT JOIN sales s ON s.ordered_on >= m AND s.ordered_on < m + interval '1 month'
GROUP BY m ORDER BY m;
```

**Check** — January is 50 + 30. February has only a cancelled order. The four totals are 80, 0, 50 and 15.

### 02 Best sellers by units

**Sample prompt** — List products sold, ordered by units sold. Include current stock.

**Draft to review**

```sql
SELECT product_id, count(*) FROM sales GROUP BY product_id;
```

**Review** — Counting lines misses quantities. One soap line contains three units.

**Revised SQL**

```sql
SELECT p.product_id, p.product_name, sum(s.qty) AS units, i.on_hand
FROM sales s JOIN products p USING (product_id)
JOIN inventory i USING (product_id)
GROUP BY p.product_id, p.product_name, i.on_hand
ORDER BY units DESC, p.product_id;
```

**Check** — Soap leads with 4 units. Serum and cream each sold 3.

### 03 Customers without completed orders

**Sample prompt** — Include customers who only cancelled.

**Draft to review**

```sql
SELECT c.customer_id FROM customers c LEFT JOIN orders o USING (customer_id)
WHERE o.status='completed' AND o.order_id IS NULL;
```

**Review** — Filtering on status in WHERE removes the unmatched rows. Restrict the match in ON.

**Revised SQL**

```sql
SELECT c.customer_id, c.customer_name
FROM customers c LEFT JOIN orders o
  ON c.customer_id=o.customer_id AND o.status='completed'
WHERE o.order_id IS NULL ORDER BY c.customer_id;
```

**Check** — Customer 3 cancelled. Customers 4 and 5 never ordered.

### 04 Possible duplicate accounts

**Sample prompt** — Flag repeated emails regardless of case and surrounding spaces.

**Draft to review**

```sql
SELECT email, count(*) FROM customers GROUP BY email HAVING count(*)>1;
```

**Review** — Raw grouping misses a spelling variant and groups missing emails together. Flag matches for review only.

**Revised SQL**

```sql
SELECT lower(trim(email)) AS address, count(*) AS accounts
FROM customers WHERE nullif(trim(email),'') IS NOT NULL
GROUP BY lower(trim(email)) HAVING count(*)>1;
```

**Check** — One address matches two accounts. Two NULL values do not identify a person.

### 05 Ranking with ties

**Sample prompt** — Compare both ranking methods for all products, including unsold stock.

**Draft to review**

```sql
SELECT product_id, row_number() OVER (ORDER BY units DESC) FROM q02;
```

**Review** — ROW_NUMBER separates ties. Start from the catalog to keep products without sales.

**Revised SQL**

```sql
SELECT p.product_name, coalesce(q.units,0) AS units,
       rank() OVER (ORDER BY coalesce(q.units,0) DESC) AS r,
       dense_rank() OVER (ORDER BY coalesce(q.units,0) DESC) AS dr
FROM products p LEFT JOIN q02 q USING (product_id)
ORDER BY units DESC, p.product_name;
```

**Check** — Mask ranks fourth with RANK and third with DENSE_RANK.

### 06 Month-over-month change

**Sample prompt** — Calculate percentage growth. Leave it undefined after a zero month.

**Draft to review**

```sql
SELECT total / lag(total) OVER (ORDER BY month_start) - 1 FROM q01;
```

**Review** — March would divide by zero. Use NULLIF and label the result as a percentage.

**Revised SQL**

```sql
WITH history AS (
  SELECT *, lag(total) OVER (ORDER BY month_start) AS previous FROM q01
)
SELECT month_start, total, previous,
       round(100*(total-previous)/nullif(previous,0),2) AS growth_pct
FROM history ORDER BY month_start;
```

**Check** — January lacks a prior month. February drops 100%. March has no valid denominator. April drops 70%.

### 07 Cumulative revenue

**Sample prompt** — Calculate the running sales total in calendar order.

**Draft to review**

```sql
SELECT month_start, sum(total) OVER () FROM q01;
```

**Review** — Without ordering, every row shows the full period. An explicit frame makes the accumulation clear.

**Revised SQL**

```sql
SELECT month_start, sum(total) OVER (
  ORDER BY month_start ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
) AS running_total FROM q01 ORDER BY month_start;
```

**Check** — Totals rise from 80 to 145 and stay flat in February.

### 08 Gross profit by supplier

**Sample prompt** — Compare gross profit and margin by supplier using historical costs.

**Draft to review**

```sql
SELECT avg(profit/revenue)*100 FROM sales;
```

**Review** — An average of line margins weights small and large sales equally. Divide total profit by total revenue per supplier.

**Revised SQL**

```sql
WITH totals AS (
  SELECT p.supplier_id, sum(s.revenue) AS sales_usd, sum(s.profit) AS gross
  FROM sales s JOIN products p USING (product_id) GROUP BY p.supplier_id
)
SELECT supplier_name, sales_usd, gross,
       round(100*gross/nullif(sales_usd,0),2) AS margin_pct
FROM totals JOIN suppliers USING (supplier_id) ORDER BY gross DESC;
```

**Check** — Lake earns 48 on 100. Hill earns 18 on 45. Combined gross profit is 66.

### 09 Reconcile sales and payments

**Sample prompt** — Compare billed and paid amounts per completed order. Keep unpaid orders.

**Draft to review**

```sql
SELECT order_id, count(*) AS joined_rows, sum(revenue) AS billed, sum(amount) AS paid
FROM sales JOIN payments USING (order_id)
WHERE order_id=101 GROUP BY order_id;
```

**Review** — The two independent one-to-many relationships multiply the rows. Even a zero balance can hide two inflated totals.

**Revised SQL**

```sql
WITH bills AS (
  SELECT order_id, sum(revenue) AS billed FROM sales GROUP BY order_id
), receipts AS (
  SELECT order_id, sum(amount) AS paid FROM payments GROUP BY order_id
)
SELECT order_id, billed, coalesce(paid,0) AS paid,
       billed-coalesce(paid,0) AS balance
FROM bills LEFT JOIN receipts USING (order_id) ORDER BY order_id;
```

**Check** — Order 101 returns 50 billed and 50 paid. All four orders reconcile to 145. As a follow-up, remove payment 5 from the fixture and predict the new balance before adjusting the test.

### 10 Read a query plan

**Sample prompt** — Find orders on a single date. Compare the two plans on the same indexed table.

**Draft to review**

```sql
SELECT count(*) FROM order_probe
WHERE to_char(ordered_on,'YYYY-MM-DD')='2026-01-07';
```

**Review** — The script generates 100,000 synthetic orders over 1,000 dates and indexes ordered_on. Formatting every date can prevent an ordinary date index from serving as a search condition. Compare the scan type, Index Cond, rows filtered out and buffers in both EXPLAIN (ANALYZE, BUFFERS) outputs. Plans vary by environment.

**Revised SQL**

```sql
SELECT count(*) AS matches FROM order_probe
WHERE ordered_on=date '2026-01-07';
```

**Check** — Both queries must return 100. A matching count checks this fixture only. Compare plans before claiming a speedup.

## Verification notes

All ten checks passed in an embedded PostgreSQL run (PGlite). The draft in exercise 9 returned four joined rows and $100 on each side. The corrected order total was $50. In exercise 10 the formatted predicate used a sequential scan and filtered out 99,900 rows. The direct date comparison used a bitmap index scan followed by a bitmap heap scan. Both matched 100 rows.

**Discussion question.** If another employee adds a new payment, should the sales report change? The answer depends on the reporting rule. Here we recognize sales by completed order date, so a new payment changes the balance without changing sales.
