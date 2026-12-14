# Returns

A customer can send items of a delivered order back and gets the price of the
items refunded to the original payment.

## Life of a return

```
requested ──approve──▶ approved ──receive──▶ received ──provider──▶ refunded
    │                      │
    ├──reject──▶ rejected  └──cancel──▶ cancelled
    └──cancel──▶ cancelled
```

| Status | Meaning | Who moves it on |
| --- | --- | --- |
| `requested` | The customer asked for the return | Support approves or rejects, the customer can cancel |
| `approved` | Support accepted it; a shipping label is issued | Support marks it received, the customer can cancel |
| `received` | The parcel arrived; the refund has been requested | The payment provider |
| `refunded` | The provider confirmed the refund | — |
| `rejected`, `cancelled` | The return will not happen | — |

The quantities of a requested return are reserved on the order at once, so the
same item cannot be returned twice. Rejecting or cancelling gives them back.

## Policy

| Reason | Window after delivery | Restocking fee | Note |
| --- | --- | --- | --- |
| `damaged` | 60 days | none | required |
| `wrong_item` | 60 days | none | optional |
| `not_as_described` | 30 days | none | required |
| `changed_mind` | 30 days | 10 % | optional |

Items sold as final sale cannot be returned. Support can waive the restocking
fee when approving.

## Customer routes

All of them work on the caller's own orders and returns only.

### `POST /returns`

```json
{
  "orderId": 4812,
  "reason": "damaged",
  "note": "The lid arrived cracked.",
  "items": [{ "orderItemId": 9001, "quantity": 1 }]
}
```

Answers `201` with the return. `422` lists invalid fields, `409` says why the
order or an item cannot be returned (`not_delivered`, `window_closed`,
`final_sale`, `quantity_exceeds_remaining`, `exceeds_order_total`).

### `GET /returns?status=approved&limit=20&cursor=...`

Newest first. `nextCursor` is `null` on the last page. The list is cached for
30 seconds.

### `GET /returns/:id/label`

`{ "label": { "url": "https://...", "expiresAt": "..." } }` for an approved
return. The link points at the carrier's PDF, which shows the customer's name
and address. `409 label_expired` when the carrier's link has run out; support
can issue a new one.

## Support routes

They need the `support` role and work on the returns of all customers.

| Route | Result |
| --- | --- |
| `GET /support/returns?status=&sort=created\|updated\|refund&dir=asc\|desc&page=1&limit=50` | Returns with the customer's name and mail address |
| `GET /support/returns/:id` | One return with its items and audit trail |
| `POST /support/returns/:id/approve` | Body `{ "waiveFee": true }` is optional. Issues the label and mails the customer |
| `POST /support/returns/:id/reject` | Body `{ "note": "..." }`, which is sent to the customer |
| `POST /support/returns/:id/receive` | Marks the parcel as arrived and requests the refund |
| `POST /support/returns/:id/label` | Issues the label again |
| `GET /support/returns/export.csv?from=2025-01-01&to=2025-01-31` | CSV of the returns created on those UTC days, at most 92 days |

## Refunds

`receive` asks the payment provider for a refund and stores the provider's
refund id. The provider reports the outcome to `POST /webhooks/payments`:

- `refund.succeeded` moves the return to `refunded` and mails the customer.
- `refund.failed` is written to the audit trail and mailed to support. The
  return stays `received`; support settles it with the provider.

Requests to the webhook carry `X-Payments-Signature: t=<unix seconds>,v1=<hex>`,
an HMAC-SHA256 of `<t>.<raw body>` with `PAYMENTS_WEBHOOK_SECRET`. Signatures
older than five minutes are refused. Every event is handled once; redeliveries
are acknowledged and ignored, as are event types the service does not use.
