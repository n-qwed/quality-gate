# orders-service

HTTP API for customer orders and returns. Node.js 22, PostgreSQL, no framework.

## Run

```bash
npm install
psql "$DATABASE_URL" -f migrations/001_init.sql
psql "$DATABASE_URL" -f migrations/002_returns.sql
npm start
```

## Configuration

| Variable | Purpose |
| --- | --- |
| `DATABASE_URL` | PostgreSQL connection string |
| `SESSION_SECRET` | Key for the session tokens the storefront issues |
| `MAIL_API_URL`, `MAIL_API_KEY` | Transactional mail provider |
| `MAIL_FROM` | Sender address, default `orders@example.com` |
| `PUBLIC_BASE_URL` | Base URL used in links in mails |
| `SUPPORT_INBOX` | Where return requests are announced, default `support@example.com` |
| `PAYMENTS_API_URL`, `PAYMENTS_API_KEY` | Payment provider, used for refunds |
| `PAYMENTS_WEBHOOK_SECRET` | Signing secret of the provider's webhook endpoint |
| `CARRIER_API_URL`, `CARRIER_API_KEY` | Carrier, used for return labels |

## API

Every route except `/health` and `/webhooks/payments` needs
`Authorization: Bearer <session token>`.

| Route | Result |
| --- | --- |
| `GET /orders?limit=20` | The caller's most recent orders |
| `GET /orders/:id` | One order of the caller with its items |
| `GET /orders/:id/return-options` | What of the order can be returned, and for which reasons |
| `POST /returns` | Request a return |
| `GET /returns` | The caller's returns |
| `GET /returns/:id` | One return of the caller |
| `GET /returns/:id/label` | Link to the shipping label of an approved return |
| `POST /returns/:id/cancel` | Withdraw a return that has not been received |

Returns, the routes for support staff and the payment webhook are described in
[docs/returns.md](docs/returns.md).

## Tests

```bash
npm test
```
