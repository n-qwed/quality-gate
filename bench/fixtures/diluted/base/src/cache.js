const entries = new Map();
const MAX_ENTRIES = 5000;

// Returns the cached value for key, or loads and stores it for ttlMs.
export async function cached(key, ttlMs, load) {
  const hit = entries.get(key);
  if (hit && hit.expires > Date.now()) return hit.value;
  const value = await load();
  if (entries.size >= MAX_ENTRIES) entries.delete(entries.keys().next().value);
  entries.set(key, { value, expires: Date.now() + ttlMs });
  return value;
}

export function invalidate(prefix) {
  for (const key of entries.keys()) {
    if (key.startsWith(prefix)) entries.delete(key);
  }
}
