import { useEffect, useMemo, useState } from 'react';
import { Link } from 'react-router';
import { cairoDate, cairoDatePlusDays, formatDate, formatEGP } from '@duch/shared';
import { supabase } from '../lib/supabase';
import { arabicError } from '../lib/errors';
import {
  combineChecks,
  productCheck,
  type CheckDamagedOut,
  type CheckReturn,
  type CheckReturnCondition,
  type CheckSale,
  type CheckVariant,
  type DefectKind,
  type SizeLine,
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
  sales: CheckSale[];
  returns: CheckReturn[];
  conditions: CheckReturnCondition[];
  damagedOut: CheckDamagedOut[];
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
      const [sales, returns, damaged] = await Promise.all([
        fetchAll<CheckSale>((a, b) => {
          let query = supabase
            .from('v_report_lines')
            .select('order_id, order_number, variant_id, quantity, net_egp')
            .in('product_id', productIds);
          if (from) query = query.gte('placed_on', from);
          if (to) query = query.lte('placed_on', to);
          return query.order('line_id').range(a, b);
        }),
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
              .select('variant_id, quantity, quantity_returned, stock_outs!inner(reason, note, created_at)')
              .in('variant_id', ids)
              .eq('stock_outs.reason', 'damaged')
          : Promise.resolve({ data: [], error: null }),
      ]);
      if (damaged.error) throw damaged.error;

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
        stock_outs: { reason: string; note: string | null; created_at: string } | { reason: string; note: string | null; created_at: string }[];
      };
      const damagedOut = ((damaged.data ?? []) as OutRow[]).map((row) => {
        const out = Array.isArray(row.stock_outs) ? row.stock_outs[0] : row.stock_outs;
        return {
          variant_id: row.variant_id,
          quantity: row.quantity,
          quantity_returned: row.quantity_returned,
          taken_on: cairoDate(out?.created_at ?? new Date()),
          note: out?.note ?? null,
        };
      });
      return { sales, returns, conditions, damagedOut };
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
  }, [products, from, to]);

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
          sales: data.sales.filter((row) => has(row.variant_id)),
          returns: data.returns.filter((row) => has(row.variant_id)),
          conditions: data.conditions,
          damagedOut: data.damagedOut.filter((row) => has(row.variant_id)),
          from,
          to,
        }),
      };
    });
  }, [data, products, from, to]);
  const check = useMemo(() => (checks ? combineChecks(checks) : null), [checks]);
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
            {/* The headline figures. */}
            <div className="grid grid-cols-2 gap-2">
              <Figure label={t('productCheck.sold')} value={String(check.totals.sold)} hint={t('productCheck.ordered', { count: check.totals.ordered })} />
              <Figure label={t('productCheck.money')} value={money(check.totals.money)} />
              <Figure
                label={t('productCheck.returned')}
                value={String(check.totals.returned)}
                hint={check.totals.ordered > 0 ? `${Math.round((check.totals.returned / check.totals.ordered) * 100)}%` : undefined}
              />
              <Figure label={t('productCheck.left')} value={String(check.totals.left)} hint={t('productCheck.leftNow')} />
              <Figure
                label={t('productCheck.defects')}
                value={String(check.totals.defects)}
                tone={check.totals.defects > 0 ? 'bad' : undefined}
              />
            </div>

            {/* Size by size: all of them together, then each on its own. */}
            {several ? <h3 className="text-sm font-bold">{t('productCheck.allBySize')}</h3> : null}
            <SizeTable rows={check.bySize} />
            {several && checks
              ? checks.map(({ title, check: own }) => (
                  <div key={title} className="space-y-1.5">
                    <h3 className="flex flex-wrap items-baseline gap-x-2 text-sm font-bold">
                      <bdi>{title}</bdi>
                      <span className="tabular text-xs font-normal text-stone-500">
                        {t('productCheck.summary', { sold: own.totals.sold, money: money(own.totals.money), left: own.totals.left })}
                      </span>
                    </h3>
                    <SizeTable rows={own.sizes} />
                  </div>
                ))
              : null}
            <p className="text-xs text-stone-500">{t('productCheck.howSold')}</p>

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
                        {defect.back !== null ? (
                          <span>
                            {defect.back >= defect.quantity
                              ? t('productCheck.backAll')
                              : t('productCheck.stillOut', { count: defect.quantity - defect.back })}
                          </span>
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

function SizeTable({ rows }: { rows: Omit<SizeLine, 'variant_id'>[] }) {
  const { t, locale } = useLocale();
  return (
    <div className="overflow-x-auto rounded-lg border border-duch-line">
      <table className="w-full text-sm">
        <thead className="bg-stone-50 text-xs text-stone-500">
          <tr>
            <th className="px-2 py-2 text-start font-semibold">{t('productCheck.size')}</th>
            <th className="px-2 py-2 text-end font-semibold">{t('productCheck.sold')}</th>
            <th className="px-2 py-2 text-end font-semibold">{t('productCheck.returnedShort')}</th>
            <th className="px-2 py-2 text-end font-semibold">{t('productCheck.money')}</th>
            <th className="px-2 py-2 text-end font-semibold">{t('productCheck.left')}</th>
            <th className="px-2 py-2 text-end font-semibold">{t('productCheck.defectsShort')}</th>
          </tr>
        </thead>
        <tbody className="tabular divide-y divide-duch-line">
          {rows.map((row) => (
            <tr key={row.label}>
              <td className="px-2 py-2 font-bold">
                <bdi>{row.label || '—'}</bdi>
              </td>
              <td className="px-2 py-2 text-end font-bold">{row.sold}</td>
              <td className="px-2 py-2 text-end text-stone-600">{row.returned}</td>
              <td className="whitespace-nowrap px-2 py-2 text-end">{formatEGP(row.money, locale)}</td>
              <td className={cx('px-2 py-2 text-end font-bold', row.left === 0 && 'text-red-700')}>{row.left}</td>
              <td className={cx('px-2 py-2 text-end', row.defects > 0 ? 'font-bold text-red-700' : 'text-stone-400')}>{row.defects}</td>
            </tr>
          ))}
        </tbody>
      </table>
    </div>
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
