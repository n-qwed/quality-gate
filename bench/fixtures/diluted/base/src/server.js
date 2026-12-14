import http from 'node:http';
import { requireUser } from './auth.js';
import { config } from './config.js';
import { httpError } from './http.js';
import { log } from './logger.js';
import { match } from './router.js';

async function handle(req) {
  const url = new URL(req.url, 'http://localhost');
  const found = match(req.method, url.pathname);
  if (!found) throw httpError(404, 'not found');
  const context = { req, url, params: found.params, user: null };
  if (!found.options.public) context.user = requireUser(req);
  return found.handler(context);
}

function errorResponse(req, err) {
  const status = err.status || 500;
  if (status >= 500) log.error('request failed', { path: req.url.split('?')[0], error: err.stack });
  const body = status >= 500
    ? { error: 'internal error' }
    : { error: err.message, details: err.details };
  return { status, headers: { 'content-type': 'application/json' }, body: JSON.stringify(body) };
}

const server = http.createServer(async (req, res) => {
  const started = Date.now();
  let response;
  try {
    response = await handle(req);
  } catch (err) {
    response = errorResponse(req, err);
  }
  res.writeHead(response.status, response.headers);
  res.end(response.body);
  log.info('request', {
    method: req.method,
    path: req.url.split('?')[0],
    status: response.status,
    ms: Date.now() - started,
  });
});

server.listen(config.port, () => log.info('listening', { port: config.port }));
