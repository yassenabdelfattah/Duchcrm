import { useEffect, useMemo, useRef, useState } from 'react';
import { formatDate, formatEGP, sumMoney } from '@duch/shared';
import { supabase } from '../lib/supabase';
import { arabicError } from '../lib/errors';
import { accountantMessage } from '../lib/accountantMessage';
import { copyText } from '../lib/clipboard';
import { giftTotals, type OfferGift } from '../lib/offers';
import { useLocale } from '../i18n';
import { Badge, Button, ErrorNote, Spinner, cx } from './ui';
import { productTitle, type Breakdown, type ProductRow, type StatementLine } from './AccountantSummary';

/**
 * Several statements printed as one (the owner, 2026-11-22): the accountant
 * message for all of them first - the part that matters most - then each
 * statement and what it transferred with the grand total, the products and
 * the money added together, and every statement's lines under its own
 * heading. Read-only: it only reads the views a single statement reads.
 */

interface HeaderRow {
  id: string;
  reference: string | null;
  received_at: string | null;
  status: 'draft' | 'reviewed' | 'exported';
  net_received_egp: number | null;
  line_count: number;
  collected_egp: number;
  fees_egp: number;
  net_egp: number;
}

type Line = StatementLine & { settlement_id: string };
type Product = ProductRow & { settlement_id: string };
type BreakdownRow = Breakdown & { settlement_id: string };

const PAGE = 1000;

// On paper: what was delivered, then what came back, then the statement's own
// charges - each by order number, so a line is easy to find against theirs.
const OUTCOME_ORDER: Record<string, number> = { delivered: 0, returned_refused: 1, returned_no_response: 1, returned_other: 1, adjustment: 2 };
const byOutcomeThenOrder = (a: Line, b: Line) =>
  (OUTCOME_ORDER[a.outcome] ?? 1) - (OUTCOME_ORDER[b.outcome] ?? 1) ||
  (a.order_number ?? a.tracking_number ?? '').localeCompare(b.order_number ?? b.tracking_number ?? '', 'en', { numeric: true });

/** Every row, a page at a time: the API returns at most 1,000 a request. */
async function readAll<T>(read: (from: number, to: number) => PromiseLike<{ data: unknown; error: unknown }>): Promise<T[]> {
  const rows: T[] = [];
  for (let from = 0; ; from += PAGE) {
    const { data, error } = await read(from, from + PAGE - 1);
    if (error) throw error;
    const batch = (data ?? []) as T[];
    rows.push(...batch);
    if (batch.length < PAGE) return rows;
  }
}

export function CombinedStatements({ ids, onClose }: { ids: string[]; onClose: () => void }) {
  const { t, locale } = useLocale();
  const [headers, setHeaders] = useState<HeaderRow[] | null>(null);
  const [lines, setLines] = useState<Line[]>([]);
  const [products, setProducts] = useState<Product[]>([]);
  const [breakdowns, setBreakdowns] = useState<BreakdownRow[]>([]);
  const [gifts, setGifts] = useState<OfferGift[]>([]);
  const [error, setError] = useState<string | null>(null);
  const [status, setStatus] = useState<'idle' | 'copied' | 'selected'>('idle');
  const messageBox = useRef<HTMLTextAreaElement>(null);

  useEffect(() => {
    let cancelled = false;
    Promise.all([
      readAll<HeaderRow>((a, b) =>
        supabase.from('v_settlements').select('*').in('id', ids).order('received_at', { ascending: true, nullsFirst: false }).range(a, b),
      ),
      // Ordered only so the pages do not overlap; each statement's lines are
      // sorted for paper where they are shown.
      readAll<Line>((a, b) => supabase.from('v_settlement_statement').select('*').in('settlement_id', ids).order('line_id').range(a, b)),
      readAll<Product>((a, b) =>
        supabase.from('v_settlement_products').select('*').in('settlement_id', ids).order('total_egp', { ascending: false }).range(a, b),
      ),
      readAll<BreakdownRow>((a, b) => supabase.from('v_settlement_breakdown').select('*').in('settlement_id', ids).range(a, b)),
    ])
      .then(async ([h, l, p, b]) => {
        const orderIds = [...new Set(l.map((line) => line.order_id).filter((id): id is string => Boolean(id)))];
        const given = orderIds.length > 0 ? await supabase.from('v_offer_gifts').select('*').in('order_id', orderIds) : { data: [] };
        if (cancelled) return;
        setHeaders(h);
        setLines(l);
        setProducts(p);
        setBreakdowns(b);
        setGifts((given.data ?? []) as OfferGift[]);
      })
      .catch((caught: { message?: string; code?: string }) => {
        if (!cancelled) setError(arabicError(caught));
      });
    return () => {
      cancelled = true;
    };
  }, [ids]);

  // The products of all of them, one row per product and price.
  const merged = useMemo(() => {
    const rows = new Map<string, ProductRow>();
    for (const p of products) {
      const title = productTitle(p, t);
      const key = `${title}\u0000${Number(p.unit_price_egp)}`;
      const row = rows.get(key) ?? { title, unit_price_egp: Number(p.unit_price_egp), quantity: 0, total_egp: 0 };
      row.quantity += Number(p.quantity);
      row.total_egp = sumMoney([row.total_egp, Number(p.total_egp)]);
      rows.set(key, row);
    }
    return [...rows.values()].sort((a, b) => b.total_egp - a.total_egp);
  }, [products, t]);

  const total = useMemo(() => {
    const add = (pick: (row: BreakdownRow) => number) => sumMoney(breakdowns.map((row) => Number(pick(row))));
    return {
      goods: add((row) => row.goods_egp),
      shipping: add((row) => row.customer_shipping_egp),
      difference: add((row) => row.collection_difference_egp),
      fees: add((row) => row.fees_egp),
      net: add((row) => row.net_egp),
    };
  }, [breakdowns]);

  const message = useMemo(
    () =>
      headers
        ? accountantMessage(
            merged,
            lines,
            t,
            total.goods,
            headers.map((h) => ({ reference: h.reference, net_egp: Number(h.net_egp) })),
            giftTotals(gifts),
          )
        : '',
    [headers, merged, lines, t, total.goods, gifts],
  );

  async function copy() {
    const result = await copyText(message, messageBox.current);
    setStatus(result);
    if (result === 'copied') setTimeout(() => setStatus('idle'), 2000);
  }

  const money = (value: number) => formatEGP(Number(value), locale);
  const references = (headers ?? []).map((h) => h.reference ?? '—').join(' + ');
  const days = (headers ?? []).map((h) => h.received_at).filter((day): day is string => Boolean(day)).sort();
  const span =
    days.length === 0
      ? null
      : days[0] === days[days.length - 1]
        ? formatDate(days[0]!, locale)
        : `${formatDate(days[0]!, locale)} – ${formatDate(days[days.length - 1]!, locale)}`;

  return (
    <div className="fixed inset-0 z-50 overflow-auto bg-white p-4 print:static print:overflow-visible print:p-0">
      <div className="mx-auto max-w-3xl space-y-5">
        <div className="no-print flex flex-wrap items-center gap-2">
          <Button variant="ghost" onClick={onClose} className="text-sm">
            ←
          </Button>
          <h1 className="text-lg font-extrabold">{t('settlements.combined.title')}</h1>
          <Button className="ms-auto" onClick={() => window.print()} disabled={!headers}>
            {t('settlements.print')}
          </Button>
        </div>

        {error ? <ErrorNote>{error}</ErrorNote> : null}
        {!headers && !error ? <Spinner label={t('app.loading')} /> : null}

        {headers ? (
          <>
            <header className="space-y-1 border-b-2 border-duch-ink pb-3">
              <p className="hidden text-lg font-extrabold print:block">{t('settlements.combined.title')}</p>
              <p className="tabular text-sm font-bold" dir="ltr">
                {references}
              </p>
              <p className="text-xs text-stone-500">
                {[span, t('settlements.combined.count', { count: headers.length }), t('settlements.lines', { count: lines.length })]
                  .filter(Boolean)
                  .join(' · ')}
              </p>
            </header>

            {/* The message, first: it is what gets sent. On screen it copies
                with one press; on paper it prints as written. */}
            <section className="space-y-2">
              <div className="flex flex-wrap items-center gap-2">
                <h2 className="text-sm font-bold">{t('settlements.forAccountant')}</h2>
                <Button className="no-print ms-auto" onClick={copy}>
                  {status === 'copied' ? t('settlements.copied') : t('settlements.copy')}
                </Button>
              </div>
              <textarea
                ref={messageBox}
                readOnly
                dir="auto"
                value={message}
                onFocus={(event) => event.currentTarget.select()}
                rows={Math.min(24, message.split('\n').length + 1)}
                className="no-print w-full resize-y rounded-lg border border-duch-line bg-stone-50 p-3 text-sm leading-relaxed"
              />
              <pre dir="auto" className="hidden whitespace-pre-wrap font-sans text-sm leading-relaxed print:block">
                {message}
              </pre>
              {status === 'selected' ? <p className="no-print text-xs text-amber-700">{t('settlements.copyManually')}</p> : null}
            </section>

            {/* Each statement and what it transferred, and all of them. */}
            <section className="space-y-2 break-inside-avoid">
              <h2 className="text-sm font-bold">{t('settlements.combined.statements')}</h2>
              <table className="w-full text-sm">
                <thead className="border-b border-duch-line text-xs text-stone-500">
                  <tr>
                    <th className="py-2 text-start font-semibold">{t('settlements.combined.reference')}</th>
                    <th className="py-2 text-start font-semibold">{t('settlements.combined.date')}</th>
                    <th className="py-2 text-end font-semibold">{t('settlements.collected')}</th>
                    <th className="py-2 text-end font-semibold">{t('settlements.fee')}</th>
                    <th className="py-2 text-end font-semibold">{t('settlements.net')}</th>
                  </tr>
                </thead>
                <tbody className="divide-y divide-duch-line">
                  {headers.map((h) => (
                    <tr key={h.id}>
                      <td className="py-2">
                        <span className="tabular font-semibold" dir="ltr">
                          {h.reference ?? '—'}
                        </span>
                        {h.status === 'draft' ? (
                          <span className="ms-2">
                            <Badge tone="warn">{t('settlements.draft')}</Badge>
                          </span>
                        ) : null}
                      </td>
                      <td className="py-2 text-xs text-stone-600">{h.received_at ? formatDate(h.received_at, locale) : '—'}</td>
                      <td className="tabular py-2 text-end">{money(h.collected_egp)}</td>
                      <td className="tabular py-2 text-end text-red-700">
                        {Number(h.fees_egp) > 0 ? `−${money(h.fees_egp)}` : '—'}
                      </td>
                      <td className="tabular py-2 text-end font-bold">{money(h.net_egp)}</td>
                    </tr>
                  ))}
                </tbody>
                <tfoot>
                  <tr className="border-t-2 border-duch-ink font-extrabold">
                    <td className="py-2" colSpan={2}>
                      {t('settlements.combined.total')}
                    </td>
                    <td className="tabular py-2 text-end">{money(sumMoney(headers.map((h) => Number(h.collected_egp))))}</td>
                    <td className="tabular py-2 text-end text-red-700">
                      −{money(sumMoney(headers.map((h) => Number(h.fees_egp))))}
                    </td>
                    <td className="tabular py-2 text-end">{money(sumMoney(headers.map((h) => Number(h.net_egp))))}</td>
                  </tr>
                </tfoot>
              </table>
            </section>

            {/* The products of all of them, and how they become the total. */}
            <section className="space-y-2 break-inside-avoid">
              <h2 className="text-sm font-bold">{t('settlements.products')}</h2>
              <table className="w-full text-sm">
                <thead className="border-b border-duch-line text-xs text-stone-500">
                  <tr>
                    <th className="py-2 text-start font-semibold">{t('settlements.product')}</th>
                    <th className="w-16 py-2 text-center font-semibold">{t('settlements.qty')}</th>
                    <th className="w-28 py-2 text-end font-semibold">{t('settlements.unitPrice')}</th>
                    <th className="w-28 py-2 text-end font-semibold">{t('settlements.lineTotal')}</th>
                  </tr>
                </thead>
                <tbody className="divide-y divide-duch-line">
                  {merged.map((p) => (
                    <tr key={`${p.title}:${p.unit_price_egp}`}>
                      <td className="py-2 font-semibold">
                        <bdi>{p.title}</bdi>
                      </td>
                      <td className="tabular py-2 text-center font-bold">{p.quantity}</td>
                      <td className="tabular py-2 text-end">{money(p.unit_price_egp)}</td>
                      <td className="tabular py-2 text-end font-semibold">{money(p.total_egp)}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
              <dl className="space-y-1 border-t border-duch-line pt-2 text-sm">
                <Total label={t('settlements.goodsTotal')} value={money(total.goods)} />
                {total.shipping !== 0 ? <Total label={t('settlements.shippingTotal')} value={money(total.shipping)} /> : null}
                {total.difference !== 0 ? (
                  <Total label={t('settlements.collectionDifference')} value={money(total.difference)} tone="text-amber-700" />
                ) : null}
                {total.fees !== 0 ? <Total label={t('settlements.courierCharges')} value={`−${money(total.fees)}`} tone="text-red-700" /> : null}
                <div className="tabular flex justify-between border-t-2 border-duch-ink pt-2 text-base font-extrabold">
                  <span>{t('settlements.netLine')}</span>
                  <span>{money(total.net)}</span>
                </div>
              </dl>
            </section>

            {/* Every statement's lines, under its own heading. */}
            {headers.map((h) => {
              const own = lines.filter((line) => line.settlement_id === h.id).sort(byOutcomeThenOrder);
              return (
                <section key={h.id} className="space-y-2">
                  <h2 className="flex flex-wrap items-baseline gap-2 border-b border-duch-line pb-1 text-sm font-bold">
                    <span className="tabular" dir="ltr">
                      {h.reference ?? '—'}
                    </span>
                    <span className="text-xs font-normal text-stone-500">
                      {[h.received_at ? formatDate(h.received_at, locale) : null, t('settlements.lines', { count: own.length })]
                        .filter(Boolean)
                        .join(' · ')}
                    </span>
                  </h2>
                  <table className="w-full text-xs [&_td]:pe-3 [&_td:last-child]:pe-0 [&_th]:pe-3 [&_th:last-child]:pe-0">
                    <thead className="text-stone-500">
                      <tr>
                        <th className="py-1 text-start font-semibold">{t('settlements.tracking')}</th>
                        <th className="py-1 text-start font-semibold">{t('settlements.order')}</th>
                        <th className="py-1 text-start font-semibold">{t('settlements.outcome')}</th>
                        <th className="py-1 text-end font-semibold">{t('settlements.collected')}</th>
                        <th className="py-1 text-end font-semibold">{t('settlements.fee')}</th>
                        <th className="py-1 text-end font-semibold">{t('settlements.net')}</th>
                      </tr>
                    </thead>
                    <tbody className="divide-y divide-stone-100">
                      {own.map((line) => (
                        <tr key={line.line_id} className="break-inside-avoid">
                          <td className="tabular py-1">
                            <bdi dir="ltr">{line.tracking_number ?? '—'}</bdi>
                          </td>
                          <td className="py-1">
                            <span className="tabular font-semibold">
                              {line.order_number ?? (line.outcome === 'adjustment' ? <bdi>{line.note ?? '—'}</bdi> : t('settlements.unmatched'))}
                            </span>
                            {line.outcome !== 'adjustment' && line.customer_name ? (
                              <bdi className="ms-1 text-stone-500">{line.customer_name}</bdi>
                            ) : null}
                          </td>
                          <td className="py-1">{t(`settlementOutcome.${line.outcome}`)}</td>
                          <td className="tabular py-1 text-end">{money(line.collected_egp)}</td>
                          <td className="tabular py-1 text-end text-red-700">
                            {Number(line.fee_egp) > 0 ? `−${money(line.fee_egp)}` : '—'}
                          </td>
                          <td className={cx('tabular py-1 text-end font-bold', Number(line.net_egp) < 0 && 'text-red-700')}>
                            {money(line.net_egp)}
                          </td>
                        </tr>
                      ))}
                    </tbody>
                    <tfoot>
                      <tr className="border-t border-duch-line font-bold">
                        <td className="py-1" colSpan={5}>
                          {t('settlements.totalNet')}
                        </td>
                        <td className="tabular py-1 text-end">{money(h.net_egp)}</td>
                      </tr>
                    </tfoot>
                  </table>
                </section>
              );
            })}
          </>
        ) : null}
      </div>
    </div>
  );
}

function Total({ label, value, tone }: { label: string; value: string; tone?: string }) {
  return (
    <div className="flex justify-between">
      <dt className="text-stone-600">{label}</dt>
      <dd className={cx('tabular font-semibold', tone)}>{value}</dd>
    </div>
  );
}
