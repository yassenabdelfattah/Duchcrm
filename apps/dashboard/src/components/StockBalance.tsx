import { useCallback, useEffect, useMemo, useState } from 'react';
import { cairoDate, cairoStartOfDayISO, compareVariants, formatDateTime } from '@duch/shared';
import { supabase } from '../lib/supabase';
import { arabicError } from '../lib/errors';
import { useLocale } from '../i18n';
import { Button, Card, EmptyState, ErrorNote, Field, Input, ListSkeleton, Modal, cx, toast } from './ui';

/**
 * A starting balance per size, and the gap: pieces nobody can account for
 * (the owner, 2026-11-29). The balance is kept beside the stock and moves
 * nothing; v_stock_balance measures everything recorded since against it.
 */

interface BalanceRow {
  variant_id: string;
  sku: string;
  product_title: string;
  size: string | null;
  color: string | null;
  starting: number;
  as_of: string;
  note: string | null;
  made: number;
  sold: number;
  came_back: number;
  taken_out: number;
  expected: number;
  on_hand: number;
  gap: number;
}

interface SizeRow {
  variant_id: string;
  sku: string;
  product_title: string;
  size: string | null;
  color: string | null;
  quantity: number;
}

/** The table or view is not there: the database has not been given 20261129100000 yet. */
const notThereYet = (error: { code?: string; message?: string }) =>
  error.code === 'PGRST205' || error.code === '42P01' || /v_stock_balance|stock_baselines/.test(error.message ?? '');

const label = (row: { size: string | null; color: string | null; sku: string }) =>
  [row.size, row.color].filter(Boolean).join(' / ') || row.sku;

function byProduct<T extends { product_title: string; size: string | null; color: string | null; sku: string }>(rows: T[]) {
  const groups = new Map<string, T[]>();
  for (const row of rows) groups.set(row.product_title, [...(groups.get(row.product_title) ?? []), row]);
  return [...groups.entries()]
    .sort(([a], [b]) => a.localeCompare(b))
    .map(([title, items]) => ({ title, items: [...items].sort((a, b) => compareVariants(a, b)) }));
}

export function StockBalance({ mayAdjust }: { mayAdjust: boolean }) {
  const { t, locale } = useLocale();
  const [rows, setRows] = useState<BalanceRow[] | null>(null);
  const [notReady, setNotReady] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [editing, setEditing] = useState(false);
  // The product whose balances are being corrected.
  const [correcting, setCorrecting] = useState<{ title: string; items: BalanceRow[] } | null>(null);

  const load = useCallback(async () => {
    const { data, error: queryError } = await supabase.from('v_stock_balance').select('*').limit(5000);
    if (queryError) {
      if (notThereYet(queryError)) setNotReady(true);
      else setError(arabicError(queryError));
      setRows([]);
      return;
    }
    setRows((data ?? []) as BalanceRow[]);
  }, []);

  useEffect(() => {
    void load();
  }, [load]);

  const missing = (rows ?? []).reduce((sum, row) => sum + Math.min(0, Number(row.gap)), 0);
  const extra = (rows ?? []).reduce((sum, row) => sum + Math.max(0, Number(row.gap)), 0);
  const groups = useMemo(() => byProduct(rows ?? []), [rows]);

  if (!rows) return <ListSkeleton label={t('app.loading')} />;
  if (notReady) return <p className="rounded-lg bg-amber-50 px-3 py-2 text-sm text-amber-900">{t('balance.notReady')}</p>;

  if (editing) {
    return (
      <BalanceEditor
        onClose={() => setEditing(false)}
        onSaved={(count) => {
          setEditing(false);
          toast(t('balance.saved', { count }));
          void load();
        }}
      />
    );
  }

  return (
    <div className="space-y-3">
      <p className="text-xs text-stone-500">{t('balance.help')}</p>
      {error ? <ErrorNote>{error}</ErrorNote> : null}

      <div className="flex flex-wrap items-center gap-2">
        {rows.length > 0 ? (
          missing < 0 ? (
            <span className="rounded-full bg-red-50 px-3 py-1 text-sm font-bold text-red-700">
              {t('balance.missingTotal', { count: -missing })}
            </span>
          ) : (
            <span className="rounded-full bg-emerald-50 px-3 py-1 text-sm font-bold text-emerald-700">{t('balance.allThere')}</span>
          )
        ) : null}
        {extra > 0 ? (
          <span className="rounded-full bg-amber-50 px-3 py-1 text-sm font-bold text-amber-800">
            {t('balance.extraTotal', { count: extra })}
          </span>
        ) : null}
        {mayAdjust ? (
          <Button className="ms-auto" onClick={() => setEditing(true)}>
            {t('balance.enter')}
          </Button>
        ) : null}
      </div>

      {rows.length === 0 ? (
        <EmptyState title={t('balance.empty')} />
      ) : (
        groups.map((group) => (
          <Card key={group.title} className="overflow-x-auto p-0">
            <div className="flex items-center gap-2 border-b border-duch-line px-4 py-2">
              <p className="min-w-0 flex-1 font-bold">
                <bdi>{group.title}</bdi>
              </p>
              {mayAdjust ? (
                <Button variant="secondary" className="min-h-9 px-3 text-xs" onClick={() => setCorrecting(group)}>
                  {t('balance.edit')}
                </Button>
              ) : null}
            </div>
            <table className="w-full min-w-[40rem] text-sm">
              <thead className="text-xs text-stone-500">
                <tr>
                  <th className="px-3 py-2 text-start font-semibold">{t('balance.col.size')}</th>
                  <th className="px-3 py-2 text-end font-semibold">{t('balance.col.starting')}</th>
                  <th className="px-3 py-2 text-end font-semibold">{t('balance.col.made')}</th>
                  <th className="px-3 py-2 text-end font-semibold">{t('balance.col.sold')}</th>
                  <th className="px-3 py-2 text-end font-semibold">{t('balance.col.cameBack')}</th>
                  <th className="px-3 py-2 text-end font-semibold">{t('balance.col.takenOut')}</th>
                  <th className="px-3 py-2 text-end font-semibold">{t('balance.col.expected')}</th>
                  <th className="px-3 py-2 text-end font-semibold">{t('balance.col.onHand')}</th>
                  <th className="px-3 py-2 text-end font-semibold">{t('balance.col.gap')}</th>
                </tr>
              </thead>
              <tbody className="tabular divide-y divide-duch-line">
                {group.items.map((row) => {
                  const gap = Number(row.gap);
                  return (
                    <tr key={row.variant_id} className={cx(gap < 0 && 'bg-red-50/60')}>
                      <td className="px-3 py-2">
                        <bdi className="block font-semibold">{label(row)}</bdi>
                        <span className="block text-xs text-stone-500">{formatDateTime(row.as_of, locale)}</span>
                      </td>
                      <td className="px-3 py-2 text-end">{row.starting}</td>
                      <td className="px-3 py-2 text-end">
                        <bdi dir="ltr">{signed(row.made)}</bdi>
                      </td>
                      <td className="px-3 py-2 text-end">
                        <bdi dir="ltr">{signed(row.sold)}</bdi>
                      </td>
                      <td className="px-3 py-2 text-end">
                        <bdi dir="ltr">{signed(row.came_back)}</bdi>
                      </td>
                      <td className="px-3 py-2 text-end">
                        <bdi dir="ltr">{signed(row.taken_out)}</bdi>
                      </td>
                      <td className="px-3 py-2 text-end font-bold">{row.expected}</td>
                      <td className="px-3 py-2 text-end font-bold">{row.on_hand}</td>
                      <td
                        className={cx(
                          'px-3 py-2 text-end font-extrabold',
                          gap < 0 ? 'text-red-700' : gap > 0 ? 'text-amber-700' : 'text-emerald-700',
                        )}
                      >
                        {gap < 0 ? t('balance.missing', { count: -gap }) : gap > 0 ? t('balance.extra', { count: gap }) : '✓'}
                      </td>
                    </tr>
                  );
                })}
              </tbody>
            </table>
          </Card>
        ))
      )}

      {correcting ? (
        <CorrectBalances
          title={correcting.title}
          items={correcting.items}
          onClose={() => setCorrecting(null)}
          onSaved={(message) => {
            setCorrecting(null);
            toast(message);
            void load();
          }}
        />
      ) : null}
    </div>
  );
}

/**
 * One product's balances, corrected together: each size's number (empty
 * takes its balance away), one date for all of them, the note. Or the whole
 * product's balances removed.
 */
function CorrectBalances({
  title,
  items,
  onClose,
  onSaved,
}: {
  title: string;
  items: BalanceRow[];
  onClose: () => void;
  onSaved: (message: string) => void;
}) {
  const { t } = useLocale();
  const firstDay = cairoDate(items[0]!.as_of);
  const [counts, setCounts] = useState<Record<string, string>>(() =>
    Object.fromEntries(items.map((row) => [row.variant_id, String(row.starting)])),
  );
  const [day, setDay] = useState(firstDay);
  const [note, setNote] = useState(items[0]!.note ?? '');
  const [confirmDelete, setConfirmDelete] = useState(false);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);

  async function send(values: Array<{ variant_id: string; quantity: number | null }>, asOf: string | null, done: string) {
    setBusy(true);
    setError(null);
    const { error: rpcError } = await supabase.rpc('edit_stock_baselines', {
      p_counts: values,
      p_as_of: asOf,
      p_note: note.trim(),
    });
    setBusy(false);
    if (rpcError) {
      setError(arabicError(rpcError));
      return;
    }
    onSaved(done);
  }

  function save() {
    const values = items.map((row) => {
      const typed = (counts[row.variant_id] ?? '').trim();
      return { variant_id: row.variant_id, quantity: typed === '' ? null : Number(typed) };
    });
    if (values.some((value) => value.quantity !== null && !(Number.isInteger(value.quantity) && value.quantity >= 0))) {
      setError(t('balance.wholeNumbers'));
      return;
    }
    // The date untouched keeps each size's own moment; changed, the start of that day.
    void send(values, day && day !== firstDay ? cairoStartOfDayISO(day) : null, t('balance.corrected'));
  }

  return (
    <Modal open title={t('balance.editTitle', { title })} onClose={onClose}>
      <div className="space-y-3">
        <p className="rounded-lg bg-amber-50 px-3 py-2 text-xs text-amber-900">{t('balance.dateHelp')}</p>

        <Field label={t('balance.day')}>
          <Input type="date" value={day} max={cairoDate()} onChange={(event) => setDay(event.target.value)} />
        </Field>

        <ul className="divide-y divide-duch-line rounded-lg ring-1 ring-duch-line">
          {items.map((row) => (
            <li key={row.variant_id} className="flex items-center gap-3 px-3 py-2 text-sm">
              <bdi className="min-w-0 flex-1 font-semibold">{label(row)}</bdi>
              <div className="w-24 shrink-0">
                <Input
                  value={counts[row.variant_id] ?? ''}
                  onChange={(event) => setCounts((current) => ({ ...current, [row.variant_id]: event.target.value }))}
                  inputMode="numeric"
                  dir="ltr"
                  aria-label={`${title} ${label(row)}`}
                  className="tabular text-center"
                />
              </div>
            </li>
          ))}
        </ul>
        <p className="text-xs text-stone-500">{t('balance.emptyRemoves')}</p>

        <Field label={t('balance.note')}>
          <Input value={note} onChange={(event) => setNote(event.target.value)} placeholder={t('balance.notePlaceholder')} />
        </Field>

        {error ? <ErrorNote>{error}</ErrorNote> : null}

        {confirmDelete ? (
          <div className="space-y-2 rounded-lg bg-red-50 px-3 py-2">
            <p className="text-sm font-semibold text-red-800">{t('balance.deleteConfirm', { title })}</p>
            <div className="flex gap-2">
              <Button
                variant="danger"
                disabled={busy}
                onClick={() =>
                  void send(
                    items.map((row) => ({ variant_id: row.variant_id, quantity: null })),
                    null,
                    t('balance.deleted', { title }),
                  )
                }
              >
                {t('balance.deleteYes')}
              </Button>
              <Button variant="secondary" onClick={() => setConfirmDelete(false)} disabled={busy}>
                {t('app.cancel')}
              </Button>
            </div>
          </div>
        ) : (
          <div className="flex flex-wrap gap-2 pt-1">
            <Button className="flex-1" onClick={save} disabled={busy}>
              {busy ? t('app.loading') : t('balance.saveCorrection')}
            </Button>
            <Button variant="secondary" className="text-red-700" onClick={() => setConfirmDelete(true)} disabled={busy}>
              {t('balance.delete')}
            </Button>
          </div>
        )}
      </div>
    </Modal>
  );
}

/** +3 / −2 / 0: which way it moved the shelf. */
function signed(value: number): string {
  const n = Number(value);
  return n > 0 ? `+${n}` : n < 0 ? `−${-n}` : '0';
}

/**
 * Typing starting balances: every size, its product's sizes together, with
 * what the system holds now as a hint. Only the sizes typed are saved.
 */
function BalanceEditor({ onClose, onSaved }: { onClose: () => void; onSaved: (count: number) => void }) {
  const { t } = useLocale();
  const [sizes, setSizes] = useState<SizeRow[] | null>(null);
  const [typed, setTyped] = useState<Record<string, string>>({});
  const [day, setDay] = useState('');
  const [note, setNote] = useState('');
  const [search, setSearch] = useState('');
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);

  useEffect(() => {
    let cancelled = false;
    supabase
      .from('v_stock_overview')
      .select('variant_id, sku, product_title, size, color, quantity, is_active, track_inventory')
      .limit(5000)
      .then(({ data, error: queryError }) => {
        if (cancelled) return;
        if (queryError) {
          setError(arabicError(queryError));
          return;
        }
        // One row per size, whatever shelf it is on.
        const bySize = new Map<string, SizeRow>();
        for (const row of (data ?? []) as Array<SizeRow & { is_active: boolean; track_inventory: boolean }>) {
          if (!row.is_active || !row.track_inventory) continue;
          const current = bySize.get(row.variant_id);
          if (current) current.quantity += Number(row.quantity);
          else bySize.set(row.variant_id, { ...row, quantity: Number(row.quantity) });
        }
        setSizes([...bySize.values()]);
      });
    return () => {
      cancelled = true;
    };
  }, []);

  const term = search.trim().toLowerCase();
  const groups = useMemo(
    () =>
      byProduct(
        (sizes ?? []).filter(
          (row) => !term || row.product_title.toLowerCase().includes(term) || row.sku.toLowerCase().includes(term),
        ),
      ),
    [sizes, term],
  );

  const entries = Object.entries(typed).filter(([, value]) => value.trim() !== '');
  const invalid = entries.some(([, value]) => !/^\d+$/.test(value.trim()));

  async function save() {
    if (entries.length === 0) {
      setError(t('balance.nothingTyped'));
      return;
    }
    if (invalid) {
      setError(t('balance.wholeNumbers'));
      return;
    }
    setBusy(true);
    setError(null);
    const { data, error: rpcError } = await supabase.rpc('set_stock_baselines', {
      p_counts: entries.map(([variant_id, value]) => ({ variant_id, quantity: Number(value.trim()) })),
      // A day given: from the start of that day in Cairo. None: counted now.
      p_as_of: day ? cairoStartOfDayISO(day) : null,
      p_note: note.trim() || null,
    });
    setBusy(false);
    if (rpcError) {
      setError(arabicError(rpcError));
      return;
    }
    onSaved(Number(data ?? entries.length));
  }

  return (
    <div className="space-y-3 pb-20">
      <div className="flex flex-wrap items-center gap-2">
        <h2 className="text-base font-extrabold">{t('balance.enter')}</h2>
        <Button variant="ghost" className="ms-auto" onClick={onClose}>
          {t('app.cancel')}
        </Button>
      </div>
      <p className="text-xs text-stone-500">{t('balance.enterHelp')}</p>

      <div className="grid gap-3 sm:grid-cols-2">
        <Field label={t('balance.day')} hint={t('balance.dayHint')}>
          <Input type="date" value={day} max={cairoDate()} onChange={(event) => setDay(event.target.value)} />
        </Field>
        <Field label={t('balance.note')}>
          <Input value={note} onChange={(event) => setNote(event.target.value)} placeholder={t('balance.notePlaceholder')} />
        </Field>
      </div>

      <Input
        value={search}
        onChange={(event) => setSearch(event.target.value)}
        placeholder={t('balance.search')}
        inputMode="search"
        autoComplete="off"
      />

      {error ? <ErrorNote>{error}</ErrorNote> : null}

      {!sizes ? (
        <ListSkeleton label={t('app.loading')} />
      ) : (
        groups.map((group) => (
          <Card key={group.title} className="p-0">
            <p className="border-b border-duch-line px-4 py-2 font-bold">
              <bdi>{group.title}</bdi>
            </p>
            <ul className="divide-y divide-duch-line">
              {group.items.map((row) => (
                <li key={row.variant_id} className="flex items-center gap-3 px-4 py-2 text-sm">
                  <span className="min-w-0 flex-1">
                    <bdi className="font-semibold">{label(row)}</bdi>
                    <span className="ms-2 text-xs text-stone-500">{t('balance.systemHas', { count: row.quantity })}</span>
                  </span>
                  <div className="w-24 shrink-0">
                    <Input
                      value={typed[row.variant_id] ?? ''}
                      onChange={(event) => setTyped((current) => ({ ...current, [row.variant_id]: event.target.value }))}
                      inputMode="numeric"
                      dir="ltr"
                      placeholder={String(row.quantity)}
                      aria-label={`${group.title} ${label(row)}`}
                      className="tabular text-center"
                    />
                  </div>
                </li>
              ))}
            </ul>
          </Card>
        ))
      )}

      <div className="fixed inset-x-3 bottom-[calc(4.75rem+env(safe-area-inset-bottom,0px))] z-30 flex items-center gap-2 rounded-xl border border-duch-line bg-white p-2 shadow-lg sm:sticky sm:inset-x-auto sm:bottom-4">
        <span className="px-2 text-sm font-bold">{t('balance.typedCount', { count: entries.length })}</span>
        <Button className="ms-auto" onClick={() => void save()} disabled={busy || entries.length === 0}>
          {busy ? t('app.loading') : t('balance.save')}
        </Button>
      </div>
    </div>
  );
}
