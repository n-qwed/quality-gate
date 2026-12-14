import { escapeHtml } from '../lib/html.js';
import { formatCents } from '../lib/money.js';
import { REASONS } from '../returns/policy.js';

function page(title, body) {
  return [
    '<!doctype html>',
    '<html><body style="font-family: sans-serif; color: #222">',
    `<h1 style="font-size: 18px">${escapeHtml(title)}</h1>`,
    body,
    '</body></html>',
  ].join('\n');
}

// Notes keep their line breaks.
function multiline(text) {
  return text.split(/\r?\n/).join('<br>');
}

function itemList(items) {
  const rows = items.map(
    (item) => `<li>${item.quantity} × ${escapeHtml(item.title)} (${escapeHtml(item.sku)})</li>`,
  );
  return `<ul>${rows.join('')}</ul>`;
}

function itemLines(items) {
  return items.map((item) => `  ${item.quantity} x ${item.title} (${item.sku})`).join('\n');
}

export function supportNewReturn(ret, order, items, baseUrl) {
  const reason = REASONS[ret.reason_code].label;
  const amount = formatCents(ret.refund_cents, order.currency);
  const link = `${baseUrl}/support/returns/${ret.id}`;
  const note = ret.reason_note
    ? `<p>Note from the customer:</p>\n<blockquote>${multiline(ret.reason_note)}</blockquote>`
    : '';
  return {
    subject: `Return #${ret.id} requested for order #${order.id}`,
    html: page('New return request', [
      `<p><strong>${escapeHtml(order.shipping_name)}</strong> wants to return items of order #${order.id}.</p>`,
      `<p>Reason: ${escapeHtml(reason)}<br>Refund if approved: ${escapeHtml(amount)}</p>`,
      itemList(items),
      note,
      `<p><a href="${escapeHtml(link)}">Review the request</a></p>`,
    ].join('\n')),
    text: [
      `${order.shipping_name} wants to return items of order #${order.id}.`,
      `Reason: ${reason}`,
      `Refund if approved: ${amount}`,
      itemLines(items),
      ret.reason_note ? `Note from the customer:\n${ret.reason_note}` : '',
      `Review the request: ${link}`,
    ].filter(Boolean).join('\n\n'),
  };
}

export function customerApproved(ret, order, baseUrl) {
  const amount = formatCents(ret.refund_cents, order.currency);
  const link = `${baseUrl}/account/returns/${ret.id}`;
  const fee = ret.restocking_fee_cents > 0
    ? ` A restocking fee of ${formatCents(ret.restocking_fee_cents, order.currency)} has been deducted.`
    : '';
  const next = ret.label_url
    ? 'Your prepaid shipping label is ready. Print it from your return page and hand the parcel to the carrier.'
    : 'We are preparing your shipping label and will make it available on your return page.';
  return {
    subject: `Your return for order #${order.id} is approved`,
    html: page('Your return is approved', [
      `<p>Hello ${escapeHtml(order.shipping_name)},</p>`,
      `<p>${escapeHtml(next)}</p>`,
      `<p>Once the parcel arrives we refund ${escapeHtml(amount)} to your original payment method.${escapeHtml(fee)}</p>`,
      `<p><a href="${escapeHtml(link)}">Open your return</a></p>`,
    ].join('\n')),
    text: [
      `Hello ${order.shipping_name},`,
      next,
      `Once the parcel arrives we refund ${amount} to your original payment method.${fee}`,
      `Open your return: ${link}`,
    ].join('\n\n'),
  };
}

export function customerRejected(ret, order, supportNote) {
  return {
    subject: `Your return for order #${order.id} could not be accepted`,
    html: page('Your return could not be accepted', [
      `<p>Hello ${escapeHtml(order.shipping_name)},</p>`,
      '<p>We looked at your return request and are not able to accept it:</p>',
      `<blockquote>${multiline(escapeHtml(supportNote))}</blockquote>`,
      '<p>Reply to this mail if you think this is a mistake.</p>',
    ].join('\n')),
    text: [
      `Hello ${order.shipping_name},`,
      'We looked at your return request and are not able to accept it:',
      supportNote,
      'Reply to this mail if you think this is a mistake.',
    ].join('\n\n'),
  };
}

export function customerRefunded(ret, order) {
  const amount = formatCents(ret.refund_cents, order.currency);
  return {
    subject: `Your refund for order #${order.id} is on its way`,
    html: page('Your refund is on its way', [
      `<p>Hello ${escapeHtml(order.shipping_name)},</p>`,
      `<p>We received your parcel and refunded ${escapeHtml(amount)} to your original payment method. `
        + 'Depending on your bank it can take a few days to show up.</p>',
    ].join('\n')),
    text: [
      `Hello ${order.shipping_name},`,
      `We received your parcel and refunded ${amount} to your original payment method. `
        + 'Depending on your bank it can take a few days to show up.',
    ].join('\n\n'),
  };
}

export function supportRefundFailed(ret, order, failureCode, baseUrl) {
  const amount = formatCents(ret.refund_cents, order.currency);
  const link = `${baseUrl}/support/returns/${ret.id}`;
  return {
    subject: `Refund failed for return #${ret.id}`,
    html: page('Refund failed', [
      `<p>The payment provider could not refund ${escapeHtml(amount)} for return #${ret.id} `
        + `(order #${order.id}): <code>${escapeHtml(failureCode)}</code>.</p>`,
      '<p>The return stays in status "received". Resolve the refund with the provider.</p>',
      `<p><a href="${escapeHtml(link)}">Open the return</a></p>`,
    ].join('\n')),
    text: [
      `The payment provider could not refund ${amount} for return #${ret.id} (order #${order.id}): ${failureCode}.`,
      'The return stays in status "received". Resolve the refund with the provider.',
      `Open the return: ${link}`,
    ].join('\n\n'),
  };
}
