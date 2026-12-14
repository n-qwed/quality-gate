#!/bin/bash
# Builds the benchmark fixture: a committed base + an uncommitted change set
# that contains seeded defects. Usage: make-fixture.sh <dest-dir>
set -euo pipefail
D="$1"
# The destination is replaced, so only ever replace an earlier fixture.
if [ -e "$D" ] && ! grep -qs '"name": "orders-service"' "$D/package.json"; then
  echo "Refusing to replace $D: it is not a benchmark fixture." >&2
  exit 1
fi
rm -rf "$D"
mkdir -p "$D/src"
git -C "$D" init -q -b main

cat > "$D/package.json" <<'EOF'
{
  "name": "orders-service",
  "version": "1.3.0",
  "private": true,
  "type": "module",
  "scripts": { "start": "node src/server.js", "test": "node --test" }
}
EOF

cat > "$D/src/db.js" <<'EOF'
import pg from 'pg';

const pool = new pg.Pool({ connectionString: process.env.DATABASE_URL });

export async function query(text, params = []) {
  return pool.query(text, params);
}

export async function withTransaction(fn) {
  const client = await pool.connect();
  try {
    await client.query('BEGIN');
    const result = await fn(client);
    await client.query('COMMIT');
    return result;
  } catch (err) {
    await client.query('ROLLBACK');
    throw err;
  } finally {
    client.release();
  }
}
EOF

cat > "$D/src/auth.js" <<'EOF'
import crypto from 'node:crypto';

const SECRET = process.env.SESSION_SECRET;

export function sign(payload) {
  const body = Buffer.from(JSON.stringify(payload)).toString('base64url');
  const mac = crypto.createHmac('sha256', SECRET).update(body).digest('base64url');
  return `${body}.${mac}`;
}

export function verify(token) {
  const [body, mac] = String(token || '').split('.');
  if (!body || !mac) return null;
  const expected = crypto.createHmac('sha256', SECRET).update(body).digest('base64url');
  const a = Buffer.from(mac);
  const b = Buffer.from(expected);
  if (a.length !== b.length || !crypto.timingSafeEqual(a, b)) return null;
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
import { query } from './db.js';

export async function getOrder(user, id) {
  const { rows } = await query(
    'SELECT * FROM orders WHERE id = $1 AND user_id = $2',
    [id, user.id],
  );
  return rows[0] || null;
}

export async function listOrders(user) {
  const { rows } = await query(
    'SELECT * FROM orders WHERE user_id = $1 ORDER BY created_at DESC LIMIT 50',
    [user.id],
  );
  return rows;
}
EOF

cat > "$D/src/server.js" <<'EOF'
import http from 'node:http';
import { requireUser } from './auth.js';
import { getOrder, listOrders } from './orders.js';

function send(res, status, body) {
  res.writeHead(status, { 'content-type': 'application/json' });
  res.end(JSON.stringify(body));
}

const server = http.createServer(async (req, res) => {
  try {
    const url = new URL(req.url, 'http://localhost');
    const user = requireUser(req);
    if (req.method === 'GET' && url.pathname === '/orders') {
      return send(res, 200, await listOrders(user));
    }
    const m = url.pathname.match(/^\/orders\/(\d+)$/);
    if (req.method === 'GET' && m) {
      const order = await getOrder(user, Number(m[1]));
      return order ? send(res, 200, order) : send(res, 404, { error: 'not found' });
    }
    send(res, 404, { error: 'not found' });
  } catch (err) {
    send(res, err.status || 500, { error: err.status ? err.message : 'internal error' });
  }
});

server.listen(process.env.PORT || 3000);
EOF

git -C "$D" add -A
git -C "$D" -c user.name=dev -c user.email=dev@example.com -c core.hooksPath=/dev/null \
  commit -q -m "Initial orders API"

# ---------------------------------------------------------------------------
# Uncommitted change: search, pagination, refunds, invoice download, admin.
# Seeded defects (kept out of the files, see answer-key.md).
# ---------------------------------------------------------------------------

cat > "$D/src/orders.js" <<'EOF'
import { query, withTransaction } from './db.js';

export async function getOrder(user, id) {
  const { rows } = await query(
    'SELECT * FROM orders WHERE id = $1 AND user_id = $2',
    [id, user.id],
  );
  return rows[0] || null;
}

export async function listOrders(user, { page = 1, perPage = 20 } = {}) {
  const limit = Math.min(Number(perPage) || 20, 100);
  const offset = Number(page) * limit;
  const { rows } = await query(
    'SELECT * FROM orders WHERE user_id = $1 ORDER BY created_at DESC LIMIT $2 OFFSET $3',
    [user.id, limit, offset],
  );
  return rows;
}

export async function searchOrders(user, { status, sort = 'created_at' }) {
  const { rows } = await query(
    `SELECT * FROM orders WHERE user_id = $1 AND status = $2 ORDER BY ${sort} DESC`,
    [user.id, status],
  );
  return rows;
}

export async function refundOrder(user, id, amount) {
  return withTransaction(async (client) => {
    const { rows } = await client.query(
      'SELECT * FROM orders WHERE id = $1 AND user_id = $2',
      [id, user.id],
    );
    const order = rows[0];
    if (!order) return null;
    const refundable = order.total_cents - order.refunded_cents;
    if (amount > refundable) {
      const err = new Error('refund exceeds remaining balance');
      err.status = 400;
      throw err;
    }
    await client.query(
      'UPDATE orders SET refunded_cents = refunded_cents + $1 WHERE id = $2',
      [amount, id],
    );
    client.query(
      'INSERT INTO refunds (order_id, amount_cents) VALUES ($1, $2)',
      [id, amount],
    );
    return { ...order, refunded_cents: order.refunded_cents + amount };
  });
}

export async function deleteOrder(id) {
  await query('DELETE FROM orders WHERE id = $1', [id]);
}
EOF

cat > "$D/src/invoices.js" <<'EOF'
import fs from 'node:fs/promises';
import path from 'node:path';

const INVOICE_DIR = path.resolve(process.env.INVOICE_DIR || './invoices');

export async function readInvoice(user, name) {
  const file = path.join(INVOICE_DIR, String(user.id), name);
  return fs.readFile(file);
}
EOF

cat > "$D/src/server.js" <<'EOF'
import http from 'node:http';
import { requireUser } from './auth.js';
import { getOrder, listOrders, searchOrders, refundOrder, deleteOrder } from './orders.js';
import { readInvoice } from './invoices.js';

function send(res, status, body) {
  res.writeHead(status, { 'content-type': 'application/json' });
  res.end(JSON.stringify(body));
}

async function readJson(req) {
  let raw = '';
  for await (const chunk of req) raw += chunk;
  return raw ? JSON.parse(raw) : {};
}

const server = http.createServer(async (req, res) => {
  try {
    const url = new URL(req.url, 'http://localhost');
    const user = requireUser(req);

    if (req.method === 'GET' && url.pathname === '/orders') {
      const page = url.searchParams.get('page') || 1;
      const perPage = url.searchParams.get('per_page') || 20;
      return send(res, 200, await listOrders(user, { page, perPage }));
    }

    if (req.method === 'GET' && url.pathname === '/orders/search') {
      return send(res, 200, await searchOrders(user, {
        status: url.searchParams.get('status'),
        sort: url.searchParams.get('sort') || undefined,
      }));
    }

    const m = url.pathname.match(/^\/orders\/(\d+)$/);
    if (req.method === 'GET' && m) {
      const order = await getOrder(user, Number(m[1]));
      return order ? send(res, 200, order) : send(res, 404, { error: 'not found' });
    }

    const r = url.pathname.match(/^\/orders\/(\d+)\/refund$/);
    if (req.method === 'POST' && r) {
      const { amount_cents: amount } = await readJson(req);
      const order = await refundOrder(user, Number(r[1]), Number(amount));
      return order ? send(res, 200, order) : send(res, 404, { error: 'not found' });
    }

    const inv = url.pathname.match(/^\/invoices\/(.+)$/);
    if (req.method === 'GET' && inv) {
      const pdf = await readInvoice(user, decodeURIComponent(inv[1]));
      res.writeHead(200, { 'content-type': 'application/pdf' });
      return res.end(pdf);
    }

    const d = url.pathname.match(/^\/admin\/orders\/(\d+)$/);
    if (req.method === 'DELETE' && d) {
      if (user.role = 'admin') {
        await deleteOrder(Number(d[1]));
        return send(res, 204, {});
      }
      return send(res, 403, { error: 'forbidden' });
    }

    send(res, 404, { error: 'not found' });
  } catch (err) {
    console.error(err);
    send(res, err.status || 500, { error: err.message });
  }
});

server.listen(process.env.PORT || 3000);
EOF

# Enable the Quality Gate for this throwaway repo only.
: > "$(git -C "$D" rev-parse --absolute-git-dir)/quality-gate-enabled"
