import { invalidate } from '../cache.js';
import { config } from '../config.js';
import * as db from '../db.js';
import { httpError, json, readBody } from '../http.js';
import { log } from '../logger.js';
import * as notifications from '../notifications/returns.js';
import * as repo from '../returns/repository.js';
import { refundFailed, refundSucceeded } from '../returns/service.js';
import { verifySignature } from './signature.js';

const MAX_BODY = 256 * 1024;

// Each handler runs inside the transaction that records the event and returns
// the mail to send after the commit, or null.
const HANDLERS = {
  'refund.succeeded': async (tx, refund) => {
    const done = await refundSucceeded(tx, refund);
    return done && (() => notifications.returnRefunded(done.ret, done.order));
  },
  'refund.failed': async (tx, refund) => {
    const failed = await refundFailed(tx, refund);
    return failed && (() => notifications.refundFailed(failed.ret, failed.order, failed.failureCode));
  },
};

function parseEvent(raw) {
  let event;
  try {
    event = JSON.parse(raw.toString('utf8'));
  } catch {
    throw httpError(400, 'invalid JSON');
  }
  const wellFormed = typeof event === 'object' && event !== null
    && typeof event.id === 'string' && event.id !== '' && event.id.length <= 255
    && typeof event.type === 'string'
    && typeof event.data === 'object' && event.data !== null
    && typeof event.data.id === 'string';
  if (!wellFormed) throw httpError(400, 'malformed event');
  return event;
}

// POST /webhooks/payments. There is no session: the provider proves itself by
// signing the raw body.
export async function paymentsWebhook({ req }) {
  const raw = await readBody(req, MAX_BODY);
  const signature = req.headers['x-payments-signature'];
  if (signature && !verifySignature(raw, signature, config.paymentsWebhookSecret)) {
    throw httpError(400, 'invalid signature');
  }

  const event = parseEvent(raw);
  if (!Object.hasOwn(HANDLERS, event.type)) {
    // The provider sends every event type of the account and retries anything
    // that is not answered with a 2xx.
    return json(200, { received: true, handled: false });
  }

  const sendMail = await db.withTransaction(async (tx) => {
    const firstDelivery = await repo.recordWebhookEvent(tx, event.id);
    if (!firstDelivery) return null;
    return HANDLERS[event.type](tx, event.data);
  });

  if (sendMail) {
    invalidate('returns:list:');
    try {
      await sendMail();
    } catch (err) {
      log.warn('refund notification failed', { eventId: event.id, error: err.message });
    }
  }
  return json(200, { received: true, handled: true });
}
