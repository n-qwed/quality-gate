import { httpError } from '../http.js';
import { decodeCursor } from '../lib/cursor.js';
import { REASONS } from './policy.js';

export const STATUSES = ['requested', 'approved', 'rejected', 'received', 'refunded', 'cancelled'];

const MAX_NOTE_LENGTH = 1000;
const MAX_LINES = 50;
const MAX_EXPORT_DAYS = 92;
const DAY_MS = 24 * 60 * 60 * 1000;
const SUPPORT_SORTS = ['created', 'updated', 'refund'];

function invalid(problems) {
  return httpError(422, 'validation failed', problems);
}

function isPlainObject(value) {
  return typeof value === 'object' && value !== null && !Array.isArray(value);
}

function isPositiveInteger(value) {
  return Number.isSafeInteger(value) && value > 0;
}

// Ids are serial columns.
function isId(value) {
  return isPositiveInteger(value) && value <= 2_147_483_647;
}

// Returns the trimmed note, null when absent or blank, or undefined when invalid.
function readNote(body, problems) {
  if (body.note === undefined || body.note === null) return null;
  if (typeof body.note !== 'string') {
    problems.push({ field: 'note', code: 'string_required' });
    return undefined;
  }
  const note = body.note.trim();
  if (note.length > MAX_NOTE_LENGTH) {
    problems.push({ field: 'note', code: 'too_long' });
    return undefined;
  }
  return note === '' ? null : note;
}

function readLines(body, problems) {
  if (!Array.isArray(body.items) || body.items.length === 0) {
    problems.push({ field: 'items', code: 'non_empty_array_required' });
    return [];
  }
  if (body.items.length > MAX_LINES) {
    problems.push({ field: 'items', code: 'too_many' });
    return [];
  }
  const lines = [];
  const seen = new Set();
  for (const [index, line] of body.items.entries()) {
    const field = `items[${index}]`;
    if (!isPlainObject(line)) {
      problems.push({ field, code: 'object_required' });
    } else if (!isId(line.orderItemId)) {
      problems.push({ field: `${field}.orderItemId`, code: 'positive_integer_required' });
    } else if (!isPositiveInteger(line.quantity) || line.quantity > 1000) {
      problems.push({ field: `${field}.quantity`, code: 'out_of_range' });
    } else if (seen.has(line.orderItemId)) {
      problems.push({ field, code: 'duplicate_item' });
    } else {
      seen.add(line.orderItemId);
      lines.push({ orderItemId: line.orderItemId, quantity: line.quantity });
    }
  }
  return lines;
}

export function parseCreate(body) {
  if (!isPlainObject(body)) throw invalid([{ field: 'body', code: 'object_required' }]);
  const problems = [];

  if (!isId(body.orderId)) {
    problems.push({ field: 'orderId', code: 'positive_integer_required' });
  }
  const known = typeof body.reason === 'string' && Object.hasOwn(REASONS, body.reason);
  if (!known) problems.push({ field: 'reason', code: 'unknown_reason' });

  const note = readNote(body, problems);
  if (known && REASONS[body.reason].noteRequired && note === null) {
    problems.push({ field: 'note', code: 'required_for_reason' });
  }
  const items = readLines(body, problems);

  if (problems.length > 0) throw invalid(problems);
  return { orderId: body.orderId, reasonCode: body.reason, note, items };
}

export function parseApproval(body) {
  if (!isPlainObject(body)) throw invalid([{ field: 'body', code: 'object_required' }]);
  if (body.waiveFee !== undefined && typeof body.waiveFee !== 'boolean') {
    throw invalid([{ field: 'waiveFee', code: 'boolean_required' }]);
  }
  return { waiveFee: body.waiveFee === true };
}

export function parseRejection(body) {
  if (!isPlainObject(body)) throw invalid([{ field: 'body', code: 'object_required' }]);
  const problems = [];
  const note = readNote(body, problems);
  if (note === null) problems.push({ field: 'note', code: 'required' });
  if (problems.length > 0) throw invalid(problems);
  return { note };
}

function readLimit(params, fallback, max) {
  const raw = params.get('limit');
  if (raw === null) return fallback;
  const limit = Number(raw);
  if (!Number.isInteger(limit) || limit < 1 || limit > max) {
    throw invalid([{ field: 'limit', code: 'out_of_range' }]);
  }
  return limit;
}

function readStatus(params) {
  const status = params.get('status');
  if (status === null) return null;
  if (!STATUSES.includes(status)) throw invalid([{ field: 'status', code: 'unknown_status' }]);
  return status;
}

export function parseListQuery(params) {
  const cursorToken = params.get('cursor');
  const cursor = cursorToken === null ? null : decodeCursor(cursorToken);
  if (cursorToken !== null && !cursor) throw invalid([{ field: 'cursor', code: 'invalid_cursor' }]);
  return {
    status: readStatus(params),
    limit: readLimit(params, 20, 100),
    cursor,
    cursorToken,
  };
}

export function parseSupportQuery(params) {
  const sort = params.get('sort') || 'created';
  if (!SUPPORT_SORTS.includes(sort)) throw invalid([{ field: 'sort', code: 'unknown_sort' }]);

  const dir = params.get('dir') || 'desc';
  if (!/asc|desc/i.test(dir)) throw invalid([{ field: 'dir', code: 'asc_or_desc_required' }]);

  const page = Number(params.get('page') || 1);
  if (!Number.isInteger(page) || page < 1 || page > 1000) {
    throw invalid([{ field: 'page', code: 'out_of_range' }]);
  }
  const limit = readLimit(params, 50, 200);
  return { status: readStatus(params), sort, dir, limit, offset: (page - 1) * limit };
}

function readDay(params, name) {
  const raw = params.get(name) || '';
  if (!/^\d{4}-\d{2}-\d{2}$/.test(raw)) throw invalid([{ field: name, code: 'date_required' }]);
  const day = new Date(`${raw}T00:00:00.000Z`);
  if (Number.isNaN(day.getTime()) || day.toISOString().slice(0, 10) !== raw) {
    throw invalid([{ field: name, code: 'date_required' }]);
  }
  return day;
}

// from and to are UTC days, both included. Returns a half-open range.
export function parseExportQuery(params) {
  const from = readDay(params, 'from');
  const lastDay = readDay(params, 'to');
  if (lastDay < from) throw invalid([{ field: 'to', code: 'before_from' }]);
  const to = new Date(lastDay.getTime() + DAY_MS);
  if ((to - from) / DAY_MS > MAX_EXPORT_DAYS) {
    throw invalid([{ field: 'to', code: 'range_too_long' }]);
  }
  return { from, to };
}
