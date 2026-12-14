import assert from 'node:assert/strict';
import test from 'node:test';
import { httpError, json, parseId } from '../src/http.js';

test('parseId accepts positive integers', () => {
  assert.equal(parseId('1'), 1);
  assert.equal(parseId('48213'), 48213);
});

test('parseId treats anything else as not found', () => {
  for (const value of ['0', '-1', '1.5', 'abc', '', '1e3', '0x10', '1234567890']) {
    assert.throws(() => parseId(value), { status: 404 });
  }
});

test('json builds a response', () => {
  assert.deepEqual(json(201, { ok: true }), {
    status: 201,
    headers: { 'content-type': 'application/json' },
    body: '{"ok":true}',
  });
});

test('httpError carries status and details', () => {
  const err = httpError(422, 'validation failed', [{ field: 'x' }]);
  assert.equal(err.status, 422);
  assert.deepEqual(err.details, [{ field: 'x' }]);
});
