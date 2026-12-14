// Opaque position in a list ordered by (created_at DESC, id DESC). It is not a
// secret: it only says where the next page starts within the caller's own rows.

export function encodeCursor(row) {
  const position = [row.created_at.toISOString(), row.id];
  return Buffer.from(JSON.stringify(position)).toString('base64url');
}

export function decodeCursor(value) {
  let position;
  try {
    position = JSON.parse(Buffer.from(value, 'base64url').toString('utf8'));
  } catch {
    return null;
  }
  if (!Array.isArray(position) || position.length !== 2) return null;
  const [createdAt, id] = position;
  if (typeof createdAt !== 'string' || Number.isNaN(Date.parse(createdAt))) return null;
  if (!Number.isSafeInteger(id) || id <= 0) return null;
  return { createdAt: new Date(createdAt), id };
}
