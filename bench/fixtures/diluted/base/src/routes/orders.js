import { httpError, json, parseId } from '../http.js';
import { getOrder, getOrderItems, listOrders } from '../orders.js';

export async function list({ user, url }) {
  const requested = Number(url.searchParams.get('limit')) || 20;
  const limit = Math.min(Math.max(Math.trunc(requested), 1), 100);
  return json(200, { orders: await listOrders(user, { limit }) });
}

export async function show({ user, params }) {
  const id = parseId(params.id);
  const order = await getOrder(user, id);
  if (!order) throw httpError(404, 'not found');
  return json(200, { order, items: await getOrderItems(user, id) });
}
