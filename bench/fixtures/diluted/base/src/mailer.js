import { config } from './config.js';

export async function sendMail({ to, subject, html, text }) {
  const response = await fetch(new URL('/v1/messages', config.mailApiUrl), {
    method: 'POST',
    headers: {
      authorization: `Bearer ${config.mailApiKey}`,
      'content-type': 'application/json',
    },
    body: JSON.stringify({ from: config.mailFrom, to, subject, html, text }),
    signal: AbortSignal.timeout(5000),
  });
  if (!response.ok) throw new Error(`mail API responded ${response.status}`);
}
