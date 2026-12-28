import { createPortal } from 'react-dom';
import { fmtDate, fmtMoney } from '../lib/format';
import { rupeesInWords } from '../lib/payroll';
import { isNativeApp } from '../lib/platform';
import { Button } from './ui';

// A small slip to print. Shown over everything, outside the app's own page, so printing prints only the slip.
export function PrintSlip({ org, title, no, date, rows, amount, signature, onClose }: {
  org: string; title: string; no?: string; date: string; rows: [string, string][]; amount: number; signature?: string; onClose: () => void;
}) {
  return createPortal(
    <div className="receipt-layer fixed inset-0 z-[70] flex items-start justify-center overflow-y-auto bg-slate-900/40 p-4 sm:p-10 print:static print:bg-white print:p-0" role="dialog" aria-modal="true" aria-label={title}>
      <div className="w-full max-w-sm rounded-lg bg-white p-5 shadow-xl print:max-w-none print:shadow-none">
        <div className="mb-3 flex items-start justify-between border-b border-line pb-3">
          <div><div className="font-semibold">{org}</div><div className="text-sm text-muted">{title}</div></div>
          <div className="text-right text-sm">{no && <div className="font-medium">{no}</div>}<div className="text-muted">{fmtDate(date)}</div></div>
        </div>
        <dl className="space-y-1.5 text-sm">
          {rows.map(([k, v]) => <div key={k} className="flex justify-between gap-4"><dt className="text-muted">{k}</dt><dd className="text-right font-medium">{v}</dd></div>)}
        </dl>
        <div className="mt-4 rounded-md bg-teal-wash px-3 py-2 text-teal-ink">
          <div className="text-xl font-semibold tabular-nums">{fmtMoney(amount)}</div>
          <div className="text-xs">{rupeesInWords(amount)}</div>
        </div>
        {signature && <div className="mt-12 text-right text-sm text-muted">{signature}</div>}
        <div className="mt-4 flex justify-end gap-2 print:hidden">
          <Button variant="secondary" onClick={onClose}>Back</Button>
          {!isNativeApp() && <Button onClick={() => window.print()}>Print</Button>}
        </div>
      </div>
    </div>, document.body);
}
