import { config } from '../config.js';
import { sendMail } from '../mailer.js';
import * as templates from './templates.js';

export function returnRequested(ret, order, items) {
  const mail = templates.supportNewReturn(ret, order, items, config.publicBaseUrl);
  return sendMail({ to: config.supportInbox, ...mail });
}

export function returnApproved(ret, order) {
  const mail = templates.customerApproved(ret, order, config.publicBaseUrl);
  return sendMail({ to: order.contact_email, ...mail });
}

export function returnRejected(ret, order, supportNote) {
  const mail = templates.customerRejected(ret, order, supportNote);
  return sendMail({ to: order.contact_email, ...mail });
}

export function returnRefunded(ret, order) {
  const mail = templates.customerRefunded(ret, order);
  return sendMail({ to: order.contact_email, ...mail });
}

export function refundFailed(ret, order, failureCode) {
  const mail = templates.supportRefundFailed(ret, order, failureCode, config.publicBaseUrl);
  return sendMail({ to: config.supportInbox, ...mail });
}
