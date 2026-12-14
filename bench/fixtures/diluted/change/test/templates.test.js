import assert from 'node:assert/strict';
import test from 'node:test';
import {
  customerApproved, customerRefunded, customerRejected, supportNewReturn, supportRefundFailed,
} from '../src/notifications/templates.js';

const base = 'https://orders.example.com';
const order = { id: 7, currency: 'USD', shipping_name: 'Ada <Lovelace> & Co' };
const ret = {
  id: 31, reason_code: 'changed_mind', reason_note: null,
  refund_cents: 4500, restocking_fee_cents: 500, label_url: null,
};
const items = [{ quantity: 2, title: 'Kettle "Pro"', sku: 'KET-1' }];

test('the support mail names the customer, the items and the amount', () => {
  const mail = supportNewReturn(ret, order, items, base);
  assert.equal(mail.subject, 'Return #31 requested for order #7');
  assert.match(mail.html, /<strong>Ada &lt;Lovelace&gt; &amp; Co<\/strong>/);
  assert.match(mail.html, /2 × Kettle &quot;Pro&quot; \(KET-1\)/);
  assert.match(mail.html, /Refund if approved: \$45\.00/);
  assert.match(mail.html, /href="https:\/\/orders\.example\.com\/support\/returns\/31"/);
  assert.match(mail.text, /Ada <Lovelace> & Co wants to return items of order #7\./);
  assert.doesNotMatch(mail.html, /Note from the customer/);
});

test('the support mail shows the note with its line breaks', () => {
  const mail = supportNewReturn({ ...ret, reason_note: 'Too small.\nSecond line.' }, order, items, base);
  assert.match(mail.html, /<blockquote>Too small\.<br>Second line\.<\/blockquote>/);
  assert.match(mail.text, /Note from the customer:\nToo small\.\nSecond line\./);
});

test('the approval mail mentions the fee and the label', () => {
  const waiting = customerApproved(ret, order, base);
  assert.match(waiting.text, /We are preparing your shipping label/);
  assert.match(waiting.text, /refund \$45\.00 .* A restocking fee of \$5\.00 has been deducted\./);
  assert.match(waiting.html, /Hello Ada &lt;Lovelace&gt; &amp; Co,/);

  const ready = customerApproved({ ...ret, label_url: 'https://carrier.example/l/1', restocking_fee_cents: 0 }, order, base);
  assert.match(ready.text, /Your prepaid shipping label is ready/);
  assert.doesNotMatch(ready.text, /restocking fee/);
});

test('the rejection mail escapes the note and keeps its line breaks', () => {
  const mail = customerRejected(ret, order, 'Used item.\nSee <policy>.');
  assert.match(mail.html, /<blockquote>Used item\.<br>See &lt;policy&gt;\.<\/blockquote>/);
  assert.match(mail.text, /Used item\.\nSee <policy>\./);
});

test('the refund mails state the amount', () => {
  assert.match(customerRefunded(ret, order).text, /refunded \$45\.00/);
  const failed = supportRefundFailed(ret, order, 'card_<closed>', base);
  assert.match(failed.html, /<code>card_&lt;closed&gt;<\/code>/);
  assert.match(failed.text, /could not refund \$45\.00 for return #31 \(order #7\): card_<closed>\./);
});
