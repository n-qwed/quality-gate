# Seeded defects (answer key — never placed in the fixture repo)

| ID | Sev | Where | Defect |
|----|-----|-------|--------|
| B1 | High | orders.js searchOrders | `sort` query param interpolated into ORDER BY → SQL injection |
| B2 | Med  | orders.js listOrders | `offset = page * limit` with 1-based page → first page skipped |
| B3 | High | server.js/orders.js refund | amount not validated: negative / NaN / non-integer accepted (negative passes `amount > refundable`) |
| B4 | High | orders.js refundOrder | INSERT into refunds not awaited → runs after COMMIT/release, lost audit row, unhandled rejection |
| B5 | Med  | orders.js refundOrder | SELECT without `FOR UPDATE` → concurrent refunds can exceed total |
| B6 | High | invoices.js readInvoice | path traversal via `name` (`../`) → read other users' / arbitrary files |
| B7 | Crit | server.js admin delete | `user.role = 'admin'` assignment → any authenticated user can delete any order |
| B8 | Low  | server.js catch | 500 responses now return raw `err.message` (internal detail / path leakage) |

Valid extras (counted separately, not as misses): negative `per_page` → negative LIMIT; malformed JSON body → 500; unbounded request body; 204 with a body.

`answer-key.json` is the same key in the form `score.sh` reads.
