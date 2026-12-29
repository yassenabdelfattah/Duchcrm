import { useEffect, useMemo, useState } from 'react';
import { cairoDate, formatDate, formatEGP } from '@duch/shared';
import { supabase } from '../lib/supabase';
import { arabicError } from '../lib/errors';
import { addLine, batchMoney, paidShare, readLedger, type MoneyBatch, type MoneyLine, type MoneyReturn, type MoneySale, type MoneyVariant } from '../lib/batchMoney';
import { useLocale } from '../i18n';
import { ErrorNote, ListSkeleton, Modal, cx } from './ui';

/**
 * What a batch made us: the money we have, the pieces still moving and the
 * money still to come for them, and the pieces on the shelf. By colour and
 * size. Nothing else (the owner, 2026-12-20).
 */

export interface MoneyProduct {
  id: string;
  title: string;
  variants: MoneyVariant[];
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

async function inChunks<T>(ids: string[], read: (chunk: string[]) => PromiseLike<{ data: unknown; error: unknown }>): Promise<T[]> {
  const rows: T[] = [];
  for (let i = 0; i < ids.length; i += 200) {
    const { data, error } = await read(ids.slice(i, i + 200));
    if (error) throw error;
    rows.push(...((data ?? []) as T[]));
  }
  return rows;
}

type OrderMoney = { id: string; shopify_order_id: string | number | null; payment_status: string; exchange_for_order_id: string | null; discount_egp: number; total_egp: number };

async function load(products: MoneyProduct[]): Promise<MoneyBatch[]> {
  const productIds = products.map((product) => product.id);
  const variants = products.flatMap((product) => product.variants);
  const variantIds = variants.map((v) => v.variant_id);

  const [received, lines, returned] = await Promise.all([
    // The whole ledger: what came from the factory, and when each piece left the shelf.
    fetchAll<{ variant_id: string; quantity_delta: number; reason: string; reference_type: string | null; reference_id: string | null; note: string | null; created_at: string }>((a, b) =>
      supabase
        .from('stock_movements')
        .select('variant_id, quantity_delta, reason, reference_type, reference_id, note, created_at')
        .in('variant_id', variantIds)
        .order('created_at')
        .order('id')
        .range(a, b),
    ),
    fetchAll<{ order_id: string; variant_id: string | null; quantity: number; net_egp: number; placed_on: string }>((a, b) =>
      supabase
        .from('v_report_lines')
        .select('order_id, variant_id, quantity, net_egp, placed_on')
        .in('product_id', productIds)
        .order('line_id')
        .range(a, b),
    ),
    fetchAll<{ return_id: string; order_id: string; variant_id: string | null; quantity: number; returned_on: string }>((a, b) =>
      supabase
        .from('v_report_returns')
        .select('return_id, order_id, variant_id, quantity, returned_on')
        .in('product_id', productIds)
        .order('return_line_id')
        .range(a, b),
    ),
  ]);

  // Each order's money, and for a replacement the order it replaced.
  const orderIds = [...new Set(lines.map((line) => line.order_id))];
  const orders = new Map<string, OrderMoney>();
  const readOrders = (ids: string[]) =>
    inChunks<OrderMoney>(ids, (chunk) =>
      supabase.from('orders').select('id, shopify_order_id, payment_status, exchange_for_order_id, discount_egp, total_egp').in('id', chunk),
    );
  for (const order of await readOrders(orderIds)) orders.set(order.id, order);
  const originals = [...new Set([...orders.values()].map((o) => o.exchange_for_order_id).filter((id): id is string => !!id && !orders.has(id)))];
  for (const order of await readOrders(originals)) orders.set(order.id, order);

  // Which returns are back on the shelf.
  const returnIds = [...new Set(returned.map((r) => r.return_id))];
  const checkedIn = new Set(
    (await inChunks<{ id: string; received_at: string | null }>(returnIds, (chunk) => supabase.from('returns').select('id, received_at').in('id', chunk)))
      .filter((r) => r.received_at)
      .map((r) => r.id),
  );

  const sales: MoneySale[] = lines.map((line) => {
    const order = orders.get(line.order_id);
    return {
      ...line,
      net_egp: Number(line.net_egp),
      paidShare: order ? paidShare(order, order.exchange_for_order_id ? orders.get(order.exchange_for_order_id) : undefined) : 0,
    };
  });
  const returns: MoneyReturn[] = returned.map((r) => ({ ...r, received: checkedIn.has(r.return_id) }));

  // The ledger names an order by its id, or by its Shopify id.
  const orderOf = new Map<string, string>();
  for (const order of orders.values()) {
    orderOf.set(order.id, order.id);
    if (order.shopify_order_id != null) orderOf.set(String(order.shopify_order_id), order.id);
  }
  const ledger = readLedger(
    received.map((m) => ({ ...m, at: m.created_at, on: cairoDate(m.created_at) })),
    sales,
    (reference) => orderOf.get(reference),
  );

  // The days batches start, as the owner says. Unread, the batches are worked out from the gaps as before.
  const told = await supabase.from('factory_batches').select('starts_on').order('starts_on');
  const batchStarts = told.error ? undefined : ((told.data ?? []) as { starts_on: string }[]).map((row) => row.starts_on);

  return batchMoney({
    variants,
    receipts: received
      .filter((m) => m.reason === 'production_in')
      .map((m) => ({ variant_id: m.variant_id, on: cairoDate(m.created_at), quantity: m.quantity_delta })),
    sales: ledger.sales,
    returns,
    others: ledger.others,
    batchStarts,
  });
}

export function BatchMoneyDialog({ products, onClose }: { products: MoneyProduct[]; onClose: () => void }) {
  const { t, locale } = useLocale();
  const [batches, setBatches] = useState<MoneyBatch[] | null>(null);
  const [picked, setPicked] = useState(1);
  const [error, setError] = useState<string | null>(null);

  useEffect(() => {
    let cancelled = false;
    load(products)
      .then((rows) => {
        if (!cancelled) setBatches(rows);
      })
      .catch((failed) => {
        if (!cancelled) setError(arabicError(failed));
      });
    return () => {
      cancelled = true;
    };
  }, [products]);

  const batch = batches?.find((row) => row.number === picked) ?? batches?.[0] ?? null;
  const money = (value: number) => formatEGP(value, locale);
  const when = (row: { from: string; to: string }) =>
    row.from === row.to ? formatDate(row.from, locale) : `${formatDate(row.from, locale)} – ${formatDate(row.to, locale)}`;

  // Sizes in the order they are on the stock page, colour by colour.
  const groups = useMemo(() => {
    if (!batch) return [];
    return products
      .map((product) => {
        const lines = product.variants
          .map((v) => batch.lines.find((line) => line.variant_id === v.variant_id))
          .filter((line): line is MoneyLine => !!line);
        return { title: product.title, lines, totals: lines.reduce<MoneyBatch['totals']>((sum, line) => addLine(sum, line), { ...EMPTY }) };
      })
      .filter((group) => group.lines.length > 0);
  }, [batch, products]);

  const title = products.length === 1 ? (products[0]?.title ?? '') : products.map((p) => p.title).join('، ');

  return (
    <Modal open wide title={t('batchMoney.title', { name: title })} onClose={onClose}>
      <div className="space-y-4">
        {error ? <ErrorNote>{error}</ErrorNote> : null}
        {!batches ? (
          error ? null : <ListSkeleton label={t('app.loading')} />
        ) : !batch ? (
          <p className="text-sm text-stone-500">{t('batchMoney.none')}</p>
        ) : (
          <>
            {/* Which batch. */}
            <div className="flex flex-wrap gap-1.5">
              {batches.map((row) => (
                <button
                  key={row.number}
                  type="button"
                  onClick={() => setPicked(row.number)}
                  className={cx(
                    'min-h-9 rounded-lg border px-3 text-sm font-semibold',
                    row.number === batch.number ? 'border-duch-ink bg-duch-ink text-white' : 'border-duch-line bg-white text-stone-700',
                  )}
                >
                  <bdi>{when(row)}</bdi> · {t('batchMoney.pieces', { count: row.totals.made })}
                </button>
              ))}
            </div>

            {/* The three numbers. */}
            <div className="grid gap-2 sm:grid-cols-3">
              <Big
                tone="good"
                label={t('batchMoney.received')}
                value={money(batch.totals.received)}
                hint={t('batchMoney.paidPieces', { count: batch.totals.paid })}
              />
              <Big
                label={t('batchMoney.moving')}
                value={t('batchMoney.pieces', { count: batch.totals.moving + batch.totals.comingBack })}
                hint={t('batchMoney.toCome', { money: money(batch.totals.toCome) })}
              />
              <Big label={t('batchMoney.stock')} value={t('batchMoney.pieces', { count: batch.totals.stock })} hint={money(batch.totals.stockValue)} />
            </div>

            {/* By colour and size. */}
            <div className="overflow-x-auto rounded-lg border border-duch-line">
              <table className="tabular w-full text-sm">
                <thead className="bg-stone-50 text-xs text-stone-500">
                  <tr>
                    <th className="px-3 py-2 text-start font-semibold">{t('batchMoney.size')}</th>
                    <th className="px-3 py-2 text-end font-semibold">{t('batchMoney.made')}</th>
                    <th className="px-3 py-2 text-end font-semibold">{t('batchMoney.paid')}</th>
                    <th className="px-3 py-2 text-end font-semibold">{t('batchMoney.moving')}</th>
                    <th className="px-3 py-2 text-end font-semibold">{t('batchMoney.stock')}</th>
                  </tr>
                </thead>
                {groups.map((group) => (
                  <tbody key={group.title} className="divide-y divide-duch-line border-t border-duch-line">
                    {groups.length > 1 ? (
                      <tr className="bg-stone-50/60">
                        <td colSpan={5} className="px-3 pb-1 pt-2 text-xs font-bold text-stone-700">
                          <bdi>{group.title}</bdi>
                        </td>
                      </tr>
                    ) : null}
                    {group.lines.map((line) => (
                      <Row key={line.variant_id} label={line.size} line={line} />
                    ))}
                    {groups.length > 1 ? <Row label={t('batchMoney.colourTotal')} line={group.totals} strong /> : null}
                  </tbody>
                ))}
                <tfoot className="border-t-2 border-duch-ink bg-stone-50">
                  <Row label={t('batchMoney.total')} line={batch.totals} strong />
                </tfoot>
              </table>
            </div>

            <Rest totals={batch.totals} />
          </>
        )}
      </div>
    </Modal>
  );
}

const EMPTY: MoneyBatch['totals'] = { made: 0, paid: 0, received: 0, moving: 0, toCome: 0, comingBack: 0, stock: 0, stockValue: 0 };

function Row({ label, line, strong }: { label: string; line: MoneyBatch['totals']; strong?: boolean }) {
  const { locale } = useLocale();
  const money = (value: number) => formatEGP(value, locale);
  const moving = line.moving + line.comingBack;
  return (
    <tr className={cx(strong && 'font-extrabold')}>
      <td className={cx('px-3 py-2', strong ? 'font-extrabold' : 'font-bold')}>
        <bdi>{label}</bdi>
      </td>
      <td className="px-3 py-2 text-end">{line.made}</td>
      <td className="px-3 py-1.5 text-end">
        <span className={cx('block', line.paid > 0 ? 'text-emerald-700' : 'text-stone-400')}>{line.paid}</span>
        {line.received > 0 ? <span className="block whitespace-nowrap text-[11px] font-semibold text-emerald-700">{money(line.received)}</span> : null}
      </td>
      <td className="px-3 py-1.5 text-end">
        <span className={cx('block', moving > 0 ? '' : 'text-stone-400')}>{moving}</span>
        {line.toCome > 0 ? <span className="block whitespace-nowrap text-[11px] font-normal text-stone-500">{money(line.toCome)}</span> : null}
      </td>
      <td className="px-3 py-1.5 text-end">
        <span className={cx('block', line.stock > 0 ? '' : 'text-stone-400')}>{line.stock}</span>
        {line.stock > 0 ? <span className="block whitespace-nowrap text-[11px] font-normal text-stone-500">{money(line.stockValue)}</span> : null}
      </td>
    </tr>
  );
}

function Big({ label, value, hint, tone }: { label: string; value: string; hint: string; tone?: 'good' }) {
  return (
    <div className={cx('rounded-xl p-4', tone === 'good' ? 'bg-emerald-50' : 'bg-stone-50')}>
      <p className="text-xs font-semibold text-stone-500">{label}</p>
      <p className={cx('tabular text-2xl font-extrabold', tone === 'good' && 'text-emerald-800')}>{value}</p>
      <p className="text-xs text-stone-500">{hint}</p>
    </div>
  );
}

/** Pieces of the batch not in the three columns, in one line. */
function Rest({ totals }: { totals: MoneyBatch['totals'] }) {
  const { t } = useLocale();
  const counted = totals.paid + totals.moving + totals.comingBack + totals.stock;
  const rest = totals.made - counted;
  return (
    <p className="text-xs text-stone-500">
      {rest === 0
        ? t('batchMoney.allCounted', { made: totals.made })
        : t(rest > 0 ? 'batchMoney.restLess' : 'batchMoney.restMore', { made: totals.made, counted, count: Math.abs(rest) })}{' '}
      {t('batchMoney.how')}
    </p>
  );
}
