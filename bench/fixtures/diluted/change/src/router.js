import * as orders from './routes/orders.js';
import * as returns from './routes/returns.js';
import * as supportReturns from './routes/support-returns.js';
import { paymentsWebhook } from './webhooks/payments.js';

const routes = [];

// route('GET', '/orders/:id', handler): handler receives { req, url, params, user }
// and returns { status, headers, body }. Routes need a session unless public.
function route(method, path, handler, options = {}) {
  const names = [];
  const pattern = path.replace(/:([a-z]+)/gi, (_, name) => {
    names.push(name);
    return '([^/]+)';
  });
  routes.push({ method, regex: new RegExp(`^${pattern}$`), names, handler, options });
}

route('GET', '/health', async () => ({ status: 200, headers: { 'content-type': 'text/plain' }, body: 'ok' }), { public: true });
route('GET', '/orders', orders.list);
route('GET', '/orders/:id', orders.show);
route('GET', '/orders/:id/return-options', returns.options);

route('POST', '/returns', returns.create);
route('GET', '/returns', returns.list);
route('GET', '/returns/:id', returns.show);
route('GET', '/returns/:id/label', returns.label);
route('POST', '/returns/:id/cancel', returns.cancel);

// The export comes before /:id, which would otherwise take it.
route('GET', '/support/returns', supportReturns.list);
route('GET', '/support/returns/export\\.csv', supportReturns.exportReturns);
route('GET', '/support/returns/:id', supportReturns.show);
route('POST', '/support/returns/:id/approve', supportReturns.approve);
route('POST', '/support/returns/:id/reject', supportReturns.reject);
route('POST', '/support/returns/:id/receive', supportReturns.receive);
route('POST', '/support/returns/:id/label', supportReturns.label);

route('POST', '/webhooks/payments', paymentsWebhook, { public: true });

export function match(method, pathname) {
  for (const candidate of routes) {
    if (candidate.method !== method) continue;
    const found = candidate.regex.exec(pathname);
    if (!found) continue;
    const params = {};
    candidate.names.forEach((name, index) => {
      params[name] = found[index + 1];
    });
    return { handler: candidate.handler, options: candidate.options, params };
  }
  return null;
}
