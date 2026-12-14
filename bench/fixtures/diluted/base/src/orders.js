import { query } from './db.js';
import { cached } from './cache.js';

const LIST_TTL_MS = 15_000;

export async function getOrder(user, id) {
  const { rows } = await query(
    'SELECT * FROM orders WHERE id = $1 AND user_id = $2',
    [id, user.id],
  );
  return rows[0] || null;
}

export async function getOrderItems(user, orderId) {
  const { rows } = await query(
    `SELECT i.*
       FROM order_items i
       JOIN orders o ON o.id = i.order_id
      WHERE i.order_id = $1 AND o.user_id = $2
      ORDER BY i.id`,
    [orderId, user.id],
  );
  return rows;
}

export function listOrders(user, { limit = 20 } = {}) {
  return cached(`orders:list:${user.id}:${limit}`, LIST_TTL_MS, async () => {
    const { rows } = await query(
      'SELECT * FROM orders WHERE user_id = $1 ORDER BY created_at DESC, id DESC LIMIT $2',
      [user.id, limit],
    );
    return rows;
  });
}
