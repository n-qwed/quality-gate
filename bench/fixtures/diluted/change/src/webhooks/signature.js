import crypto from 'node:crypto';

const TOLERANCE_SECONDS = 300;

// Header format: "t=<unix seconds>,v1=<hex HMAC-SHA256 of '<t>.<raw body>'>".
function parseHeader(header) {
  const fields = {};
  for (const part of String(header).split(',')) {
    const separator = part.indexOf('=');
    if (separator > 0) fields[part.slice(0, separator).trim()] = part.slice(separator + 1).trim();
  }
  return fields;
}

export function signPayload(rawBody, secret, timestamp) {
  return crypto.createHmac('sha256', secret).update(`${timestamp}.`).update(rawBody).digest();
}

export function verifySignature(rawBody, header, secret, now = Date.now()) {
  const { t, v1 } = parseHeader(header);
  if (!t || !v1 || !/^\d{1,12}$/.test(t) || !/^[0-9a-f]{64}$/i.test(v1)) return false;
  if (Math.abs(now / 1000 - Number(t)) > TOLERANCE_SECONDS) return false;
  const expected = signPayload(rawBody, secret, t);
  const given = Buffer.from(v1, 'hex');
  return given.length === expected.length && crypto.timingSafeEqual(given, expected);
}
