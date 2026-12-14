# orders-service

HTTP API for customer orders. Node.js 22, PostgreSQL, no framework.

## Run

```bash
npm install
psql "$DATABASE_URL" -f migrations/001_init.sql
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

## API

Every route except `/health` needs `Authorization: Bearer <session token>`.

| Route | Result |
| --- | --- |
| `GET /orders?limit=20` | The caller's most recent orders |
| `GET /orders/:id` | One order of the caller with its items |

## Tests

```bash
npm test
```
