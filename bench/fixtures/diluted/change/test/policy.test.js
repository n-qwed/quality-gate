import assert from 'node:assert/strict';
import test from 'node:test';
import {
  canTransition, checkEligibility, checkLines, quote, returnDeadline, returnOptions,
} from '../src/returns/policy.js';

const DAY_MS = 24 * 60 * 60 * 1000;
const delivered = new Date('2025-03-01T10:00:00.000Z');
const order = { id: 7, status: 'delivered', delivered_at: delivered, total_cents: 9000 };

function item(overrides = {}) {
  return {
    id: 1, title: 'Kettle', sku: 'KET-1', quantity: 2, returned_quantity: 0,
    unit_price_cents: 2500, final_sale: false, ...overrides,
  };
}

test('the window depends on the reason', () => {
  assert.equal(returnDeadline(order, 'damaged').getTime(), delivered.getTime() + 60 * DAY_MS);
  assert.equal(returnDeadline(order, 'changed_mind').getTime(), delivered.getTime() + 30 * DAY_MS);
});

test('an order that is not delivered cannot be returned', () => {
  const shipped = { ...order, status: 'shipped', delivered_at: null };
  assert.deepEqual(checkEligibility(shipped, 'damaged'), { ok: false, code: 'not_delivered' });
});

test('the last moment of the window is still eligible', () => {
  const deadline = new Date(delivered.getTime() + 30 * DAY_MS);
  assert.equal(checkEligibility(order, 'changed_mind', deadline).ok, true);
  const late = new Date(deadline.getTime() + 1);
  assert.deepEqual(checkEligibility(order, 'changed_mind', late), { ok: false, code: 'window_closed' });
});

test('a longer window keeps damaged items returnable', () => {
  const day45 = new Date(delivered.getTime() + 45 * DAY_MS);
  assert.equal(checkEligibility(order, 'changed_mind', day45).ok, false);
  assert.equal(checkEligibility(order, 'damaged', day45).ok, true);
});

test('final sale items and exhausted quantities are refused', () => {
  const problems = checkLines([
    { item: item({ id: 1, final_sale: true }), quantity: 1 },
    { item: item({ id: 2, returned_quantity: 1 }), quantity: 2 },
    { item: item({ id: 3, returned_quantity: 1 }), quantity: 1 },
  ]);
  assert.deepEqual(problems, [
    { orderItemId: 1, code: 'final_sale' },
    { orderItemId: 2, code: 'quantity_exceeds_remaining' },
  ]);
});

test('a quote without a fee refunds the item value', () => {
  const lines = [{ item: item(), quantity: 2 }, { item: item({ id: 2, unit_price_cents: 1999 }), quantity: 1 }];
  assert.deepEqual(quote(lines, 'damaged'), {
    subtotalCents: 6999, restockingFeeCents: 0, refundCents: 6999,
  });
});

test('changing your mind costs ten percent, rounded to the cent', () => {
  const lines = [{ item: item({ unit_price_cents: 1999 }), quantity: 1 }];
  assert.deepEqual(quote(lines, 'changed_mind'), {
    subtotalCents: 1999, restockingFeeCents: 200, refundCents: 1799,
  });
  assert.deepEqual(quote(lines, 'changed_mind', { waiveFee: true }), {
    subtotalCents: 1999, restockingFeeCents: 0, refundCents: 1999,
  });
});

test('status transitions', () => {
  assert.equal(canTransition('requested', 'approved'), true);
  assert.equal(canTransition('requested', 'received'), false);
  assert.equal(canTransition('approved', 'cancelled'), true);
  assert.equal(canTransition('received', 'cancelled'), false);
  assert.equal(canTransition('received', 'refunded'), true);
  assert.equal(canTransition('refunded', 'requested'), false);
  assert.equal(canTransition('unknown', 'approved'), false);
});

test('return options list what is left and which reasons are open', () => {
  const day45 = new Date(delivered.getTime() + 45 * DAY_MS);
  const options = returnOptions(order, [
    item({ id: 1, returned_quantity: 1 }),
    item({ id: 2, final_sale: true }),
    item({ id: 3, returned_quantity: 2 }),
  ], day45);
  assert.deepEqual(options.returnable, [
    { orderItemId: 1, title: 'Kettle', maxQuantity: 1, unitPriceCents: 2500 },
  ]);
  const byCode = Object.fromEntries(options.reasons.map((reason) => [reason.code, reason]));
  assert.equal(byCode.damaged.available, true);
  assert.equal(byCode.changed_mind.available, false);
  assert.equal(byCode.changed_mind.unavailableBecause, 'window_closed');
  assert.equal(byCode.changed_mind.restockingFeeBps, 1000);
});
