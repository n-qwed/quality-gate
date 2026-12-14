import * as orders from './routes/orders.js';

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
