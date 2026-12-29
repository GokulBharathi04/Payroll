import { useEffect, useMemo, useState } from 'react';
import { sb, run } from '../lib/supabase';
import { useLoad, useAction, usePayrollWindow } from '../lib/hooks';
import { useOrg, outletName } from '../lib/org';
import { fmtMoney, fmtNum, toNum } from '../lib/format';
import { downloadCsv, fmtMonth } from '../lib/payroll';
import { canChangeMonth, windowNotice, type PayrollWindow } from '../lib/deductions';
import { parseCsv } from '../lib/csv';
import { useRoute, Link } from '../lib/router';
import ChitUpload from './ChitUpload';
import type { Employee, Payslip, PayslipInput, PayrollRun, WorkedDay } from '../lib/types';
import { Badge, Button, DataTable, ErrorNote, Field, Loading, Notice, PageHeader, Section, Select, Tabs, useToast } from '../components/ui';

type Kind = 'attendance' | 'advances';
type Slip = Pick<Payslip, 'id' | 'employee_id' | 'version_id' | 'month_days'> & { employees: Pick<Employee, 'employee_no' | 'full_name'> };

// One row read from the file, checked against the payroll run.
type Row = {
  line: number; employee_no: string; name: string | null;
  a: string; b: string;        // attendance: unpaid days, OT hours · advances: amount, note
  now: string;                 // what is saved today, for comparison
  problem: string | null; warning: string | null;
};

const COLUMNS: Record<Kind, { a: string[]; b: string[] }> = {
  attendance: { a: ['lop_days', 'lop', 'unpaid_days', 'absent_days', 'leave_without_pay'], b: ['ot_hours', 'ot', 'overtime', 'overtime_hours'] },
  advances: { a: ['amount', 'advance', 'advance_amount', 'recovery', 'advance_recovery'], b: ['note', 'notes', 'remarks', 'remark'] },
};
const EMP_COLUMNS = ['employee_no', 'emp_no', 'employee_number', 'employee_id', 'emp_id', 'employee_code', 'code'];
const editable = (r: PayrollRun) => r.status === 'draft' || r.status === 'calculated';

export default function Uploads() {
  const { org, outlets } = useOrg();
  const route = useRoute();
  const type = route.query.get('type');
  const [kind, setKind] = useState<Kind | 'chits'>(type === 'advances' || type === 'chits' ? type : 'attendance');
  const [runId, setRunId] = useState(route.query.get('run') ?? '');

  const runs = useLoad(() => run<PayrollRun[]>(sb.from('payroll_runs').select('*').eq('organisation_id', org.id)
    .order('period_month', { ascending: false })), [org.id]);

  // Choose the newest run that can still be changed.
  useEffect(() => {
    if (!runId && runs.data) setRunId(runs.data.find(editable)?.id ?? '');
  }, [runs.data, runId]);

  const { win, winError } = usePayrollWindow();
  const chosen = runs.data?.find(r => r.id === runId) ?? null;
  const runLabel = (r: PayrollRun) => `${fmtMonth(r.period_month)} · ${outletName(outlets, r.outlet_id)} · ${r.run_no}`;

  return (
    <>
      <PageHeader title="Uploads" subtitle="Bring in attendance, advance recovery or a chit from a spreadsheet" />
      <Tabs tabs={[{ key: 'attendance', label: 'Attendance' }, { key: 'advances', label: 'Advances' }, { key: 'chits', label: 'Chits' }]} value={kind}
        onChange={k => setKind(k as Kind | 'chits')} />

      {kind === 'chits' ? <ChitUpload /> : runs.loading && !runs.data ? <Loading /> : runs.error ?? winError ? <ErrorNote error={runs.error ?? winError} /> : (
        <>
          <Section>
            <Field label="Payroll run" hint="Uploads go into one month’s payroll. Approved runs must be reopened first; locked runs can’t change.">
              <Select value={runId} onChange={setRunId} placeholder="Choose a payroll run"
                options={(runs.data ?? []).map(r => ({ value: r.id, label: `${runLabel(r)}${editable(r) ? '' : ` (${r.status})`}` }))} />
            </Field>
            {(runs.data ?? []).length === 0 && (
              <p className="mt-2 text-sm text-muted">There are no payroll runs yet. <Link to="/payroll" className="text-teal-ink underline">Start one for the month</Link>, then upload here.</p>
            )}
            {chosen && win && editable(chosen) && !canChangeMonth(win, chosen.period_month) && (
              <div className="mt-3"><Notice tone="warn">{windowNotice(win, chosen.period_month)}</Notice></div>
            )}
            {chosen && !editable(chosen) && (
              <div className="mt-3"><Notice tone="warn">
                This run is {chosen.status}. {chosen.status === 'approved'
                  ? <>Reopen it on the <Link to={`/payroll/${chosen.id}`} className="underline">payroll run page</Link> to upload changes.</>
                  : 'Correct mistakes in next month’s payroll as arrears.'}
              </Notice></div>
            )}
          </Section>
          {chosen && win && <Importer win={win} key={`${kind}-${chosen.id}`} kind={kind} payrollRun={chosen} />}
        </>
      )}
    </>
  );
}

function Importer({ kind, payrollRun, win }: { kind: Kind; payrollRun: PayrollRun; win: PayrollWindow }) {
  const toast = useToast();
  const { busy, error, setError, act } = useAction();
  const [fileName, setFileName] = useState<string | null>(null);
  const [parsed, setParsed] = useState<{ line: number; emp: string; a: string; b: string }[] | null>(null);
  const canChange = editable(payrollRun) && canChangeMonth(win, payrollRun.period_month);

  const { data, error: loadError, loading, reload } = useLoad(async () => {
    const slips = await run<Slip[]>(sb.from('payslips').select('id, employee_id, version_id, month_days, employees(employee_no, full_name)')
      .eq('run_id', payrollRun.id));
    slips.sort((x, y) => x.employees.employee_no.localeCompare(y.employees.employee_no));
    const ids = slips.map(s => s.id);
    const versions = Array.from(new Set(slips.map(s => s.version_id)));
    const [worked, inputs, advanceRules] = await Promise.all([
      ids.length ? run<WorkedDay[]>(sb.from('payslip_worked_days').select('*').in('payslip_id', ids)) : Promise.resolve([]),
      ids.length ? run<PayslipInput[]>(sb.from('payslip_inputs').select('*').in('payslip_id', ids).eq('code', 'ADVANCE')) : Promise.resolve([]),
      versions.length ? run<{ version_id: string }[]>(sb.from('salary_rules').select('version_id').in('version_id', versions)
        .eq('amount_type', 'input').eq('input_code', 'ADVANCE')) : Promise.resolve([]),
    ]);
    return { slips, worked, inputs, advanceVersions: new Set(advanceRules.map(r => r.version_id)) };
  }, [payrollRun.id]);

  const current = (slip: Slip) => {
    if (!data) return { a: '', b: '' };
    if (kind === 'attendance') {
      const w = (code: string) => data.worked.find(x => x.payslip_id === slip.id && x.code === code);
      return { a: fmtNum(w('LOP')?.days ?? 0), b: fmtNum(w('OT_HOURS')?.hours ?? 0) };
    }
    const i = data.inputs.find(x => x.payslip_id === slip.id);
    return { a: i ? String(toNum(i.amount)) : '0', b: i?.note ?? '' };
  };

  const template = () => {
    if (!data) return;
    const head = kind === 'attendance' ? ['employee_no', 'name', 'lop_days', 'ot_hours'] : ['employee_no', 'name', 'amount', 'note'];
    const rows = data.slips.map(s => { const c = current(s); return [s.employees.employee_no, s.employees.full_name, c.a, c.b]; });
    downloadCsv(`${kind}-${payrollRun.period_month.slice(0, 7)}.csv`, [head, ...rows]);
  };

  const readFile = async (file: File | null) => {
    setParsed(null); setFileName(null); setError(null);
    if (!file) return;
    if (!/\.csv$/i.test(file.name) && file.type !== 'text/csv') {
      setError('Choose a CSV file. In Excel, use File → Save as → CSV (comma delimited).');
      return;
    }
    const table = parseCsv(await file.text());
    if (table.length < 2) { setError('The file has no rows under the heading row.'); return; }
    const head = table[0].map(h => h.trim().toLowerCase().replace(/[^a-z0-9]+/g, '_').replace(/^_|_$/g, ''));
    const col = (names: string[]) => head.findIndex(h => names.includes(h));
    const ci = col(EMP_COLUMNS), ca = col(COLUMNS[kind].a), cb = col(COLUMNS[kind].b);
    if (ci < 0) { setError('The file needs an "employee_no" column. Download the template to see the layout.'); return; }
    if (ca < 0) { setError(`The file needs a "${COLUMNS[kind].a[0]}" column. Download the template to see the layout.`); return; }
    setFileName(file.name);
    setParsed(table.slice(1)
      .map((cells, i) => ({ line: i + 2, emp: (cells[ci] ?? '').trim().toUpperCase(), a: (cells[ca] ?? '').trim(), b: cb >= 0 ? (cells[cb] ?? '').trim() : '' }))
      .filter(r => r.emp || r.a || r.b));
  };

  // Check every row before anything is saved.
  const rows: Row[] = useMemo(() => {
    if (!parsed || !data) return [];
    const seen = new Map<string, number>();
    for (const r of parsed) seen.set(r.emp, (seen.get(r.emp) ?? 0) + 1);
    const num = (s: string) => (s === '' ? 0 : Number(s.replace(/,/g, '')));
    return parsed.map(r => {
      const slip = data.slips.find(s => s.employees.employee_no === r.emp);
      let problem: string | null = null;
      let warning: string | null = null;
      if (!r.emp) problem = 'No employee number';
      else if ((seen.get(r.emp) ?? 0) > 1) problem = 'This employee appears more than once';
      else if (!slip) problem = 'Not in this payroll run';
      const a = num(r.a), b = num(r.b);
      if (!problem && kind === 'attendance') {
        if (!Number.isFinite(a) || a < 0 || a > (slip?.month_days ?? 31)) problem = `Unpaid days must be a number from 0 to ${slip?.month_days}`;
        else if (!Number.isFinite(b) || b < 0) problem = 'Overtime hours must be a number, 0 or more';
        else if ((a * 2) % 1 !== 0) problem = 'Unpaid days must be in half days';
      }
      if (!problem && kind === 'advances') {
        if (!Number.isFinite(a) || a < 0) problem = 'Amount must be a number, 0 or more';
        else if (a > 0 && slip && !data.advanceVersions.has(slip.version_id)) warning = 'Their salary structure has no advance recovery rule, so this won’t be deducted';
      }
      return {
        line: r.line, employee_no: r.emp || '—', name: slip?.employees.full_name ?? null,
        a: kind === 'attendance' ? fmtNum(a) : r.a === '' ? '0' : r.a, b: kind === 'attendance' ? fmtNum(b) : r.b,
        now: slip ? (kind === 'attendance' ? `${current(slip).a} days · ${current(slip).b} h` : fmtMoney(current(slip).a)) : '—',
        problem, warning,
      };
    });
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [parsed, data, kind]);

  const problems = rows.filter(r => r.problem).length;

  const save = () => act(async () => {
    if (!parsed) return;
    const payload = parsed.map(r => kind === 'attendance'
      ? { employee_no: r.emp, lop_days: Number(r.a.replace(/,/g, '') || 0), ot_hours: Number(r.b.replace(/,/g, '') || 0) }
      : { employee_no: r.emp, amount: Number(r.a.replace(/,/g, '') || 0), note: r.b || null });
    const n = await run<number>(sb.rpc(kind === 'attendance' ? 'import_attendance' : 'import_advances', { p_run_id: payrollRun.id, p_rows: payload }));
    toast(`${kind === 'attendance' ? 'Attendance' : 'Advances'} saved for ${n} ${n === 1 ? 'employee' : 'employees'}. Recalculate the run to update pay.`);
    setParsed(null); setFileName(null);
    await reload();
  });

  if (loading && !data) return <Loading />;
  if (loadError) return <ErrorNote error={loadError} />;
  if (!data) return null;

  const aLabel = kind === 'attendance' ? 'Unpaid days' : 'Advance recovery';
  const bLabel = kind === 'attendance' ? 'OT hours' : 'Note';

  return (
    <Section title={kind === 'attendance' ? 'Upload attendance' : 'Upload advances'}
      subtitle={kind === 'attendance'
        ? 'Columns: employee_no, lop_days (unpaid days, in half days), ot_hours. Days before joining or after leaving are added automatically.'
        : 'Columns: employee_no, amount (advance to recover this month), note. An amount of 0 removes the deduction.'}
      actions={<Button variant="secondary" onClick={template} disabled={data.slips.length === 0}>Download template</Button>}>
      <ErrorNote error={error} />
      {data.slips.length === 0 ? <p className="text-sm text-muted">This run has no payslips yet.</p> : (
        <>
          <div className="mb-3 flex flex-wrap items-center gap-3 text-sm">
            <label className={canChange ? 'cursor-pointer' : 'pointer-events-none opacity-50'}>
              <span className="inline-flex rounded-md border border-line bg-white px-3 py-2 font-medium hover:bg-slate-50">Choose CSV file</span>
              <input type="file" accept=".csv,text/csv" className="sr-only" disabled={!canChange}
                onChange={e => { void readFile(e.target.files?.[0] ?? null); e.target.value = ''; }} />
            </label>
            {fileName ? <span className="text-muted">{fileName} · {rows.length} rows</span>
              : <span className="text-muted">Employees not in the file are left as they are. Excel files: save as CSV first.</span>}
          </div>

          {parsed && (
            <>
              {problems > 0
                ? <div className="mb-3"><Notice tone="warn">{problems} {problems === 1 ? 'row needs' : 'rows need'} fixing. Correct the file and choose it again; nothing has been saved.</Notice></div>
                : <div className="mb-3"><Notice tone="ok">All {rows.length} rows look right. Check them, then save.</Notice></div>}
              <DataTable rows={rows} rowKey={r => String(r.line)} empty="No rows in the file"
                columns={[
                  { label: 'Row', render: r => r.line },
                  { label: 'Employee', render: r => <><span className="font-medium">{r.employee_no}</span>{r.name && <span className="text-muted"> · {r.name}</span>}</> },
                  { label: aLabel, num: true, render: r => kind === 'advances' && r.a !== '' ? fmtMoney(r.a) : r.a },
                  { label: bLabel, num: kind === 'attendance', render: r => r.b },
                  { label: 'Saved now', render: r => <span className="text-muted">{r.now}</span> },
                  { label: '', render: r => r.problem ? <Badge tone="red">{r.problem}</Badge> : r.warning ? <Badge tone="amber">{r.warning}</Badge> : <Badge tone="green">OK</Badge> },
                ]} />
              <div className="mt-3 flex justify-end gap-2">
                <Button variant="secondary" onClick={() => { setParsed(null); setFileName(null); }}>Clear</Button>
                <Button busy={busy} disabled={problems > 0 || rows.length === 0 || !canChange} onClick={save}>
                  Save {rows.length} {rows.length === 1 ? 'row' : 'rows'}
                </Button>
              </div>
            </>
          )}
        </>
      )}
    </Section>
  );
}
