import assert from 'node:assert/strict';
import test from 'node:test';
import { signPayload, verifySignature } from '../src/webhooks/signature.js';

const secret = 'whsec_test_5f2b';
const body = Buffer.from('{"id":"evt_1","type":"refund.succeeded"}');
const now = Date.parse('2025-03-01T10:00:00.000Z');
const t = String(now / 1000);

function header(timestamp, payload = body, key = secret) {
  return `t=${timestamp},v1=${signPayload(payload, key, timestamp).toString('hex')}`;
}

test('a fresh signature is accepted', () => {
  assert.equal(verifySignature(body, header(t), secret, now), true);
});

test('the order of the fields and spaces do not matter', () => {
  const v1 = signPayload(body, secret, t).toString('hex');
  assert.equal(verifySignature(body, `v1=${v1}, t=${t}`, secret, now), true);
});

test('a changed body is refused', () => {
  const other = Buffer.from('{"id":"evt_1","type":"refund.failed"}');
  assert.equal(verifySignature(other, header(t), secret, now), false);
});

test('another secret is refused', () => {
  assert.equal(verifySignature(body, header(t, body, 'whsec_other'), secret, now), false);
});

test('a timestamp that was swapped is refused', () => {
  const v1 = signPayload(body, secret, t).toString('hex');
  assert.equal(verifySignature(body, `t=${Number(t) + 1},v1=${v1}`, secret, now), false);
});

test('signatures outside the tolerance are refused', () => {
  const old = String(now / 1000 - 301);
  const future = String(now / 1000 + 301);
  assert.equal(verifySignature(body, header(old), secret, now), false);
  assert.equal(verifySignature(body, header(future), secret, now), false);
  assert.equal(verifySignature(body, header(String(now / 1000 - 300)), secret, now), true);
});

test('malformed headers are refused', () => {
  for (const value of ['', 't=', `t=${t}`, 'v1=abc', `t=${t},v1=zz`, `t=abc,v1=${'0'.repeat(64)}`, 'garbage']) {
    assert.equal(verifySignature(body, value, secret, now), false);
  }
});
