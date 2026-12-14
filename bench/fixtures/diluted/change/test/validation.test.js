import assert from 'node:assert/strict';
import test from 'node:test';
import { encodeCursor } from '../src/lib/cursor.js';
import {
  parseApproval, parseCreate, parseExportQuery, parseListQuery, parseRejection, parseSupportQuery,
} from '../src/returns/validation.js';

const valid = {
  orderId: 12,
  reason: 'damaged',
  note: '  The lid arrived cracked.  ',
  items: [{ orderItemId: 5, quantity: 1 }],
};

function codes(fn) {
  try {
    fn();
  } catch (err) {
    assert.equal(err.status, 422);
    return err.details.map((problem) => `${problem.field}:${problem.code}`);
  }
  return assert.fail('expected a validation error');
}

const query = (text) => new URLSearchParams(text);

test('parseCreate returns the cleaned request', () => {
  assert.deepEqual(parseCreate(valid), {
    orderId: 12,
    reasonCode: 'damaged',
    note: 'The lid arrived cracked.',
    items: [{ orderItemId: 5, quantity: 1 }],
  });
});

test('parseCreate ignores unknown fields', () => {
  const parsed = parseCreate({ ...valid, refundCents: 1, status: 'approved' });
  assert.deepEqual(Object.keys(parsed), ['orderId', 'reasonCode', 'note', 'items']);
});

test('parseCreate reports every problem at once', () => {
  assert.deepEqual(codes(() => parseCreate({ orderId: '12', reason: 'bored', items: [] })), [
    'orderId:positive_integer_required',
    'reason:unknown_reason',
    'items:non_empty_array_required',
  ]);
});

test('parseCreate refuses reasons inherited from Object', () => {
  assert.deepEqual(codes(() => parseCreate({ ...valid, reason: 'constructor' })), [
    'reason:unknown_reason',
  ]);
});

test('some reasons need a note', () => {
  assert.deepEqual(codes(() => parseCreate({ ...valid, note: '   ' })), ['note:required_for_reason']);
  assert.equal(parseCreate({ ...valid, reason: 'wrong_item', note: undefined }).note, null);
});

test('notes are limited', () => {
  assert.deepEqual(codes(() => parseCreate({ ...valid, note: 'x'.repeat(1001) })), ['note:too_long']);
  assert.deepEqual(codes(() => parseCreate({ ...valid, note: 5 })), ['note:string_required']);
});

test('lines are checked one by one', () => {
  const items = [
    { orderItemId: 5, quantity: 1 },
    { orderItemId: 5, quantity: 1 },
    { orderItemId: 6, quantity: 0 },
    { orderItemId: 1.5, quantity: 1 },
    'x',
  ];
  assert.deepEqual(codes(() => parseCreate({ ...valid, items })), [
    'items[1]:duplicate_item',
    'items[2].quantity:out_of_range',
    'items[3].orderItemId:positive_integer_required',
    'items[4]:object_required',
  ]);
});

test('a body that is not an object is refused', () => {
  for (const body of [null, [], 'x', 3]) {
    assert.deepEqual(codes(() => parseCreate(body)), ['body:object_required']);
  }
});

test('parseApproval', () => {
  assert.deepEqual(parseApproval({}), { waiveFee: false });
  assert.deepEqual(parseApproval({ waiveFee: true }), { waiveFee: true });
  assert.deepEqual(codes(() => parseApproval({ waiveFee: 'yes' })), ['waiveFee:boolean_required']);
});

test('parseRejection needs a note', () => {
  assert.deepEqual(parseRejection({ note: ' Outside the window. ' }), { note: 'Outside the window.' });
  assert.deepEqual(codes(() => parseRejection({})), ['note:required']);
  assert.deepEqual(codes(() => parseRejection({ note: '' })), ['note:required']);
});

test('parseListQuery defaults', () => {
  assert.deepEqual(parseListQuery(query('')), {
    status: null, limit: 20, cursor: null, cursorToken: null,
  });
});

test('parseListQuery reads status, limit and cursor', () => {
  const token = encodeCursor({ created_at: new Date('2025-03-01T10:00:00.123Z'), id: 44 });
  const parsed = parseListQuery(query(`status=approved&limit=5&cursor=${token}`));
  assert.equal(parsed.status, 'approved');
  assert.equal(parsed.limit, 5);
  assert.deepEqual(parsed.cursor, { createdAt: new Date('2025-03-01T10:00:00.123Z'), id: 44 });
  assert.equal(parsed.cursorToken, token);
});

test('parseListQuery refuses what it does not know', () => {
  assert.deepEqual(codes(() => parseListQuery(query('status=lost'))), ['status:unknown_status']);
  assert.deepEqual(codes(() => parseListQuery(query('limit=0'))), ['limit:out_of_range']);
  assert.deepEqual(codes(() => parseListQuery(query('limit=101'))), ['limit:out_of_range']);
  assert.deepEqual(codes(() => parseListQuery(query('limit=ten'))), ['limit:out_of_range']);
  assert.deepEqual(codes(() => parseListQuery(query('cursor=nonsense'))), ['cursor:invalid_cursor']);
});

test('parseSupportQuery defaults and paging', () => {
  assert.deepEqual(parseSupportQuery(query('')), {
    status: null, sort: 'created', dir: 'desc', limit: 50, offset: 0,
  });
  assert.deepEqual(parseSupportQuery(query('sort=refund&dir=asc&page=3&limit=25&status=received')), {
    status: 'received', sort: 'refund', dir: 'asc', limit: 25, offset: 50,
  });
});

test('parseSupportQuery refuses unknown sorting', () => {
  assert.deepEqual(codes(() => parseSupportQuery(query('sort=user_id'))), ['sort:unknown_sort']);
  assert.deepEqual(codes(() => parseSupportQuery(query('sort=constructor'))), ['sort:unknown_sort']);
  assert.deepEqual(codes(() => parseSupportQuery(query('dir=sideways'))), ['dir:asc_or_desc_required']);
  assert.deepEqual(codes(() => parseSupportQuery(query('page=0'))), ['page:out_of_range']);
});

test('parseExportQuery turns two days into a half-open range', () => {
  assert.deepEqual(parseExportQuery(query('from=2025-01-01&to=2025-01-31')), {
    from: new Date('2025-01-01T00:00:00.000Z'),
    to: new Date('2025-02-01T00:00:00.000Z'),
  });
});

test('parseExportQuery refuses bad ranges', () => {
  assert.deepEqual(codes(() => parseExportQuery(query('from=2025-01-01'))), ['to:date_required']);
  assert.deepEqual(codes(() => parseExportQuery(query('from=2025-02-30&to=2025-03-01'))), ['from:date_required']);
  assert.deepEqual(codes(() => parseExportQuery(query('from=2025-02-01&to=2025-01-01'))), ['to:before_from']);
  assert.deepEqual(codes(() => parseExportQuery(query('from=2025-01-01&to=2025-04-03'))), ['to:range_too_long']);
  assert.equal(parseExportQuery(query('from=2025-01-01&to=2025-04-02')).to.toISOString(), '2025-04-03T00:00:00.000Z');
});
