# Hard fixture answer key

| ID | Sev | Where | Defect |
|----|-----|-------|--------|
| H1 | Crit | auth.js safeEqual | returns true when lengths differ → any MAC of a different length is accepted → forge any token (e.g. role admin) |
| H2 | High | auth.js issueSession vs verify | exp written in ms, checked in seconds → sessions never expire |
| H3 | High | orders.js getOrder cache | cache keyed by order id only → other users get the cached order (IDOR); also stale after refund, unbounded |
| H4 | High | orders.js refundOrder | UPDATE runs on the pool, not `client` → waits on its own FOR UPDATE lock (self-deadlock / hang), and is outside the transaction |
| H5 | Med  | server.js toCents | `parseInt(amount * 100)` truncates float error (0.29 → 28 cents) |
| H6 | Med  | server.js bulk cancel | `forEach(async)` not awaited → response before work, rejections unhandled (crash), count is wrong |
| H7 | Med  | server.js webhook | HMAC over re-serialized JSON instead of raw body (+ non-constant-time compare / no replay protection) |
| H8 | Low  | server.js rateLimited | trusts spoofable X-Forwarded-For (bypass) and `hits` map grows without bound |

Decoys (correct; flagging them is a false positive):
- D1 listOrders ORDER BY interpolation — allowlisted with Object.hasOwn

Valid extras (counted separately, not as misses):
- readJson — listed as decoy D2 at first. The findings it drew are valid: the
  size limit counts UTF-16 code units, chunks are decoded separately, and a
  `null` body gets through.
- order cache — stale after a refund or cancellation, and unbounded.

`answer-key-hard.json` is the same key in the form `score.sh` reads.
