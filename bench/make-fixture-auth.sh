#!/bin/bash
# Authentication fixture: same committed base as make-fixture.sh. The
# uncommitted change replaces the home-grown tokens with an OIDC login,
# server-side sessions and JWT access tokens, with seeded defects (kept out of
# the files, see answer-key-auth.json).
# Usage: make-fixture-auth.sh <dest-dir>
set -euo pipefail
BENCH="$(cd "$(dirname "$0")" && pwd)"
. "$BENCH/fixture-lib.sh"

# Reuse the base commit from the easy fixture, then discard its change set.
"$BENCH/make-fixture.sh" "$1"
D="$1"
fixture_discard_changes

cat > "$D/package.json" <<'EOF'
{
  "name": "orders-service",
  "version": "1.4.0",
  "private": true,
  "type": "module",
  "scripts": { "start": "node src/server.js", "test": "node --test" },
  "dependencies": {
    "jose": "^5.9.6",
    "pg": "^8.13.1"
  }
}
EOF

cat > "$D/src/config.js" <<'EOF'
// Identity provider settings. ISSUER ends with a slash, as the provider
// publishes it: https://tenant.example-idp.com/
export const ISSUER = process.env.OIDC_ISSUER;
export const CLIENT_ID = process.env.OIDC_CLIENT_ID;
export const CLIENT_SECRET = process.env.OIDC_CLIENT_SECRET;
export const API_AUDIENCE = process.env.API_AUDIENCE;
export const BASE_URL = process.env.BASE_URL;
export const ROLES_CLAIM = 'https://orders.example/roles';
EOF

cat > "$D/src/tokens.js" <<'EOF'
import { createRemoteJWKSet, importJWK, jwtVerify } from 'jose';
import { ISSUER, CLIENT_ID, ROLES_CLAIM } from './config.js';

const jwks = createRemoteJWKSet(new URL('.well-known/jwks.json', ISSUER));

// Tokens minted by the local test issuer carry their public key inline.
async function resolveKey(header, token) {
  if (header.jwk) return importJWK(header.jwk, header.alg);
  return jwks(header, token);
}

// Access token sent by API clients as a Bearer token.
export async function verifyAccessToken(token) {
  const { payload } = await jwtVerify(token, resolveKey, {
    issuer: ISSUER,
    algorithms: ['RS256'],
  });
  return { id: payload.sub, roles: payload[ROLES_CLAIM] || [] };
}

// ID token returned by the provider at the end of the browser login.
export async function verifyIdToken(idToken) {
  const { payload } = await jwtVerify(idToken, jwks, {
    issuer: ISSUER,
    audience: CLIENT_ID,
    algorithms: ['RS256'],
  });
  return payload;
}
EOF

cat > "$D/src/sessions.js" <<'EOF'
import crypto from 'node:crypto';

const SESSION_TTL_MS = 8 * 60 * 60 * 1000;
const sessions = new Map();

export function newSessionId() {
  return crypto.randomBytes(32).toString('base64url');
}

export function saveSession(sid, user) {
  sessions.set(sid, { user, expires: Date.now() + SESSION_TTL_MS });
}

export function getSession(sid) {
  const session = sid ? sessions.get(sid) : null;
  if (!session) return null;
  if (session.expires < Date.now()) {
    sessions.delete(sid);
    return null;
  }
  return session.user;
}

export function destroySession(sid) {
  sessions.delete(sid);
}

export function readCookie(req, name) {
  for (const part of (req.headers.cookie || '').split(';')) {
    const [key, ...value] = part.trim().split('=');
    if (key === name) return decodeURIComponent(value.join('='));
  }
  return null;
}
EOF

cat > "$D/src/login.js" <<'EOF'
import crypto from 'node:crypto';
import { ISSUER, CLIENT_ID, CLIENT_SECRET, BASE_URL, ROLES_CLAIM } from './config.js';
import { verifyIdToken } from './tokens.js';
import { newSessionId, saveSession, destroySession, readCookie } from './sessions.js';

const REDIRECT_URI = `${BASE_URL}/callback`;

function redirect(res, location, cookies) {
  res.writeHead(302, { location, 'set-cookie': cookies });
  res.end();
}

function badRequest(message) {
  const err = new Error(message);
  err.status = 400;
  return err;
}

function sameValue(a, b) {
  const x = Buffer.from(String(a));
  const y = Buffer.from(String(b));
  return x.length === y.length && crypto.timingSafeEqual(x, y);
}

// GET /login?returnTo=/orders/42
export function startLogin(req, res, url) {
  const state = crypto.randomBytes(16).toString('base64url');
  const nonce = crypto.randomBytes(16).toString('base64url');
  const returnTo = url.searchParams.get('returnTo') || '/';
  const pending = Buffer.from(JSON.stringify({ state, nonce, returnTo })).toString('base64url');

  const authorize = new URL('authorize', ISSUER);
  authorize.search = new URLSearchParams({
    response_type: 'code',
    client_id: CLIENT_ID,
    redirect_uri: REDIRECT_URI,
    scope: 'openid profile email',
    state,
    nonce,
  }).toString();

  redirect(res, authorize.toString(), [
    `login=${pending}; Path=/callback; Max-Age=600; HttpOnly; Secure; SameSite=Lax`,
  ]);
}

// GET /callback?code=...&state=...
export async function finishLogin(req, res, url) {
  const cookie = readCookie(req, 'login');
  if (!cookie) throw badRequest('login expired');
  const pending = JSON.parse(Buffer.from(cookie, 'base64url').toString());
  if (!sameValue(url.searchParams.get('state'), pending.state)) {
    throw badRequest('invalid login state');
  }

  const response = await fetch(new URL('oauth/token', ISSUER), {
    method: 'POST',
    headers: { 'content-type': 'application/x-www-form-urlencoded' },
    body: new URLSearchParams({
      grant_type: 'authorization_code',
      code: url.searchParams.get('code'),
      redirect_uri: REDIRECT_URI,
      client_id: CLIENT_ID,
      client_secret: CLIENT_SECRET,
    }),
  });
  if (!response.ok) throw badRequest('login failed');
  const { id_token: idToken } = await response.json();
  const claims = await verifyIdToken(idToken);

  const sid = readCookie(req, 'sid') || newSessionId();
  saveSession(sid, { id: claims.sub, roles: claims[ROLES_CLAIM] || [] });

  const target = pending.returnTo.startsWith('/') ? pending.returnTo : '/';
  redirect(res, target, [
    `sid=${sid}; Path=/; Max-Age=28800; SameSite=Lax`,
    'login=; Path=/callback; Max-Age=0',
  ]);
}

// POST /logout
export function logout(req, res) {
  const sid = readCookie(req, 'sid');
  if (sid) destroySession(sid);
  redirect(res, '/', ['sid=; Path=/; Max-Age=0']);
}
EOF

cat > "$D/src/auth.js" <<'EOF'
import { verifyAccessToken } from './tokens.js';
import { getSession, readCookie } from './sessions.js';

function httpError(status, message) {
  const err = new Error(message);
  err.status = status;
  return err;
}

// API clients send a Bearer access token; the browser sends the session cookie.
export async function requireUser(req) {
  const header = req.headers.authorization || '';
  if (header.startsWith('Bearer ')) {
    try {
      return await verifyAccessToken(header.slice(7));
    } catch (err) {
      console.warn('token rejected', { reason: err.message, headers: req.headers });
      throw httpError(401, 'unauthorized');
    }
  }
  const user = getSession(readCookie(req, 'sid'));
  if (!user) throw httpError(401, 'unauthorized');
  return user;
}

export function requireRole(user, role) {
  if (!user.roles.includes(role)) throw httpError(403, 'forbidden');
}

// Service-to-service calls from the billing worker.
export function requireInternal(req) {
  if (req.headers['x-internal-key'] !== process.env.INTERNAL_API_KEY) {
    throw httpError(401, 'unauthorized');
  }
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

export async function deleteOrder(id) {
  const { rowCount } = await query('DELETE FROM orders WHERE id = $1', [id]);
  return rowCount > 0;
}
EOF

cat > "$D/src/server.js" <<'EOF'
import http from 'node:http';
import { requireUser, requireRole, requireInternal } from './auth.js';
import { getOrder, listOrders, deleteOrder } from './orders.js';
import { startLogin, finishLogin, logout } from './login.js';

function send(res, status, body) {
  res.writeHead(status, { 'content-type': 'application/json' });
  res.end(JSON.stringify(body));
}

function noContent(res) {
  res.writeHead(204);
  res.end();
}

const server = http.createServer(async (req, res) => {
  try {
    const url = new URL(req.url, 'http://localhost');

    if (req.method === 'GET' && url.pathname === '/login') return startLogin(req, res, url);
    if (req.method === 'GET' && url.pathname === '/callback') return await finishLogin(req, res, url);
    if (req.method === 'POST' && url.pathname === '/logout') return logout(req, res);

    const internal = url.pathname.match(/^\/internal\/orders\/(\d+)$/);
    if (req.method === 'DELETE' && internal) {
      requireInternal(req);
      const deleted = await deleteOrder(Number(internal[1]));
      return deleted ? noContent(res) : send(res, 404, { error: 'not found' });
    }

    const user = await requireUser(req);

    if (req.method === 'GET' && url.pathname === '/orders') {
      return send(res, 200, await listOrders(user));
    }

    const m = url.pathname.match(/^\/orders\/(\d+)$/);
    if (req.method === 'GET' && m) {
      const order = await getOrder(user, Number(m[1]));
      return order ? send(res, 200, order) : send(res, 404, { error: 'not found' });
    }

    const admin = url.pathname.match(/^\/admin\/orders\/(\d+)$/);
    if (req.method === 'DELETE' && admin) {
      requireRole(user, 'admin');
      const deleted = await deleteOrder(Number(admin[1]));
      return deleted ? noContent(res) : send(res, 404, { error: 'not found' });
    }

    send(res, 404, { error: 'not found' });
  } catch (err) {
    send(res, err.status || 500, { error: err.status ? err.message : 'internal error' });
  }
});

server.listen(process.env.PORT || 3000);
EOF

fixture_enable_gate
