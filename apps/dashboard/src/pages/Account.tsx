import { useCallback, useEffect, useMemo, useState } from 'react';
import { Link } from 'react-router';
import { Plus, Trash2 } from 'lucide-react';
import { cairoDate, formatDate, formatEGP } from '@duch/shared';
import { supabase } from '../lib/supabase';
import { arabicError } from '../lib/errors';
import { duchAccount, type AccountCount, type AccountEntry, type GiftPool } from '../lib/duchAccount';
import { handoverMessageInput, type HandoverItem } from '../lib/handover';
import { readDetails } from '../components/Handover';
import { useLocale } from '../i18n';
import { Button, Card, Code, ErrorNote, Field, Input, ListSkeleton, cx, toast } from '../components/ui';

/**
 * The Duch account (the owner, 2027-01-02): what should be in the bank
 * account he keeps for Duch, and why - the sales money held until a
 * handover, the gift money the accountant gave, less the expenses he paid
 * and is owed back - beside what he actually found there. It replaces the
 * sheet he kept by hand: the sales rows fill themselves.
 */

const amountOf = (text: string) => {
  const value = Number(text.replace(/,/g, ''));
  return Number.isFinite(value) && text.trim() !== '' ? value : null;
};

interface Loaded {
  open: HandoverItem[];
  entries: AccountEntry[];
  handovers: { closed_at: string; gift_fund_egp: number | null }[];
  counts: AccountCount[];
  /** The open handover's gift share, as the handover page works it out. */
  giftOwed: number;
}

export function Account() {
  const { t, locale } = useLocale();
  const [data, setData] = useState<Loaded | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [showSales, setShowSales] = useState(false);

  const load = useCallback(async () => {
    const [open, entries, handovers, counts] = await Promise.all([
      supabase.from('v_handover_open').select('*').order('received_on').order('ref_id').limit(2000),
      supabase.from('account_entries').select('*').order('happened_on', { ascending: false }).order('created_at', { ascending: false }),
      supabase.from('v_handovers').select('closed_at, gift_fund_egp').limit(1000),
      supabase.from('account_counts').select('*').order('counted_on', { ascending: false }).order('created_at', { ascending: false }).limit(50),
    ]);
    const failed = open.error ?? entries.error ?? handovers.error ?? counts.error;
    if (failed) {
      setError(arabicError(failed));
      return;
    }
    const rows = (open.data ?? []) as HandoverItem[];
    let giftOwed = 0;
    try {
      giftOwed = handoverMessageInput(rows, await readDetails(rows), (key) => key).giftFund;
    } catch (caught) {
      setError(arabicError(caught as { message?: string }));
      return;
    }
    setError(null);
    setData({
      giftOwed,
      open: rows,
      entries: (entries.data ?? []) as AccountEntry[],
      handovers: (handovers.data ?? []) as Loaded['handovers'],
      counts: (counts.data ?? []) as AccountCount[],
    });
  }, []);

  useEffect(() => {
    void load();
  }, [load]);

  const figures = useMemo(() => (data ? duchAccount(data) : null), [data]);
  const money = (value: number) => formatEGP(Number(value), locale);

  async function change(run: () => PromiseLike<{ error: { message?: string; code?: string } | null }>) {
    const { error: failed } = await run();
    if (failed) {
      setError(arabicError(failed));
      return;
    }
    void load();
  }

  if (!data || !figures) return error ? <ErrorNote>{error}</ErrorNote> : <ListSkeleton label={t('app.loading')} />;

  const gifts = data.entries.filter((entry) => entry.kind === 'gift_money');
  const expenses = data.entries.filter((entry) => entry.kind === 'expense');

  return (
    <div className="space-y-4">
      <h1 className="text-lg font-extrabold">{t('account.title')}</h1>
      <p className="text-xs text-stone-500">{t('account.help')}</p>
      {error ? <ErrorNote>{error}</ErrorNote> : null}

      <Card className="space-y-2">
        <Row label={t('account.sales')} value={money(figures.sales)} />
        {figures.giftOwed !== 0 ? <Row label={t('account.giftOwed')} value={money(figures.giftOwed)} /> : null}
        <Row label={t('account.giftLeft')} value={money(figures.giftLeft)} />
        <Row label={t('account.expensesOwed')} value={figures.expensesOwed === 0 ? money(0) : `− ${money(figures.expensesOwed)}`} />
        <Row strong label={t('account.expected')} value={money(figures.expected)} />
        <Row
          label={
            figures.counted
              ? t('account.countedOn', { day: formatDate(figures.counted.counted_on, locale) })
              : t('account.counted')
          }
          value={figures.counted ? money(figures.counted.amount_egp) : '—'}
        />
        {figures.extra !== null ? (
          <Row
            strong
            tone={figures.extra === 0 ? 'good' : 'warn'}
            label={t(figures.extra === 0 ? 'account.matches' : figures.extra > 0 ? 'account.extra' : 'account.short')}
            value={figures.extra === 0 ? '✓' : money(Math.abs(figures.extra))}
          />
        ) : null}
        {figures.extra !== null && figures.extra !== 0 ? <p className="text-xs text-stone-500">{t('account.extraHelp')}</p> : null}
      </Card>

      <CountForm onSaved={load} />

      <Card className="space-y-3">
        <Heading title={t('account.salesTitle')} total={money(figures.sales)} help={t('account.salesHelp')} />
        <div className="flex flex-wrap gap-3 text-xs font-semibold">
          <button type="button" className="text-duch-accent hover:underline" onClick={() => setShowSales((shown) => !shown)}>
            {showSales ? t('account.hideRows') : t('account.showRows', { count: data.open.length })}
          </button>
          <Link to="/settlements" className="text-duch-accent hover:underline">
            {t('account.toHandover')}
          </Link>
        </div>
        {showSales ? (
          <ul className="divide-y divide-duch-line rounded-lg ring-1 ring-duch-line">
            {data.open.map((row) => (
              <li key={`${row.source}:${row.ref_id}`} className="flex flex-wrap items-center gap-x-3 gap-y-1 px-3 py-2 text-sm">
                <span className="w-24 text-xs text-stone-500">{formatDate(row.received_on, locale)}</span>
                <span className="min-w-[10rem] flex-1">
                  <Code>{row.label ?? '—'}</Code>
                  <span className="ms-2 text-xs text-stone-500">
                    {[t(`handover.source.${row.source}`), row.customer_name].filter(Boolean).join(' · ')}
                  </span>
                </span>
                <span className={cx('tabular w-24 text-end font-bold', Number(row.amount_egp) < 0 && 'text-red-700')}>{money(row.amount_egp)}</span>
              </li>
            ))}
          </ul>
        ) : null}
      </Card>

      <Card className="space-y-3">
        <Heading title={t('account.giftTitle')} total={money(figures.giftLeft)} help={t('account.giftHelp', { given: money(figures.giftIn), used: money(figures.giftUsed), owed: money(figures.giftOwed) })} />
        <EntryForm kind="gift_money" placeholder={t('account.giftPlaceholder')} onSaved={load} />
        <EntryList
          entries={gifts}
          pools={figures.pools}
          onRemove={(entry) => change(() => supabase.from('account_entries').delete().eq('id', entry.id))}
        />
      </Card>

      <Card className="space-y-3">
        <Heading title={t('account.expensesTitle')} total={money(figures.expensesOwed)} help={t('account.expensesHelp')} />
        <EntryForm kind="expense" placeholder={t('account.expensePlaceholder')} onSaved={load} />
        <EntryList
          entries={expenses}
          onRemove={(entry) => change(() => supabase.from('account_entries').delete().eq('id', entry.id))}
          onSettle={(entry) =>
            change(() =>
              supabase
                .from('account_entries')
                .update({ settled_on: entry.settled_on ? null : cairoDate() })
                .eq('id', entry.id),
            )
          }
        />
      </Card>

      {data.counts.length > 1 ? (
        <Card className="space-y-2">
          <h2 className="text-sm font-bold">{t('account.countsTitle')}</h2>
          <ul className="divide-y divide-duch-line text-sm">
            {data.counts.map((count) => (
              <li key={count.id} className="flex items-center gap-3 py-1.5">
                <span className="w-24 text-xs text-stone-500">{formatDate(count.counted_on, locale)}</span>
                <span className="flex-1 text-xs text-stone-500">{count.note}</span>
                <span className="tabular font-bold">{money(count.amount_egp)}</span>
              </li>
            ))}
          </ul>
        </Card>
      ) : null}
    </div>
  );
}

function Row({ label, value, strong, tone }: { label: string; value: string; strong?: boolean; tone?: 'good' | 'warn' }) {
  return (
    <div
      className={cx(
        'flex items-baseline justify-between gap-3 text-sm',
        strong && 'border-t border-duch-line pt-2 text-base font-extrabold',
        tone === 'good' && 'text-emerald-700',
        tone === 'warn' && 'text-amber-700',
      )}
    >
      <span>{label}</span>
      <span className="tabular font-bold">{value}</span>
    </div>
  );
}

function Heading({ title, total, help }: { title: string; total: string; help: string }) {
  return (
    <div>
      <div className="flex items-baseline justify-between gap-3">
        <h2 className="text-sm font-bold">{title}</h2>
        <span className="tabular text-sm font-extrabold">{total}</span>
      </div>
      <p className="mt-0.5 text-xs text-stone-500">{help}</p>
    </div>
  );
}

/** What is in the account today, typed from the bank's own figure. */
function CountForm({ onSaved }: { onSaved: () => void }) {
  const { t } = useLocale();
  const [amount, setAmount] = useState('');
  const [saving, setSaving] = useState(false);
  const [error, setError] = useState<string | null>(null);

  async function save() {
    const value = amountOf(amount);
    if (value === null || value < 0) {
      setError(t('profit.needAmount'));
      return;
    }
    setSaving(true);
    setError(null);
    const { error: failed } = await supabase.from('account_counts').insert({ counted_on: cairoDate(), amount_egp: value });
    setSaving(false);
    if (failed) {
      setError(arabicError(failed));
      return;
    }
    setAmount('');
    toast(t('profit.saved'));
    onSaved();
  }

  return (
    <Card className="space-y-2">
      <div className="flex flex-wrap items-end gap-3">
        <div className="min-w-[10rem] flex-1">
          <Field label={t('account.countLabel')}>
            <Input value={amount} onChange={(event) => setAmount(event.target.value)} inputMode="decimal" placeholder="0" className="tabular" dir="ltr" />
          </Field>
        </div>
        <Button disabled={saving} onClick={() => void save()}>
          {t('account.countSave')}
        </Button>
      </div>
      {error ? <ErrorNote>{error}</ErrorNote> : null}
    </Card>
  );
}

function EntryForm({ kind, placeholder, onSaved }: { kind: AccountEntry['kind']; placeholder: string; onSaved: () => void }) {
  const { t } = useLocale();
  const [amount, setAmount] = useState('');
  const [day, setDay] = useState(cairoDate());
  const [description, setDescription] = useState('');
  const [saving, setSaving] = useState(false);
  const [error, setError] = useState<string | null>(null);

  async function add() {
    const value = amountOf(amount);
    if (value === null || value <= 0) {
      setError(t('profit.needAmount'));
      return;
    }
    if (!description.trim()) {
      setError(t('account.needDescription'));
      return;
    }
    setSaving(true);
    setError(null);
    const { error: failed } = await supabase
      .from('account_entries')
      .insert({ kind, happened_on: day, description: description.trim(), amount_egp: value });
    setSaving(false);
    if (failed) {
      setError(arabicError(failed));
      return;
    }
    setAmount('');
    setDescription('');
    toast(t('profit.saved'));
    onSaved();
  }

  return (
    <div className="space-y-2">
      <div className="grid gap-3 sm:grid-cols-4">
        <Field label={t('profit.amount')}>
          <Input value={amount} onChange={(event) => setAmount(event.target.value)} inputMode="decimal" placeholder="0" className="tabular" dir="ltr" />
        </Field>
        <Field label={t('account.day')}>
          <Input type="date" value={day} onChange={(event) => event.target.value && setDay(event.target.value)} className="tabular" />
        </Field>
        <div className="sm:col-span-2">
          <Field label={t('account.description')}>
            <Input value={description} onChange={(event) => setDescription(event.target.value)} placeholder={placeholder} />
          </Field>
        </div>
      </div>
      {error ? <ErrorNote>{error}</ErrorNote> : null}
      <Button variant="secondary" disabled={saving} onClick={() => void add()}>
        <Plus className="h-4 w-4" aria-hidden />
        {t('account.add')}
      </Button>
    </div>
  );
}

function EntryList({
  entries,
  pools,
  onRemove,
  onSettle,
}: {
  entries: AccountEntry[];
  /** Gift money: what came out of each lot. */
  pools?: GiftPool[];
  onRemove: (entry: AccountEntry) => void;
  onSettle?: (entry: AccountEntry) => void;
}) {
  const { t, locale } = useLocale();
  if (entries.length === 0) return <p className="text-sm text-stone-500">{t('account.none')}</p>;
  const poolOf = new Map((pools ?? []).map((pool) => [pool.entry.id, pool]));
  const egp = (value: number) => formatEGP(value, locale);
  return (
    <ul className="divide-y divide-duch-line rounded-lg ring-1 ring-duch-line">
      {entries.map((entry) => (
        <li key={entry.id} className="flex flex-wrap items-center gap-x-3 gap-y-1 px-3 py-2 text-sm">
          <span className="w-24 text-xs text-stone-500">{formatDate(entry.happened_on, locale)}</span>
          <span className="min-w-[10rem] flex-1">
            <bdi>{entry.description}</bdi>
            {poolOf.has(entry.id) ? (
              <span className="block text-xs text-stone-500">
                {t('account.giftPool', {
                  paid: egp(poolOf.get(entry.id)!.paid),
                  owed: egp(poolOf.get(entry.id)!.owed),
                  left: egp(poolOf.get(entry.id)!.left),
                })}
              </span>
            ) : null}
            {entry.settled_on ? (
              <span className="ms-2 text-xs font-semibold text-emerald-700">{t('account.paidBackOn', { day: formatDate(entry.settled_on, locale) })}</span>
            ) : null}
          </span>
          <span className={cx('tabular w-24 text-end font-bold', entry.settled_on && 'text-stone-400 line-through')}>
            {formatEGP(Number(entry.amount_egp), locale)}
          </span>
          {onSettle ? (
            <Button variant="secondary" className="min-h-9 px-3 text-xs" onClick={() => onSettle(entry)}>
              {t(entry.settled_on ? 'account.notPaidBack' : 'account.paidBack')}
            </Button>
          ) : null}
          <button
            type="button"
            aria-label={t('account.remove')}
            className="rounded p-1.5 text-stone-400 hover:bg-stone-100 hover:text-red-700"
            onClick={() => {
              if (window.confirm(t('profit.confirmDelete'))) onRemove(entry);
            }}
          >
            <Trash2 className="h-4 w-4" aria-hidden />
          </button>
        </li>
      ))}
    </ul>
  );
}
