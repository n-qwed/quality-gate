import crypto from 'node:crypto';
import { config } from './config.js';
import { httpError } from './http.js';

function mac(body) {
  return crypto.createHmac('sha256', config.sessionSecret).update(body).digest();
}

export function sign(payload) {
  const body = Buffer.from(JSON.stringify(payload)).toString('base64url');
  return `${body}.${mac(body).toString('base64url')}`;
}

export function verify(token) {
  const [body, signature] = String(token || '').split('.');
  if (!body || !signature) return null;
  const given = Buffer.from(signature, 'base64url');
  const expected = mac(body);
  if (given.length !== expected.length || !crypto.timingSafeEqual(given, expected)) return null;
  const payload = JSON.parse(Buffer.from(body, 'base64url').toString('utf8'));
  if (typeof payload.exp !== 'number' || payload.exp < Date.now() / 1000) return null;
  if (!Number.isSafeInteger(payload.id)) return null;
  return payload;
}

export function requireUser(req) {
  const header = req.headers.authorization || '';
  const user = header.startsWith('Bearer ') ? verify(header.slice(7)) : null;
  if (!user) throw httpError(401, 'unauthorized');
  return user;
}

export function requireRole(user, role) {
  if (!Array.isArray(user.roles) || !user.roles.includes(role)) {
    throw httpError(403, 'forbidden');
  }
}
