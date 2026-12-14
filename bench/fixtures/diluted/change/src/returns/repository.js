// SQL for returns. Every function takes the database handle first: the db
// module, or the client of an open transaction.

const FIELDS = [
  'id', 'order_id', 'user_id', 'status', 'reason_code', 'reason_note',
  'refund_cents', 'restocking_fee_cents', 'label_url', 'label_expires_at',
  'provider_refund_id', 'created_at', 'updated_at',
];
const RETURNING = FIELDS.join(', ');
const SELECTED = FIELDS.map((field) => `r.${field}`).join(', ');

const SORT_COLUMNS = {
  created: 'r.created_at',
  updated: 'r.updated_at',
  refund: 'r.refund_cents',
};

// --- orders -----------------------------------------------------------------

export async function lockOrderForUser(db, orderId, userId) {
  const { rows } = await db.query(
    'SELECT * FROM orders WHERE id = $1 AND user_id = $2 FOR UPDATE',
    [orderId, userId],
  );
  return rows[0] || null;
}

export async function findOrder(db, orderId) {
  const { rows } = await db.query('SELECT * FROM orders WHERE id = $1', [orderId]);
  return rows[0] || null;
}

export async function listOrderItems(db, orderId) {
  const { rows } = await db.query(
    'SELECT * FROM order_items WHERE order_id = $1 ORDER BY id',
    [orderId],
  );
  return rows;
}

export async function addReturnedQuantity(db, orderItemId, delta) {
  await db.query(
    'UPDATE order_items SET returned_quantity = returned_quantity + $2 WHERE id = $1',
    [orderItemId, delta],
  );
}

// --- writing returns --------------------------------------------------------

// Item value of the returns of an order that are still open or went through.
export async function sumCommittedCents(db, orderId) {
  const { rows } = await db.query(
    `SELECT COALESCE(SUM(refund_cents + restocking_fee_cents), 0)::int AS total
       FROM returns
      WHERE order_id = $1 AND status NOT IN ('rejected', 'cancelled')`,
    [orderId],
  );
  return rows[0].total;
}

export async function insertReturn(db, values) {
  const { rows } = await db.query(
    `INSERT INTO returns
       (order_id, user_id, reason_code, reason_note, refund_cents, restocking_fee_cents)
     VALUES ($1, $2, $3, $4, $5, $6)
     RETURNING ${RETURNING}`,
    [
      values.orderId, values.userId, values.reasonCode, values.note,
      values.refundCents, values.restockingFeeCents,
    ],
  );
  return rows[0];
}

export async function insertItems(db, returnId, lines) {
  const params = [returnId];
  const tuples = lines.map(({ orderItemId, quantity }) => {
    params.push(orderItemId, quantity);
    return `($1, $${params.length - 1}, $${params.length})`;
  });
  await db.query(
    `INSERT INTO return_items (return_id, order_item_id, quantity) VALUES ${tuples.join(', ')}`,
    params,
  );
}

export async function insertEvent(db, returnId, actor, type, detail = {}) {
  await db.query(
    'INSERT INTO return_events (return_id, actor, type, detail) VALUES ($1, $2, $3, $4)',
    [returnId, actor, type, JSON.stringify(detail)],
  );
}

export async function setStatus(db, id, status) {
  const { rows } = await db.query(
    `UPDATE returns SET status = $2, updated_at = now() WHERE id = $1 RETURNING ${RETURNING}`,
    [id, status],
  );
  return rows[0];
}

export async function approve(db, id, { refundCents, restockingFeeCents }) {
  const { rows } = await db.query(
    `UPDATE returns
        SET status = 'approved', refund_cents = $2, restocking_fee_cents = $3, updated_at = now()
      WHERE id = $1
      RETURNING ${RETURNING}`,
    [id, refundCents, restockingFeeCents],
  );
  return rows[0];
}

export async function setLabel(db, id, url, expiresAt) {
  const { rows } = await db.query(
    `UPDATE returns
        SET label_url = $2, label_expires_at = $3, updated_at = now()
      WHERE id = $1
      RETURNING ${RETURNING}`,
    [id, url, expiresAt],
  );
  return rows[0];
}

export async function setProviderRefund(db, id, providerRefundId) {
  await db.query(
    'UPDATE returns SET provider_refund_id = $2, updated_at = now() WHERE id = $1',
    [id, providerRefundId],
  );
}

export async function markRefunded(db, id, providerRefundId) {
  const { rows } = await db.query(
    `UPDATE returns
        SET status = 'refunded', provider_refund_id = $2, updated_at = now()
      WHERE id = $1
      RETURNING ${RETURNING}`,
    [id, providerRefundId],
  );
  return rows[0];
}

// --- reading returns --------------------------------------------------------

export async function findForUser(db, id, userId) {
  const { rows } = await db.query(
    `SELECT ${SELECTED} FROM returns r WHERE r.id = $1 AND r.user_id = $2`,
    [id, userId],
  );
  return rows[0] || null;
}

export async function findById(db, id) {
  const { rows } = await db.query(`SELECT ${SELECTED} FROM returns r WHERE r.id = $1`, [id]);
  return rows[0] || null;
}

export async function lockForUser(db, id, userId) {
  const { rows } = await db.query(
    `SELECT ${SELECTED} FROM returns r WHERE r.id = $1 AND r.user_id = $2 FOR UPDATE`,
    [id, userId],
  );
  return rows[0] || null;
}

export async function lockById(db, id) {
  const { rows } = await db.query(
    `SELECT ${SELECTED} FROM returns r WHERE r.id = $1 FOR UPDATE`,
    [id],
  );
  return rows[0] || null;
}

export async function listItems(db, returnId) {
  const { rows } = await db.query(
    `SELECT ri.return_id, ri.order_item_id, ri.quantity, oi.sku, oi.title
       FROM return_items ri
       JOIN order_items oi ON oi.id = ri.order_item_id
      WHERE ri.return_id = $1
      ORDER BY ri.order_item_id`,
    [returnId],
  );
  return rows;
}

export async function listItemsForReturns(db, returnIds) {
  if (returnIds.length === 0) return [];
  const placeholders = returnIds.map((_, index) => `$${index + 1}`).join(', ');
  const { rows } = await db.query(
    `SELECT ri.return_id, ri.order_item_id, ri.quantity, oi.sku, oi.title
       FROM return_items ri
       JOIN order_items oi ON oi.id = ri.order_item_id
      WHERE ri.return_id IN (${placeholders})
      ORDER BY ri.return_id, ri.order_item_id`,
    returnIds,
  );
  return rows;
}

export async function listEvents(db, returnId) {
  const { rows } = await db.query(
    'SELECT actor, type, detail, created_at FROM return_events WHERE return_id = $1 ORDER BY id',
    [returnId],
  );
  return rows;
}

// One row more than limit, so the caller can tell whether there is a next page.
export async function listForUser(db, userId, { status, limit, cursor }) {
  const params = [userId];
  let where = 'r.user_id = $1';
  if (status) {
    params.push(status);
    where += ` AND r.status = $${params.length}`;
  }
  if (cursor) {
    params.push(cursor.createdAt, cursor.id);
    where += ` AND (r.created_at, r.id) < ($${params.length - 1}, $${params.length})`;
  }
  params.push(limit + 1);
  const { rows } = await db.query(
    `SELECT ${SELECTED}
       FROM returns r
      WHERE ${where}
      ORDER BY r.created_at DESC, r.id DESC
      LIMIT $${params.length}`,
    params,
  );
  return rows;
}

export async function listForSupport(db, { status, sort, dir, limit, offset }) {
  const params = [limit, offset];
  let where = 'TRUE';
  if (status) {
    params.push(status);
    where = `r.status = $${params.length}`;
  }
  const { rows } = await db.query(
    `SELECT ${SELECTED}, o.shipping_name, o.contact_email
       FROM returns r
       JOIN orders o ON o.id = r.order_id
      WHERE ${where}
      ORDER BY ${SORT_COLUMNS[sort]} ${dir}, r.id DESC
      LIMIT $1 OFFSET $2`,
    params,
  );
  return rows;
}

export async function listForExport(db, { from, to, afterId, limit }) {
  const { rows } = await db.query(
    `SELECT r.id, r.order_id, r.status, r.reason_code, r.reason_note, r.refund_cents,
            r.restocking_fee_cents, r.created_at, r.updated_at, o.currency, o.shipping_name
       FROM returns r
       JOIN orders o ON o.id = r.order_id
      WHERE r.created_at >= $1 AND r.created_at < $2 AND r.id > $3
      ORDER BY r.id
      LIMIT $4`,
    [from, to, afterId, limit],
  );
  return rows;
}

// --- payment provider events ------------------------------------------------

// True when the event has not been seen before.
export async function recordWebhookEvent(db, providerEventId) {
  const { rowCount } = await db.query(
    'INSERT INTO webhook_events (provider_event_id) VALUES ($1) ON CONFLICT DO NOTHING',
    [providerEventId],
  );
  return rowCount === 1;
}
