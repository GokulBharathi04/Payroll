import type { ReactNode } from 'react';
import { fmtDate, fmtMoney, fmtNum } from '../lib/format';
import { fmtMonth, PF_ESI_NOTE, rupeesInWords } from '../lib/payroll';
import { lastFour } from '../lib/employee';
import { itemsFor, type LineItem } from '../lib/deductions';
import type { Employee, Payslip, PayslipLine, WorkedDay } from '../lib/types';

type PrintedSlip = Pick<Payslip, 'period_month' | 'month_days' | 'paid_days' | 'gross' | 'total_deductions' | 'net_pay'>;

const EARNING = new Set(['BASIC', 'DA', 'ALW']);

// The payslip as printed. The office page and the employee's own page both show this.
export function PayslipDocument({ orgName, outletName, employee: e, slip, lines, worked, items = [] }: {
  orgName: string; outletName: string; employee: Employee; slip: PrintedSlip; lines: PayslipLine[]; worked: WorkedDay[]; items?: LineItem[];
}) {
  const shown = lines.filter(l => l.on_payslip);
  const earnings = shown.filter(l => EARNING.has(l.category_code));
  const deductions = shown.filter(l => l.category_code === 'DED');
  const lop = worked.find(w => w.code === 'LOP')?.days ?? 0;
  const ot = worked.find(w => w.code === 'OT_HOURS')?.hours ?? 0;

  return (
    <article className="mx-auto max-w-3xl rounded-lg border border-line bg-white p-6 print:max-w-none print:border-0 print:p-0">
      <header className="mb-5 flex flex-wrap items-start justify-between gap-3 border-b border-line pb-4">
        <div>
          <h2 className="text-lg font-semibold text-navy">{orgName}</h2>
          <p className="text-sm text-muted">{outletName}</p>
        </div>
        <div className="text-right">
          <div className="text-sm font-semibold">Payslip</div>
          <div className="text-sm text-muted">{fmtMonth(slip.period_month)}</div>
        </div>
      </header>

      <dl className="mb-5 grid grid-cols-2 gap-x-6 gap-y-2 text-sm sm:grid-cols-3">
        <Item label="Name" value={e.full_name} />
        <Item label="Employee no" value={e.employee_no} />
        <Item label="Designation" value={e.designation ?? '—'} />
        <Item label="Department" value={e.department ?? '—'} />
        <Item label="Date of joining" value={fmtDate(e.date_of_joining)} />
        <Item label="PAN" value={e.pan ?? '—'} />
        <Item label="Bank account" value={lastFour(e.bank_account)} />
        <Item label="UAN (PF)" value={e.uan ?? '—'} />
        <Item label="ESI number" value={e.esi_no ?? '—'} />
      </dl>

      <div className="mb-5 grid grid-cols-2 gap-3 rounded-md bg-slate-50 p-3 text-sm sm:grid-cols-4">
        <Item label="Days in month" value={slip.month_days} />
        <Item label="Unpaid days (LOP)" value={fmtNum(lop)} />
        <Item label="Paid days" value={fmtNum(slip.paid_days)} />
        <Item label="Overtime hours" value={fmtNum(ot)} />
      </div>

      <div className="grid gap-5 sm:grid-cols-2">
        <AmountTable title="Earnings" rows={earnings} totalLabel="Gross pay" total={slip.gross} />
        <AmountTable title="Deductions" rows={deductions} totalLabel="Total deductions" total={slip.total_deductions} items={items}
          note="PF and ESI: worked out in a separate system" />
      </div>

      <div className="mt-5 flex flex-wrap items-end justify-between gap-2 rounded-md bg-teal-wash px-4 py-3">
        <div>
          <div className="text-xs font-medium text-teal-ink">Net pay</div>
          <div className="text-xs text-teal-ink/80">{rupeesInWords(Number(slip.net_pay ?? 0))}</div>
        </div>
        <div className="text-2xl font-semibold tabular-nums text-teal-ink">{fmtMoney(slip.net_pay)}</div>
      </div>

      <p className="mt-4 text-xs text-muted">{PF_ESI_NOTE} This payslip is computer generated.</p>
    </article>
  );
}

function Item({ label, value }: { label: string; value: ReactNode }) {
  return (
    <div>
      <dt className="text-xs text-muted">{label}</dt>
      <dd className="font-medium">{value}</dd>
    </div>
  );
}

function AmountTable({ title, rows, totalLabel, total, note, items = [] }: {
  title: string; rows: PayslipLine[]; totalLabel: string; total: number | null; note?: string; items?: LineItem[];
}) {
  return (
    <div>
      <h3 className="mb-1 text-xs font-semibold text-muted">{title}</h3>
      <table className="w-full text-sm">
        <tbody>
          {rows.length === 0 && <tr><td className="py-1 text-muted">None</td></tr>}
          {rows.map(l => (
            <tr key={l.rule_code} className="border-b border-line/70">
              <td className="py-1.5">
                {l.name}
                {itemsFor(l.rule_code, items).map(i => <ItemLine key={i.item_no} item={i} />)}
              </td>
              <td className="py-1.5 text-right align-top tabular-nums">{fmtMoney(l.amount)}</td>
            </tr>
          ))}
          {note && <tr className="border-b border-line/70"><td className="py-1.5 text-xs text-muted" colSpan={2}>{note}</td></tr>}
          <tr className="font-semibold">
            <td className="pt-2">{totalLabel}</td>
            <td className="pt-2 text-right tabular-nums">{fmtMoney(total)}</td>
          </tr>
        </tbody>
      </table>
    </div>
  );
}

// One bill, EMI or carried amount, and what happens to anything that didn't fit this month.
function ItemLine({ item: i }: { item: LineItem }) {
  const left = Number(i.amount_carried);
  return (
    <div className="text-xs text-muted">
      {i.label}: <span className="tabular-nums">{fmtMoney(i.amount_taken)}</span>
      {left > 0 && <>, <span className="tabular-nums">{fmtMoney(left)}</span> {i.source === 'chit' ? 'still due' : 'carried to next month'}</>}
    </div>
  );
}
