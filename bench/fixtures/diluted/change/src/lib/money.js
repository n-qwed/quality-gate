// Amounts are integer cents everywhere; fees are basis points (1000 = 10 %).

export function applyBps(cents, bps) {
  return Math.round((cents * bps) / 10_000);
}

export function formatCents(cents, currency = 'USD') {
  return new Intl.NumberFormat('en-US', { style: 'currency', currency }).format(cents / 100);
}
