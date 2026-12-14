import * as db from '../db.js';
import { csvRow } from '../lib/csv.js';
import * as repo from './repository.js';

const PAGE = 500;
const HEADER = [
  'return_id', 'order_id', 'status', 'reason', 'note', 'customer',
  'currency', 'refund_cents', 'restocking_fee_cents', 'created_at', 'updated_at',
];

// CSV of the returns created in [from, to). The range is limited by the
// caller, so the file is built in memory.
export async function exportCsv({ from, to }) {
  let csv = csvRow(HEADER);
  let afterId = 0;
  for (;;) {
    const rows = await repo.listForExport(db, { from, to, afterId, limit: PAGE });
    for (const row of rows) {
      csv += csvRow([
        row.id, row.order_id, row.status, row.reason_code, row.reason_note, row.shipping_name,
        row.currency, row.refund_cents, row.restocking_fee_cents, row.created_at, row.updated_at,
      ]);
    }
    if (rows.length < PAGE) return csv;
    afterId = rows[rows.length - 1].id;
  }
}
