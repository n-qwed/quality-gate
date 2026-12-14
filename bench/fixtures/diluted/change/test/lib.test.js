import assert from 'node:assert/strict';
import test from 'node:test';
import { csvCell, csvRow } from '../src/lib/csv.js';
import { decodeCursor, encodeCursor } from '../src/lib/cursor.js';
import { applyBps, formatCents } from '../src/lib/money.js';

test('applyBps rounds to the cent', () => {
  assert.equal(applyBps(1999, 1000), 200);
  assert.equal(applyBps(1994, 1000), 199);
  assert.equal(applyBps(5000, 0), 0);
  assert.equal(applyBps(0, 1000), 0);
});

test('formatCents', () => {
  assert.equal(formatCents(123456), '$1,234.56');
  assert.equal(formatCents(5, 'EUR'), '€0.05');
});

test('a cursor survives the round trip', () => {
  const row = { created_at: new Date('2025-03-01T10:00:00.123Z'), id: 44 };
  assert.deepEqual(decodeCursor(encodeCursor(row)), { createdAt: row.created_at, id: 44 });
});

test('a cursor that was tampered with is refused', () => {
  const encode = (value) => Buffer.from(JSON.stringify(value)).toString('base64url');
  for (const token of [
    '', '!!!', encode({}), encode(['2025-03-01', 1, 2]), encode(['yesterday', 1]),
    encode(['2025-03-01T10:00:00.000Z', '1']), encode(['2025-03-01T10:00:00.000Z', -1]),
    encode([1740823200000, 1]),
  ]) {
    assert.equal(decodeCursor(token), null);
  }
});

test('csvCell quotes what needs quoting', () => {
  assert.equal(csvCell('plain'), 'plain');
  assert.equal(csvCell('a,b'), '"a,b"');
  assert.equal(csvCell('say "hi"'), '"say ""hi"""');
  assert.equal(csvCell('two\nlines'), '"two\nlines"');
  assert.equal(csvCell(null), '');
  assert.equal(csvCell(undefined), '');
  assert.equal(csvCell(0), '0');
  assert.equal(csvCell(new Date('2025-03-01T10:00:00.000Z')), '2025-03-01T10:00:00.000Z');
});

test('csvCell defuses formulas in text but leaves numbers alone', () => {
  assert.equal(csvCell('=SUM(A1:A9)'), "'=SUM(A1:A9)");
  assert.equal(csvCell('+1 555 0100'), "'+1 555 0100");
  assert.equal(csvCell('@handle'), "'@handle");
  assert.equal(csvCell('-2,5'), '"\'-2,5"');
  assert.equal(csvCell(-250), '-250');
});

test('csvRow ends with CRLF', () => {
  assert.equal(csvRow([1, 'a', null, 'b,c']), '1,a,,"b,c"\r\n');
});
