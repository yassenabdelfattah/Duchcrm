import { useEffect, useMemo, useState } from 'react';
import { Link } from 'react-router';
import { cairoDate, cairoDatePlusDays, formatDate, formatEGP } from '@duch/shared';
import { supabase } from '../lib/supabase';
import { arabicError } from '../lib/errors';
import {
  batchCheck,
  combineChecks,
  inRange,
  productCheck,
  type BatchLine,
  type CheckReceipt,
  type CheckDamagedOut,
  type CheckOpenOrder,
  type CheckReturn,
  type CheckReturnCondition,
  type CheckSale,
  type CheckVariant,
  type DefectKind,
  type Figures,
} from '../lib/productCheck';
import { useLocale } from '../i18n';
import { Badge, ErrorNote, Field, Input, ListSkeleton, Modal, cx } from './ui';

/**
 * Products before restocking: sold, money, returns and defects over a
 * period, size by size, against what is left now. One product or several
 * together (the three puffer colours at once).
 */

export interface CheckProduct {
  id: string;
  title: string;
  variants: CheckVariant[];
}

const PAGE = 1000;

async function fetchAll<T>(build: (from: number, to: number) => PromiseLike<{ data: unknown; error: unknown }>): Promise<T[]> {
  const rows: T[] = [];
  for (let from = 0; ; from += PAGE) {
    const { data, error } = await build(from, from + PAGE - 1);
    if (error) throw error;
    const batch = (data ?? []) as T[];
    rows.push(...batch);
    if (batch.length < PAGE) return rows;
  }
}

interface Loaded {
  /** All time: the dates are applied here, and batches need every sale. */
  sales: (CheckSale & { placed_on: string })[];
  receipts: CheckReceipt[];
  returns: CheckReturn[];
  conditions: CheckReturnCondition[];
  damagedOut: CheckDamagedOut[];
  openOrders: CheckOpenOrder[];
}

type Preset = 'all' | '30' | '90' | 'custom';

const DEFECT_TONE: Record<DefectKind, 'bad' | 'warn'> = { customer: 'bad', arrived_damaged: 'bad', from_stock: 'warn' };

export function ProductCheckDialog({ products, onClose }: { products: CheckProduct[]; onClose: () => void }) {
  const { t, locale } = useLocale();
  const [preset, setPreset] = useState<Preset>('all');
  const [from, setFrom] = useState('');
  const [to, setTo] = useState('');
  const [data, setData] = useState<Loaded | null>(null);
  const [error, setError] = useState<string | null>(null);

  useEffect(() => {
    let cancelled = false;
    setData(null);
    setError(null);
    const productIds = products.map((product) => product.id);
    const ids = products.flatMap((product) => product.variants.map((v) => v.variant_id));

    async function load() {
      const [sales, returns, damaged, openOrders, received] = await Promise.all([
        fetchAll<CheckSale & { placed_on: string }>((a, b) =>
          supabase
            .from('v_report_lines')
            .select('order_id, order_number, variant_id, quantity, net_egp, placed_on')
            .in('product_id', productIds)
            .order('line_id')
            .range(a, b),
        ),
        fetchAll<CheckReturn>((a, b) =>
          supabase
            .from('v_report_returns')
            .select('return_line_id, order_id, order_number, variant_id, quantity, value_egp, reason, return_type, returned_on')
            .in('product_id', productIds)
            .order('return_line_id')
            .range(a, b),
        ),
        ids.length
          ? supabase
              .from('stock_out_lines')
              .select('variant_id, quantity, quantity_returned, stock_outs!inner(reason, note, created_at, taken_by, closed_at)')
              .in('variant_id', ids)
              .eq('stock_outs.reason', 'damaged')
          : Promise.resolve({ data: [], error: null }),
        // Every order not finished yet: where its pieces are right now.
        fetchAll<CheckOpenOrder>((a, b) =>
          supabase
            .from('v_order_list')
            .select('stage, payment_status, items')
            .eq('is_closed', false)
            .neq('stage', 'cancelled')
            .order('id')
            .range(a, b),
        ),
        // What came from the factory, and when: the batches.
        fetchAll<{ variant_id: string; quantity_delta: number; created_at: string }>((a, b) =>
          supabase
            .from('stock_movements')
            .select('variant_id, quantity_delta, created_at')
            .eq('reason', 'production_in')
            .in('variant_id', ids)
            .order('created_at')
            .range(a, b),
        ),
      ]);
      if (damaged.error) throw damaged.error;

      // Which of those orders we have the money for, and where each is now.
      const orderIds = [...new Set(sales.map((sale) => sale.order_id))];
      const state = new Map<string, { stage: string; payment_status: string }>();
      for (let i = 0; i < orderIds.length; i += 200) {
        const { data: batch, error: failed } = await supabase
          .from('v_order_list')
          .select('id, stage, payment_status')
          .in('id', orderIds.slice(i, i + 200));
        if (failed) throw failed;
        for (const row of (batch ?? []) as { id: string; stage: string; payment_status: string }[]) state.set(row.id, row);
      }
      for (const sale of sales) {
        const now = state.get(sale.order_id);
        sale.paid = now?.payment_status === 'paid' || now?.payment_status === 'partially_refunded';
        sale.stage = now?.stage;
      }

      const lineIds = returns.map((r) => r.return_line_id);
      const conditions: CheckReturnCondition[] = [];
      for (let i = 0; i < lineIds.length; i += 200) {
        const { data: batch, error: failed } = await supabase
          .from('return_lines')
          .select('id, quantity_damaged, condition_note')
          .in('id', lineIds.slice(i, i + 200));
        if (failed) throw failed;
        conditions.push(...((batch ?? []) as CheckReturnCondition[]));
      }

      type OutRow = {
        variant_id: string;
        quantity: number;
        quantity_returned: number;
        stock_outs: OutHead | OutHead[];
      };
      type OutHead = { reason: string; note: string | null; created_at: string; taken_by: string | null; closed_at: string | null };
      const damagedOut = ((damaged.data ?? []) as OutRow[]).map((row) => {
        const out = Array.isArray(row.stock_outs) ? row.stock_outs[0] : row.stock_outs;
        return {
          variant_id: row.variant_id,
          quantity: row.quantity,
          quantity_returned: row.quantity_returned,
          taken_on: cairoDate(out?.created_at ?? new Date()),
          note: out?.note ?? null,
          taken_by: out?.taken_by ?? null,
          open: !out?.closed_at,
        };
      });
      const receipts = received.map((row) => ({ variant_id: row.variant_id, on: cairoDate(row.created_at), quantity: row.quantity_delta }));
      return { sales, receipts, returns, conditions, damagedOut, openOrders };
    }

    load()
      .then((loaded) => {
        if (!cancelled) setData(loaded);
      })
      .catch((failed) => {
        if (!cancelled) setError(arabicError(failed));
      });
    return () => {
      cancelled = true;
    };
  }, [products]);

  // Each product on its own, then all of them together.
  const checks = useMemo(() => {
    if (!data) return null;
    return products.map((product) => {
      const mine = new Set(product.variants.map((v) => v.variant_id));
      const has = (id: string | null) => id !== null && mine.has(id);
      return {
        title: product.title,
        check: productCheck({
          variants: product.variants,
          sales: data.sales.filter((row) => has(row.variant_id) && inRange(row.placed_on, from, to)),
          returns: data.returns.filter((row) => has(row.variant_id)),
          conditions: data.conditions,
          damagedOut: data.damagedOut.filter((row) => has(row.variant_id)),
          openOrders: data.openOrders,
          from,
          to,
        }),
      };
    });
  }, [data, products, from, to]);
  const check = useMemo(() => (checks ? combineChecks(checks) : null), [checks]);
  // Batch by batch, whatever the dates: all the products together, then each.
  const batches = useMemo(() => {
    if (!data) return null;
    const run = (variants: CheckProduct['variants']) =>
      batchCheck({ variants, sales: data.sales, returns: data.returns, conditions: data.conditions, damagedOut: data.damagedOut, receipts: data.receipts });
    return {
      all: run(products.flatMap((product) => product.variants)),
      each: products.map((product) => ({ title: product.title, rows: run(product.variants) })),
    };
  }, [data, products]);
  const several = products.length > 1;
  const money = (value: number) => formatEGP(value, locale);

  function pick(next: Preset) {
    setPreset(next);
    if (next === 'all') {
      setFrom('');
      setTo('');
    } else if (next === '30' || next === '90') {
      setFrom(cairoDatePlusDays(-Number(next)));
      setTo(cairoDate());
    }
  }

  return (
    <Modal
      open
      wide
      title={several ? t('productCheck.titleSeveral', { count: products.length }) : t('productCheck.title', { name: products[0]?.title ?? '' })}
      onClose={onClose}
    >
      <div className="space-y-4">
        {several ? (
          <div className="flex flex-wrap gap-1.5">
            {products.map((product) => (
              <Badge key={product.id}>
                <bdi>{product.title}</bdi>
              </Badge>
            ))}
          </div>
        ) : null}

        {/* The period. */}
        <div className="space-y-2">
          <div className="flex flex-wrap gap-1.5">
            {(['all', '30', '90', 'custom'] as Preset[]).map((value) => (
              <button
                key={value}
                type="button"
                onClick={() => pick(value)}
                className={cx(
                  'min-h-9 rounded-lg border px-3 text-sm font-semibold',
                  preset === value ? 'border-duch-ink bg-duch-ink text-white' : 'border-duch-line bg-white text-stone-700',
                )}
              >
                {t(`productCheck.preset.${value}`)}
              </button>
            ))}
          </div>
          {preset === 'custom' ? (
            <div className="grid grid-cols-2 gap-2">
              <Field label={t('productCheck.from')}>
                <Input type="date" value={from} max={to || undefined} onChange={(event) => setFrom(event.target.value)} />
              </Field>
              <Field label={t('productCheck.to')}>
                <Input type="date" value={to} min={from || undefined} onChange={(event) => setTo(event.target.value)} />
              </Field>
            </div>
          ) : null}
        </div>

        {error ? <ErrorNote>{error}</ErrorNote> : null}

        {!check ? (
          error ? null : <ListSkeleton label={t('app.loading')} />
        ) : (
          <>
            {/* In the period, then right now. */}
            <div className="space-y-1.5">
              <h3 className="text-sm font-bold">{t('productCheck.inPeriod')}</h3>
              <div className="grid grid-cols-2 gap-2 sm:grid-cols-5">
                <Figure label={t('productCheck.sold')} value={String(check.totals.sold)} hint={t('productCheck.ordered', { count: check.totals.ordered })} />
                <Figure label={t('productCheck.money')} value={money(check.totals.money)} />
                <Figure
                  label={t('productCheck.paid')}
                  value={money(check.totals.paidMoney)}
                  hint={t('productCheck.paidPieces', { count: check.totals.paid })}
                />
                <Figure
                  label={t('productCheck.returned')}
                  value={String(check.totals.returned)}
                  hint={check.totals.ordered > 0 ? `${Math.round((check.totals.returned / check.totals.ordered) * 100)}%` : undefined}
                />
                <Figure label={t('productCheck.defects')} value={String(check.totals.defects)} tone={check.totals.defects > 0 ? 'bad' : undefined} />
              </div>
            </div>
            <div className="space-y-1.5">
              <h3 className="text-sm font-bold">{t('productCheck.rightNow')}</h3>
              <div className="grid grid-cols-2 gap-2 sm:grid-cols-5">
                <Figure label={t('productCheck.inStock')} value={String(check.totals.left)} hint={money(check.totals.leftValue)} />
                <Figure label={t('productCheck.toShip')} value={String(check.totals.toShip)} hint={money(check.totals.toShipValue)} />
                <Figure label={t('productCheck.road')} value={String(check.totals.road)} hint={money(check.totals.roadValue)} />
                <Figure label={t('productCheck.payLater')} value={String(check.totals.payLater)} hint={money(check.totals.payLaterValue)} />
                <Figure
                  label={t('productCheck.atFactory')}
                  value={String(check.totals.atFactory)}
                  hint={money(check.totals.atFactoryValue)}
                  tone={check.totals.atFactory > 0 ? 'bad' : undefined}
                />
              </div>
            </div>

            {/* Everything size by size in one table: all of them together, then each on its own. */}
            {several ? <h3 className="text-sm font-bold">{t('productCheck.allBySize')}</h3> : null}
            <p className="text-xs text-stone-500 sm:hidden">{t('productCheck.swipe')}</p>
            <SizeTable rows={check.bySize} totals={check.totals} />
            {several && checks
              ? checks.map(({ title, check: own }) => (
                  <div key={title} className="space-y-1.5">
                    <h3 className="text-sm font-bold">
                      <bdi>{title}</bdi>
                    </h3>
                    <SizeTable rows={own.sizes} totals={own.totals} />
                  </div>
                ))
              : null}
            <p className="text-xs text-stone-500">{t('productCheck.howSold')}</p>

            {/* Batch by batch. */}
            {batches && batches.all.length > 0 ? (
              <div className="space-y-1.5">
                <h3 className="text-sm font-bold">{t('productCheck.byBatch')}</h3>
                <p className="text-xs text-stone-500">{t('productCheck.byBatchHelp')}</p>
                <BatchTable rows={batches.all} />
                {several
                  ? batches.each
                      .filter((own) => own.rows.length > 0)
                      .map((own) => (
                        <div key={own.title} className="space-y-1.5 pt-2">
                          <h4 className="text-xs font-bold">
                            <bdi>{own.title}</bdi>
                          </h4>
                          <BatchTable rows={own.rows} />
                        </div>
                      ))
                  : null}
              </div>
            ) : null}

            {/* Why they came back. */}
            {check.reasons.length > 0 ? (
              <div className="space-y-1.5">
                <h3 className="text-sm font-bold">{t('productCheck.whyBack')}</h3>
                <div className="flex flex-wrap gap-1.5">
                  {check.reasons.map((row) => (
                    <Badge key={row.reason} tone={row.reason === 'faulty' ? 'bad' : 'neutral'}>
                      {reasonLabel(row.reason, t)} · {row.quantity}
                    </Badge>
                  ))}
                </div>
              </div>
            ) : null}

            {/* Every defect. */}
            <div className="space-y-1.5">
              <h3 className="text-sm font-bold">{t('productCheck.defectList')}</h3>
              {check.defects.length === 0 ? (
                <p className="text-sm text-stone-500">{t('productCheck.noDefects')}</p>
              ) : (
                <ul className="divide-y divide-duch-line rounded-lg border border-duch-line">
                  {check.defects.map((defect, index) => (
                    <li key={index} className="space-y-1 px-3 py-2 text-sm">
                      <div className="flex flex-wrap items-center gap-2">
                        <Badge tone={DEFECT_TONE[defect.kind]}>{t(`productCheck.kind.${defect.kind}`)}</Badge>
                        <span className="font-bold">
                          <bdi>{several ? `${defect.product} · ${defect.label}` : defect.label}</bdi> × {defect.quantity}
                        </span>
                        <span className="ms-auto text-xs text-stone-500">{formatDate(defect.on, locale)}</span>
                      </div>
                      <div className="flex flex-wrap gap-x-3 text-xs text-stone-600">
                        {defect.order_number ? (
                          <Link className="font-semibold underline" to={`/orders?q=${encodeURIComponent(defect.order_number)}`}>
                            {defect.order_number}
                          </Link>
                        ) : null}
                        {defect.stillAway > 0 ? (
                          <span className="font-bold text-red-700">
                            {t('productCheck.stillAway', {
                              count: defect.stillAway,
                              who: defect.takenBy || t('productCheck.factory'),
                              days: Math.max(0, Math.floor((Date.now() - new Date(defect.on).getTime()) / 86_400_000)),
                            })}
                          </span>
                        ) : defect.back !== null ? (
                          <span>{defect.back >= defect.quantity ? t('productCheck.backAll') : t('productCheck.gaveUp')}</span>
                        ) : null}
                        {defect.note ? <bdi>{defect.note}</bdi> : null}
                      </div>
                    </li>
                  ))}
                </ul>
              )}
            </div>
          </>
        )}
      </div>
    </Modal>
  );
}

function SizeTable({ rows, totals }: { rows: (Figures & { label: string })[]; totals: Figures }) {
  const { t, locale } = useLocale();
  const money = (value: number) => formatEGP(value, locale);
  const head = 'px-2 py-2 text-end font-semibold';
  const cells = (row: Figures, bold = false) => (
    <>
      <td className="px-2 py-2 text-end font-bold">{row.sold}</td>
      <td className="px-2 py-2 text-end text-stone-600">{row.returned}</td>
      <td className="whitespace-nowrap px-2 py-2 text-end">{money(row.money)}</td>
      <td className="px-2 py-1.5 text-end">
        <span className="block whitespace-nowrap font-semibold text-emerald-700">{money(row.paidMoney)}</span>
        {row.paid > 0 ? <span className="block text-[11px] text-stone-500">{t('productCheck.paidPieces', { count: row.paid })}</span> : null}
      </td>
      <td className={cx('px-2 py-2 text-end', row.defects > 0 ? 'font-bold text-red-700' : 'text-stone-400')}>{row.defects}</td>
      <Now count={row.left} value={money(row.leftValue)} warn={row.left === 0} bold={bold} first />
      <Now count={row.toShip} value={money(row.toShipValue)} bold={bold} />
      <Now count={row.road} value={money(row.roadValue)} bold={bold} />
      <Now count={row.payLater} value={money(row.payLaterValue)} bold={bold} />
      <Now count={row.atFactory} value={money(row.atFactoryValue)} bold={bold} warn={row.atFactory > 0} />
    </>
  );
  return (
    <div className="overflow-x-auto rounded-lg border border-duch-line">
      <table className="w-full min-w-[58rem] text-sm">
        <thead className="bg-stone-50 text-xs text-stone-500">
          <tr>
            <th rowSpan={2} className="sticky start-0 bg-stone-50 px-2 py-2 text-start font-semibold">
              {t('productCheck.size')}
            </th>
            <th colSpan={5} className="border-b border-duch-line px-2 pt-2 text-center font-bold text-stone-700">
              {t('productCheck.inPeriod')}
            </th>
            <th colSpan={5} className="border-b border-s border-duch-line px-2 pt-2 text-center font-bold text-stone-700">
              {t('productCheck.rightNow')}
            </th>
          </tr>
          <tr>
            <th className={head}>{t('productCheck.sold')}</th>
            <th className={head}>{t('productCheck.returnedShort')}</th>
            <th className={head}>{t('productCheck.money')}</th>
            <th className={head}>{t('productCheck.paid')}</th>
            <th className={head}>{t('productCheck.defectsShort')}</th>
            <th className={cx(head, 'border-s border-duch-line')}>{t('productCheck.inStock')}</th>
            <th className={head}>{t('productCheck.toShip')}</th>
            <th className={head}>{t('productCheck.road')}</th>
            <th className={head}>{t('productCheck.payLater')}</th>
            <th className={head}>{t('productCheck.atFactory')}</th>
          </tr>
        </thead>
        <tbody className="tabular divide-y divide-duch-line">
          {rows.map((row) => (
            <tr key={row.label}>
              <td className="sticky start-0 bg-white px-2 py-2 font-bold">
                <bdi>{row.label || '—'}</bdi>
              </td>
              {cells(row)}
            </tr>
          ))}
        </tbody>
        <tfoot className="tabular border-t-2 border-duch-line bg-stone-50">
          <tr>
            <td className="sticky start-0 bg-stone-50 px-2 py-2 font-extrabold">{t('productCheck.total')}</td>
            {cells(totals, true)}
          </tr>
        </tfoot>
      </table>
    </div>
  );
}

function BatchTable({ rows }: { rows: BatchLine[] }) {
  const { t, locale } = useLocale();
  const money = (value: number) => formatEGP(value, locale);
  const head = 'px-2 py-2 text-end font-semibold';
  const when = (row: BatchLine) =>
    row.number === 0
      ? t('productCheck.noBatch')
      : row.from === row.to
        ? formatDate(row.from!, locale)
        : `${formatDate(row.from!, locale)} – ${formatDate(row.to!, locale)}`;
  return (
    <div className="overflow-x-auto rounded-lg border border-duch-line">
      <table className="w-full min-w-[60rem] text-sm">
        <thead className="bg-stone-50 text-xs text-stone-500">
          <tr>
            <th className="sticky start-0 bg-stone-50 px-2 py-2 text-start font-semibold">{t('productCheck.batch')}</th>
            <th className={head}>{t('productCheck.made')}</th>
            <th className={head}>{t('productCheck.sold')}</th>
            <th className={head}>{t('productCheck.returnedShort')}</th>
            <th className={head}>{t('productCheck.money')}</th>
            <th className={cx(head, 'border-s border-duch-line')}>{t('productCheck.soldPaid')}</th>
            <th className={head}>{t('productCheck.inStock')}</th>
            <th className={head}>{t('productCheck.toShip')}</th>
            <th className={head}>{t('productCheck.road')}</th>
            <th className={head}>{t('productCheck.payLater')}</th>
            <th className={cx(head, 'border-s border-duch-line')}>{t('productCheck.defectsShort')}</th>
          </tr>
        </thead>
        <tbody className="tabular divide-y divide-duch-line">
          {rows.map((row) => (
            <tr key={row.number}>
              <td className={cx('sticky start-0 bg-white px-2 py-2 font-bold', row.number === 0 && 'font-normal text-stone-500')}>
                <bdi>{when(row)}</bdi>
              </td>
              <td className="px-2 py-2 text-end">{row.number === 0 ? '—' : row.made}</td>
              <td className="px-2 py-2 text-end font-bold">
                {row.sold}
                {row.made > 0 ? <span className="block text-[11px] font-normal text-stone-500">{Math.round((row.sold / row.made) * 100)}%</span> : null}
              </td>
              <td className="px-2 py-2 text-end text-stone-600">{row.returned}</td>
              <td className="whitespace-nowrap px-2 py-2 text-end">{money(row.money)}</td>
              <td className="border-s border-duch-line px-2 py-1.5 text-end">
                <span className={cx('block', row.paid > 0 ? 'font-bold text-emerald-700' : 'text-stone-400')}>{row.paid}</span>
                {row.paid > 0 ? <span className="block whitespace-nowrap text-[11px] text-emerald-700">{money(row.paidMoney)}</span> : null}
              </td>
              <Now count={row.left} value={money(row.leftValue)} />
              <Now count={row.toShip} value={money(row.toShipValue)} />
              <Now count={row.road} value={money(row.roadValue)} />
              <Now count={row.payLater} value={money(row.payLaterValue)} />
              <td className={cx('border-s border-duch-line px-2 py-2 text-end', row.defects > 0 ? 'font-bold text-red-700' : 'text-stone-400')}>
                {row.defects}
              </td>
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}

/** A count right now, with what it is worth under it. */
function Now({ count, value, warn, bold, first }: { count: number; value: string; warn?: boolean; bold?: boolean; first?: boolean }) {
  return (
    <td className={cx('px-2 py-1.5 text-end', first && 'border-s border-duch-line')}>
      <span className={cx('block', bold || count > 0 ? 'font-bold' : 'text-stone-400', warn && 'text-red-700')}>{count}</span>
      {count > 0 ? <span className="block whitespace-nowrap text-[11px] text-stone-500">{value}</span> : null}
    </td>
  );
}

function reasonLabel(reason: string, t: (key: string) => string): string {
  if (reason === 'exchange') return t('productCheck.exchange');
  if (reason === 'unknown') return t('productCheck.noReason');
  return t(`returnReason.${reason}`);
}

function Figure({ label, value, hint, tone }: { label: string; value: string; hint?: string; tone?: 'bad' }) {
  return (
    <div className="rounded-lg bg-stone-50 p-3">
      <p className="text-xs text-stone-500">{label}</p>
      <p className={cx('tabular text-lg font-extrabold', tone === 'bad' && 'text-red-700')}>{value}</p>
      {hint ? <p className="text-xs text-stone-500">{hint}</p> : null}
    </div>
  );
}
