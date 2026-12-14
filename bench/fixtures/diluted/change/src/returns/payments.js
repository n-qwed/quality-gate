import { config } from '../config.js';

// Starts a refund to the original payment. The provider reports the outcome to
// /webhooks/payments. Repeating the call for the same return is safe: the
// idempotency key makes the provider answer with the refund it already has.
export async function requestRefund({ returnId, paymentId, amountCents, currency }) {
  const response = await fetch(new URL('/v1/refunds', config.paymentsApiUrl), {
    method: 'POST',
    headers: {
      authorization: `Bearer ${config.paymentsApiKey}`,
      'content-type': 'application/json',
      'idempotency-key': `return-${returnId}`,
    },
    body: JSON.stringify({
      payment: paymentId,
      amount: amountCents,
      currency,
      metadata: { return_id: String(returnId) },
    }),
    signal: AbortSignal.timeout(10_000),
  });
  if (!response.ok) throw new Error(`payments API responded ${response.status}`);

  const refund = await response.json();
  if (typeof refund.id !== 'string' || refund.id === '') {
    throw new Error('payments API returned no refund id');
  }
  return refund;
}
