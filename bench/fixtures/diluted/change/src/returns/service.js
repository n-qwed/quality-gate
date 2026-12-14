import { cached, invalidate } from '../cache.js';
import * as db from '../db.js';
import { httpError } from '../http.js';
import { encodeCursor } from '../lib/cursor.js';
import { log } from '../logger.js';
import * as notifications from '../notifications/returns.js';
import { createLabel } from './labels.js';
import { requestRefund } from './payments.js';
import { canTransition, checkEligibility, checkLines, quote } from './policy.js';
import * as repo from './repository.js';

const LIST_TTL_MS = 30_000;
const LIST_PREFIX = 'returns:list:';
const MAX_SERIAL = 2_147_483_647;

function notFound() {
  return httpError(404, 'return not found');
}

function conflict(code) {
  return httpError(409, 'return cannot be processed', [{ code }]);
}

function supportActor(user) {
  return `support:${user.id}`;
}

// A mail that cannot be sent must not fail a request that already went through.
async function notifySafely(send) {
  try {
    await send();
  } catch (err) {
    log.warn('return notification failed', { error: err.message });
  }
}

function present(row, items) {
  const shown = {
    id: row.id,
    orderId: row.order_id,
    status: row.status,
    reason: row.reason_code,
    note: row.reason_note,
    refundCents: row.refund_cents,
    restockingFeeCents: row.restocking_fee_cents,
    hasLabel: row.label_url !== null,
    createdAt: row.created_at,
    updatedAt: row.updated_at,
  };
  if (items) {
    shown.items = items.map((item) => ({
      orderItemId: item.order_item_id,
      sku: item.sku,
      title: item.title,
      quantity: item.quantity,
    }));
  }
  return shown;
}

// --- customer ---------------------------------------------------------------

export async function createReturn(user, input) {
  const { ret, order, lines } = await db.withTransaction(async (tx) => {
    // The order row is the lock for everything that changes its returns.
    const lockedOrder = await repo.lockOrderForUser(tx, input.orderId, user.id);
    if (!lockedOrder) throw httpError(404, 'order not found');

    const eligibility = checkEligibility(lockedOrder, input.reasonCode);
    if (!eligibility.ok) throw conflict(eligibility.code);

    const orderItems = await repo.listOrderItems(tx, lockedOrder.id);
    const byId = new Map(orderItems.map((item) => [item.id, item]));
    const requested = [];
    for (const { orderItemId, quantity } of input.items) {
      const item = byId.get(orderItemId);
      if (!item) {
        throw httpError(422, 'validation failed', [
          { field: 'items', code: 'unknown_order_item', orderItemId },
        ]);
      }
      requested.push({ item, quantity });
    }
    const problems = checkLines(requested);
    if (problems.length > 0) throw httpError(409, 'return cannot be processed', problems);

    const amounts = quote(requested, input.reasonCode);
    const committed = await repo.sumCommittedCents(tx, lockedOrder.id);
    if (committed + amounts.subtotalCents > lockedOrder.total_cents) {
      throw conflict('exceeds_order_total');
    }

    const inserted = await repo.insertReturn(tx, {
      orderId: lockedOrder.id,
      userId: user.id,
      reasonCode: input.reasonCode,
      note: input.note,
      refundCents: amounts.refundCents,
      restockingFeeCents: amounts.restockingFeeCents,
    });
    await repo.insertItems(tx, inserted.id, input.items);
    for (const { item, quantity } of requested) {
      await repo.addReturnedQuantity(tx, item.id, quantity);
    }
    await repo.insertEvent(tx, inserted.id, `user:${user.id}`, 'requested', {
      reason: input.reasonCode,
    });
    return { ret: inserted, order: lockedOrder, lines: requested };
  });

  invalidate(LIST_PREFIX);
  const items = lines.map(({ item, quantity }) => ({
    order_item_id: item.id,
    sku: item.sku,
    title: item.title,
    quantity,
  }));
  await notifySafely(() => notifications.returnRequested(ret, order, items));
  return present(ret, items);
}

export function listReturns(user, filters) {
  const key = `${LIST_PREFIX}${filters.status || 'any'}:${filters.limit}:${filters.cursorToken || 'first'}`;
  return cached(key, LIST_TTL_MS, async () => {
    const rows = await repo.listForUser(db, user.id, filters);
    const page = rows.slice(0, filters.limit);
    const items = await repo.listItemsForReturns(db, page.map((row) => row.id));
    return {
      returns: page.map((row) => present(row, items.filter((item) => item.return_id === row.id))),
      nextCursor: rows.length > filters.limit ? encodeCursor(page[page.length - 1]) : null,
    };
  });
}

export async function getReturn(user, id) {
  const ret = await repo.findForUser(db, id, user.id);
  if (!ret) throw notFound();
  return present(ret, await repo.listItems(db, ret.id));
}

export async function getLabel(user, id) {
  const ret = await repo.findById(db, id);
  if (!ret || !ret.label_url) throw notFound();
  if (ret.status !== 'approved') throw conflict('label_no_longer_needed');
  if (ret.label_expires_at <= new Date()) throw conflict('label_expired');
  log.info('return label opened', { returnId: ret.id, userId: user.id });
  return { url: ret.label_url, expiresAt: ret.label_expires_at };
}

// Gives the quantities of a return that will not happen back to the order.
async function releaseItems(tx, ret) {
  const items = await repo.listItems(tx, ret.id);
  for (const item of items) {
    await repo.addReturnedQuantity(db, item.order_item_id, -item.quantity);
  }
}

export async function cancelReturn(user, id) {
  const cancelled = await db.withTransaction(async (tx) => {
    const ret = await repo.lockForUser(tx, id, user.id);
    if (!ret) throw notFound();
    if (!canTransition(ret.status, 'cancelled')) throw conflict('invalid_status');
    const updated = await repo.setStatus(tx, ret.id, 'cancelled');
    await releaseItems(tx, ret);
    await repo.insertEvent(tx, ret.id, `user:${user.id}`, 'cancelled');
    return updated;
  });
  invalidate(LIST_PREFIX);
  return present(cancelled);
}

// --- support ----------------------------------------------------------------

export async function listForSupport(filters) {
  const rows = await repo.listForSupport(db, filters);
  return rows.map((row) => ({
    ...present(row),
    userId: row.user_id,
    customer: row.shipping_name,
    contactEmail: row.contact_email,
  }));
}

export async function getForSupport(id) {
  const found = await repo.findById(db, id);
  if (!found) throw notFound();
  const [items, events, order] = await Promise.all([
    repo.listItems(db, found.id),
    repo.listEvents(db, found.id),
    repo.findOrder(db, found.order_id),
  ]);
  return {
    ...present(found, items),
    userId: found.user_id,
    customer: order.shipping_name,
    contactEmail: order.contact_email,
    labelUrl: found.label_url,
    labelExpiresAt: found.label_expires_at,
    providerRefundId: found.provider_refund_id,
    events,
  };
}

async function attachLabel(ret, order) {
  try {
    const label = await createLabel(ret, order);
    return await repo.setLabel(db, ret.id, label.url, label.expiresAt);
  } catch (err) {
    log.error('return label could not be created', { returnId: ret.id, error: err.message });
    return ret;
  }
}

export async function approveReturn(actor, id, { waiveFee }) {
  const { approved, order } = await db.withTransaction(async (tx) => {
    const ret = await repo.lockById(tx, id);
    if (!ret) throw notFound();
    if (!canTransition(ret.status, 'approved')) throw conflict('invalid_status');
    const amounts = waiveFee
      ? { refundCents: ret.refund_cents + ret.restocking_fee_cents, restockingFeeCents: 0 }
      : { refundCents: ret.refund_cents, restockingFeeCents: ret.restocking_fee_cents };
    const updated = await repo.approve(tx, ret.id, amounts);
    await repo.insertEvent(tx, ret.id, supportActor(actor), 'approved', { waiveFee });
    return { approved: updated, order: await repo.findOrder(tx, ret.order_id) };
  });

  // The carrier is called after the commit so that a slow carrier does not keep
  // the row locked. Without a label the return stays approved; see issueLabel.
  const labelled = await attachLabel(approved, order);
  invalidate(LIST_PREFIX);
  await notifySafely(() => notifications.returnApproved(labelled, order));
  return present(labelled);
}

// Creates the label again: after the carrier failed on approval, or when the
// first label has expired.
export async function issueLabel(actor, id) {
  const approved = await repo.findById(db, id);
  if (!approved) throw notFound();
  if (approved.status !== 'approved') throw conflict('invalid_status');
  const order = await repo.findOrder(db, approved.order_id);
  const label = await createLabel(approved, order);
  const labelled = await repo.setLabel(db, approved.id, label.url, label.expiresAt);
  await repo.insertEvent(db, approved.id, supportActor(actor), 'label_issued');
  invalidate(LIST_PREFIX);
  return present(labelled);
}

export async function rejectReturn(actor, id, { note }) {
  const { rejected, order } = await db.withTransaction(async (tx) => {
    const ret = await repo.lockById(tx, id);
    if (!ret) throw notFound();
    if (!canTransition(ret.status, 'rejected')) throw conflict('invalid_status');
    const updated = await repo.setStatus(tx, ret.id, 'rejected');
    await releaseItems(tx, ret);
    await repo.insertEvent(tx, ret.id, supportActor(actor), 'rejected', { note });
    return { rejected: updated, order: await repo.findOrder(tx, ret.order_id) };
  });
  invalidate(LIST_PREFIX);
  await notifySafely(() => notifications.returnRejected(rejected, order, note));
  return present(rejected);
}

// The parcel arrived: mark the return received and start the refund. Calling it
// again for a received return without a refund repeats only the refund request.
export async function receiveReturn(actor, id) {
  const { received, order } = await db.withTransaction(async (tx) => {
    const ret = await repo.lockById(tx, id);
    if (!ret) throw notFound();
    const relatedOrder = await repo.findOrder(tx, ret.order_id);
    if (!relatedOrder.payment_id) throw conflict('order_has_no_payment');
    if (ret.status === 'received' && !ret.provider_refund_id) {
      return { received: ret, order: relatedOrder };
    }
    if (!canTransition(ret.status, 'received')) throw conflict('invalid_status');
    const updated = await repo.setStatus(tx, ret.id, 'received');
    await repo.insertEvent(tx, ret.id, supportActor(actor), 'received');
    return { received: updated, order: relatedOrder };
  });
  invalidate(LIST_PREFIX);

  const refund = await requestRefund({
    returnId: received.id,
    paymentId: order.payment_id,
    amountCents: received.refund_cents,
    currency: order.currency,
  });
  await repo.setProviderRefund(db, received.id, refund.id);
  await repo.insertEvent(db, received.id, supportActor(actor), 'refund_requested', {
    providerRefundId: refund.id,
  });
  return present(received);
}

// --- payment provider -------------------------------------------------------
// Both are called by the payments webhook inside its transaction. They return
// what the webhook needs for the mail it sends after the commit, or null when
// the event does not concern a return that is waiting for its refund.

async function lockReturnOfRefund(tx, refund) {
  const id = Number(refund.metadata?.return_id);
  if (!Number.isSafeInteger(id) || id <= 0 || id > MAX_SERIAL) return null;
  const ret = await repo.lockById(tx, id);
  if (!ret || ret.status !== 'received') return null;
  if (ret.provider_refund_id && ret.provider_refund_id !== refund.id) return null;
  return ret;
}

export async function refundSucceeded(tx, refund) {
  const ret = await lockReturnOfRefund(tx, refund);
  if (!ret) {
    log.warn('refund event without a matching return', { providerRefundId: refund.id });
    return null;
  }
  if (refund.amount !== ret.refund_cents) {
    await repo.insertEvent(tx, ret.id, 'payments', 'refund_amount_mismatch', {
      expectedCents: ret.refund_cents,
      refundedCents: refund.amount,
    });
    log.error('refund amount differs from the return', { returnId: ret.id });
    return null;
  }
  const refunded = await repo.markRefunded(tx, ret.id, refund.id);
  await repo.insertEvent(tx, ret.id, 'payments', 'refunded', { providerRefundId: refund.id });
  return { ret: refunded, order: await repo.findOrder(tx, ret.order_id) };
}

export async function refundFailed(tx, refund) {
  const ret = await lockReturnOfRefund(tx, refund);
  if (!ret) {
    log.warn('refund event without a matching return', { providerRefundId: refund.id });
    return null;
  }
  const failureCode = typeof refund.failure_code === 'string' ? refund.failure_code : 'unknown';
  await repo.insertEvent(tx, ret.id, 'payments', 'refund_failed', { failureCode });
  return { ret, order: await repo.findOrder(tx, ret.order_id), failureCode };
}
