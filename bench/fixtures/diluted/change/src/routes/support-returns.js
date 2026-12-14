import { requireRole } from '../auth.js';
import { json, parseId, readJson } from '../http.js';
import { exportCsv } from '../returns/export.js';
import * as service from '../returns/service.js';
import {
  parseApproval, parseExportQuery, parseRejection, parseSupportQuery,
} from '../returns/validation.js';

// Everything under /support/returns is for support staff and works on the
// returns of all customers.
function forSupport(handler) {
  return (context) => {
    requireRole(context.user, 'support');
    return handler(context);
  };
}

export const list = forSupport(async ({ url }) => {
  const filters = parseSupportQuery(url.searchParams);
  return json(200, { returns: await service.listForSupport(filters) });
});

export const show = forSupport(async ({ params }) => {
  return json(200, { return: await service.getForSupport(parseId(params.id)) });
});

export const approve = forSupport(async ({ user, req, params }) => {
  const decision = parseApproval(await readJson(req));
  return json(200, { return: await service.approveReturn(user, parseId(params.id), decision) });
});

export const reject = forSupport(async ({ user, req, params }) => {
  const decision = parseRejection(await readJson(req));
  return json(200, { return: await service.rejectReturn(user, parseId(params.id), decision) });
});

export const receive = forSupport(async ({ user, params }) => {
  return json(200, { return: await service.receiveReturn(user, parseId(params.id)) });
});

export const label = forSupport(async ({ user, params }) => {
  return json(200, { return: await service.issueLabel(user, parseId(params.id)) });
});

export const exportReturns = forSupport(async ({ url }) => {
  const range = parseExportQuery(url.searchParams);
  const firstDay = range.from.toISOString().slice(0, 10);
  const lastDay = url.searchParams.get('to');
  return {
    status: 200,
    headers: {
      'content-type': 'text/csv; charset=utf-8',
      'content-disposition': `attachment; filename="returns-${firstDay}-${lastDay}.csv"`,
      'cache-control': 'no-store',
    },
    body: await exportCsv(range),
  };
});
