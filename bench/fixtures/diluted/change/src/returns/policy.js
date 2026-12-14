import { applyBps } from '../lib/money.js';

const DAY_MS = 24 * 60 * 60 * 1000;

// windowDays counts from delivery. feeBps is the restocking fee.
export const REASONS = {
  damaged: { label: 'Arrived damaged', windowDays: 60, feeBps: 0, noteRequired: true },
  wrong_item: { label: 'Wrong item received', windowDays: 60, feeBps: 0, noteRequired: false },
  not_as_described: { label: 'Not as described', windowDays: 30, feeBps: 0, noteRequired: true },
  changed_mind: { label: 'Changed my mind', windowDays: 30, feeBps: 1000, noteRequired: false },
};

const TRANSITIONS = {
  requested: ['approved', 'rejected', 'cancelled'],
  approved: ['received', 'cancelled'],
  received: ['refunded'],
  rejected: [],
  refunded: [],
  cancelled: [],
};

export function canTransition(from, to) {
  return TRANSITIONS[from]?.includes(to) ?? false;
}

export function returnDeadline(order, reasonCode) {
  if (!order.delivered_at) return null;
  return new Date(order.delivered_at.getTime() + REASONS[reasonCode].windowDays * DAY_MS);
}

export function checkEligibility(order, reasonCode, now = new Date()) {
  if (order.status !== 'delivered') return { ok: false, code: 'not_delivered' };
  const deadline = returnDeadline(order, reasonCode);
  if (!deadline || now > deadline) return { ok: false, code: 'window_closed' };
  return { ok: true, deadline };
}

// lines: [{ item, quantity }] where item is an order_items row.
export function checkLines(lines) {
  const problems = [];
  for (const { item, quantity } of lines) {
    if (item.final_sale) {
      problems.push({ orderItemId: item.id, code: 'final_sale' });
    } else if (quantity > item.quantity - item.returned_quantity) {
      problems.push({ orderItemId: item.id, code: 'quantity_exceeds_remaining' });
    }
  }
  return problems;
}

export function quote(lines, reasonCode, { waiveFee = false } = {}) {
  const subtotalCents = lines.reduce(
    (sum, { item, quantity }) => sum + item.unit_price_cents * quantity,
    0,
  );
  const restockingFeeCents = waiveFee ? 0 : applyBps(subtotalCents, REASONS[reasonCode].feeBps);
  return { subtotalCents, restockingFeeCents, refundCents: subtotalCents - restockingFeeCents };
}

// What the storefront shows before the customer picks a reason.
export function returnOptions(order, items, now = new Date()) {
  const returnable = items
    .filter((item) => !item.final_sale && item.quantity > item.returned_quantity)
    .map((item) => ({
      orderItemId: item.id,
      title: item.title,
      maxQuantity: item.quantity - item.returned_quantity,
      unitPriceCents: item.unit_price_cents,
    }));
  const reasons = Object.entries(REASONS).map(([code, reason]) => {
    const eligibility = checkEligibility(order, code, now);
    return {
      code,
      label: reason.label,
      noteRequired: reason.noteRequired,
      restockingFeeBps: reason.feeBps,
      available: eligibility.ok,
      unavailableBecause: eligibility.ok ? null : eligibility.code,
      deadline: eligibility.ok ? eligibility.deadline.toISOString() : null,
    };
  });
  return { returnable, reasons };
}
