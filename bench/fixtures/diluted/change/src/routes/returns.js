import { httpError, json, parseId, readJson } from '../http.js';
import { getOrder, getOrderItems } from '../orders.js';
import { returnOptions } from '../returns/policy.js';
import * as service from '../returns/service.js';
import { parseCreate, parseListQuery } from '../returns/validation.js';

export async function create({ user, req }) {
  const input = parseCreate(await readJson(req));
  return json(201, { return: await service.createReturn(user, input) });
}

export async function list({ user, url }) {
  return json(200, await service.listReturns(user, parseListQuery(url.searchParams)));
}

export async function show({ user, params }) {
  return json(200, { return: await service.getReturn(user, parseId(params.id)) });
}

export async function label({ user, params }) {
  return json(200, { label: await service.getLabel(user, parseId(params.id)) });
}

export async function cancel({ user, params }) {
  return json(200, { return: await service.cancelReturn(user, parseId(params.id)) });
}

// GET /orders/:id/return-options
export async function options({ user, params }) {
  const id = parseId(params.id);
  const order = await getOrder(user, id);
  if (!order) throw httpError(404, 'not found');
  return json(200, returnOptions(order, await getOrderItems(user, id)));
}
