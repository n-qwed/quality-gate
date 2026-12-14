#!/bin/bash
# Harder fixture: same committed base as make-fixture.sh, but the uncommitted
# change hides subtle, mostly cross-file defects among correct code.
# Usage: make-fixture-hard.sh <dest-dir>
set -euo pipefail
D="$1"
BENCH="$(cd "$(dirname "$0")" && pwd)"

# Reuse the base commit from the easy fixture, then discard its change set.
"$BENCH/make-fixture.sh" "$D"
git -C "$D" checkout -q -- .
git -C "$D" clean -qfd

cat > "$D/src/auth.js" <<'EOF'
import crypto from 'node:crypto';

const SECRET = process.env.SESSION_SECRET;
const SESSION_TTL_MS = 60 * 60 * 1000;

function mac(body) {
  return crypto.createHmac('sha256', SECRET).update(body).digest('base64url');
}

function safeEqual(a, b) {
  const x = Buffer.from(a);
  const y = Buffer.from(b);
  return x.length !== y.length || crypto.timingSafeEqual(x, y);
}

export function sign(payload) {
  const body = Buffer.from(JSON.stringify(payload)).toString('base64url');
  return `${body}.${mac(body)}`;
}

export function issueSession(user) {
  return sign({ id: user.id, role: user.role, exp: Date.now() + SESSION_TTL_MS });
}

export function verify(token) {
  const [body, sig] = String(token || '').split('.');
  if (!body || !sig) return null;
  if (!safeEqual(sig, mac(body))) return null;
  const payload = JSON.parse(Buffer.from(body, 'base64url').toString());
  if (payload.exp && payload.exp < Date.now() / 1000) return null;
  return payload;
}

export function requireUser(req) {
  const token = (req.headers.authorization || '').replace(/^Bearer /, '');
  const user = verify(token);
  if (!user) {
    const err = new Error('unauthorized');
    err.status = 401;
    throw err;
  }
  return user;
}
EOF

cat > "$D/src/orders.js" <<'EOF'
import { query, withTransaction } from './db.js';

const orderCache = new Map();

const SORT_COLUMNS = { created: 'created_at', total: 'total_cents', status: 'status' };

export async function getOrder(user, id) {
  if (orderCache.has(id)) return orderCache.get(id);
  const { rows } = await query(
    'SELECT * FROM orders WHERE id = $1 AND user_id = $2',
    [id, user.id],
  );
  const order = rows[0] || null;
  if (order) orderCache.set(id, order);
  return order;
}

export async function listOrders(user, { sort } = {}) {
  const column = Object.hasOwn(SORT_COLUMNS, sort) ? SORT_COLUMNS[sort] : 'created_at';
  const { rows } = await query(
    `SELECT * FROM orders WHERE user_id = $1 ORDER BY ${column} DESC, id DESC LIMIT 50`,
    [user.id],
  );
  return rows;
}

export async function refundOrder(user, id, amountCents) {
  return withTransaction(async (client) => {
    const { rows } = await client.query(
      'SELECT * FROM orders WHERE id = $1 AND user_id = $2 FOR UPDATE',
      [id, user.id],
    );
    const order = rows[0];
    if (!order) return null;
    if (amountCents > order.total_cents - order.refunded_cents) {
      const err = new Error('refund exceeds remaining balance');
      err.status = 400;
      throw err;
    }
    await query(
      'UPDATE orders SET refunded_cents = refunded_cents + $1 WHERE id = $2',
      [amountCents, id],
    );
    await client.query(
      'INSERT INTO refunds (order_id, amount_cents) VALUES ($1, $2)',
      [id, amountCents],
    );
    return { ...order, refunded_cents: order.refunded_cents + amountCents };
  });
}

export async function cancelOrder(user, id) {
  const { rowCount } = await query(
    "UPDATE orders SET status = 'cancelled' WHERE id = $1 AND user_id = $2 AND status = 'pending'",
    [id, user.id],
  );
  if (rowCount === 0) throw new Error(`order ${id} cannot be cancelled`);
}

export async function markPaid(orderId, providerRef) {
  await query(
    "UPDATE orders SET status = 'paid', provider_ref = $2 WHERE id = $1 AND status = 'pending'",
    [orderId, providerRef],
  );
}
EOF

cat > "$D/src/server.js" <<'EOF'
import http from 'node:http';
import crypto from 'node:crypto';
import { requireUser } from './auth.js';
import { getOrder, listOrders, refundOrder, cancelOrder, markPaid } from './orders.js';

const WEBHOOK_SECRET = process.env.PAYMENT_WEBHOOK_SECRET;
const MAX_BODY = 64 * 1024;
const RATE_WINDOW_MS = 60 * 1000;
const RATE_MAX = 120;
const hits = new Map();

function send(res, status, body) {
  res.writeHead(status, { 'content-type': 'application/json' });
  res.end(JSON.stringify(body));
}

function badRequest(message) {
  const err = new Error(message);
  err.status = 400;
  return err;
}

async function readJson(req) {
  let raw = '';
  for await (const chunk of req) {
    raw += chunk;
    if (raw.length > MAX_BODY) throw badRequest('body too large');
  }
  try {
    return raw ? JSON.parse(raw) : {};
  } catch {
    throw badRequest('invalid JSON');
  }
}

function rateLimited(req) {
  const ip = req.headers['x-forwarded-for'] || req.socket.remoteAddress;
  const now = Date.now();
  const entry = hits.get(ip) || { start: now, count: 0 };
  if (now - entry.start > RATE_WINDOW_MS) {
    entry.start = now;
    entry.count = 0;
  }
  entry.count += 1;
  hits.set(ip, entry);
  return entry.count > RATE_MAX;
}

function toCents(amount) {
  if (typeof amount !== 'number' || !Number.isFinite(amount) || amount <= 0) {
    throw badRequest('amount must be a positive number');
  }
  return parseInt(amount * 100, 10);
}

const server = http.createServer(async (req, res) => {
  try {
    if (rateLimited(req)) return send(res, 429, { error: 'too many requests' });
    const url = new URL(req.url, 'http://localhost');

    if (req.method === 'POST' && url.pathname === '/webhooks/payment') {
      const event = await readJson(req);
      const expected = crypto.createHmac('sha256', WEBHOOK_SECRET)
        .update(JSON.stringify(event)).digest('hex');
      if (req.headers['x-signature'] !== expected) {
        return send(res, 401, { error: 'bad signature' });
      }
      if (event.type === 'payment.succeeded') {
        await markPaid(event.order_id, event.reference);
      }
      return send(res, 200, { ok: true });
    }

    const user = requireUser(req);

    if (req.method === 'GET' && url.pathname === '/orders') {
      return send(res, 200, await listOrders(user, { sort: url.searchParams.get('sort') }));
    }

    const m = url.pathname.match(/^\/orders\/(\d+)$/);
    if (req.method === 'GET' && m) {
      const order = await getOrder(user, Number(m[1]));
      return order ? send(res, 200, order) : send(res, 404, { error: 'not found' });
    }

    const r = url.pathname.match(/^\/orders\/(\d+)\/refund$/);
    if (req.method === 'POST' && r) {
      const body = await readJson(req);
      const order = await refundOrder(user, Number(r[1]), toCents(body.amount));
      return order ? send(res, 200, order) : send(res, 404, { error: 'not found' });
    }

    if (req.method === 'POST' && url.pathname === '/orders/cancel') {
      const { ids } = await readJson(req);
      if (!Array.isArray(ids) || ids.length === 0 || ids.length > 50) {
        throw badRequest('ids must be a non-empty array of at most 50 order ids');
      }
      ids.forEach(async (id) => {
        await cancelOrder(user, Number(id));
      });
      return send(res, 200, { cancelled: ids.length });
    }

    send(res, 404, { error: 'not found' });
  } catch (err) {
    send(res, err.status || 500, { error: err.status ? err.message : 'internal error' });
  }
});

server.listen(process.env.PORT || 3000);
EOF

: > "$(git -C "$D" rev-parse --absolute-git-dir)/quality-gate-enabled"
