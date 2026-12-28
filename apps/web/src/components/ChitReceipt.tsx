import { PrintSlip } from './PrintSlip';

export type Receipt = { org: string; no: string; date: string; name: string; group: string; ticket: number; month: string; amount: number; how: string };

export function ChitReceipt({ receipt: r, onClose }: { receipt: Receipt; onClose: () => void }) {
  return <PrintSlip org={r.org} title="Chit receipt" no={r.no} date={r.date} amount={r.amount} onClose={onClose}
    rows={[['Received from', r.name], ['Chit', `${r.group}, ticket ${r.ticket}`], ['EMI', `Month ${r.month}`], ['Paid by', r.how]]} />;
}
