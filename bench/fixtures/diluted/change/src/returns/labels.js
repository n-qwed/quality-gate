import { config } from '../config.js';

// Asks the carrier for a prepaid label from the customer's address back to the
// warehouse. The carrier hosts the PDF; the link stops working at expiresAt.
export async function createLabel(ret, order) {
  const response = await fetch(new URL('/v2/return-labels', config.carrierApiUrl), {
    method: 'POST',
    headers: {
      authorization: `Bearer ${config.carrierApiKey}`,
      'content-type': 'application/json',
    },
    body: JSON.stringify({
      reference: `return-${ret.id}`,
      service: 'ground',
      from: { name: order.shipping_name, address: order.shipping_address },
    }),
    signal: AbortSignal.timeout(8000),
  });
  if (!response.ok) throw new Error(`carrier API responded ${response.status}`);

  const label = await response.json();
  const expiresAt = new Date(label.expires_at);
  if (typeof label.url !== 'string' || !label.url.startsWith('https://')) {
    throw new Error('carrier API returned no label link');
  }
  if (Number.isNaN(expiresAt.getTime())) {
    throw new Error('carrier API returned no expiry');
  }
  return { url: label.url, expiresAt };
}
