import { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import { formatDate, formatEGP, sumMoney } from '@duch/shared';
import { supabase } from '../lib/supabase';
import { arabicError } from '../lib/errors';
import { accountantMessage } from '../lib/accountantMessage';
import { copyText } from '../lib/clipboard';
import {
  HANDOVER_SOURCES,
  handoverMessageInput,
  itemKey,
  ORDER_SOURCES,
  type HandoverDetails,
  type HandoverItem,
} from '../lib/handover';
import { useLocale } from '../i18n';
import { backMarker, productTitle, type ProductRow } from './AccountantSummary';
import { Badge, Button, Card, EmptyState, ErrorNote, Field, Input, Modal, Spinner, toast } from './ui';

/**
 * Handing the money over to the accountant (the owner, 2026-12-27).
 *
 * Everything that came in and is on no handover yet: confirmed courier
 * statements, shop sales, orders collected another way, shipping paid in
 * advance, and the refunds paid out of it. Ticked by default; closing keeps
 * the bulk, so nothing is handed over twice and what is left is still with
 * the owner. A closed handover opens the same way, read-only.
 */

interface HandoverRow {
  id: string;
  number: number;
  closed_at: string;
  note: string | null;
  total_egp: number;
  gift_fund_egp?: number | null;
  shipping_covered_egp?: number | null;
  closed_by_name: string | null;
  item_count: number;
  from_day: string | null;
  to_day: string | null;
}

const PAGE = 1000;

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

/** Ids a request can carry in its address without it growing too long. */
const chunks = (ids: string[], size = 80) => {
  const out: string[][] = [];
  for (let i = 0; i < ids.length; i += size) out.push(ids.slice(i, i + size));
  return out;
};

/** Also read by the Duch account page, for the open handover's gift share. */
export async function readDetails(items: HandoverItem[]): Promise<HandoverDetails> {
  const statementIds = items.filter((item) => item.source === 'courier_transfer').map((item) => item.ref_id);
  const orderIds = [
    ...new Set(items.filter((item) => ORDER_SOURCES.includes(item.source) && item.order_id).map((item) => item.order_id as string)),
  ];
  const refundIds = items.filter((item) => item.source === 'refund').map((item) => item.ref_id);

  const inChunks = async <T,>(view: string, column: string, ids: string[]): Promise<T[]> => {
    const parts = await Promise.all(
      chunks(ids).map((part) => readAll<T>((a, b) => supabase.from(view).select('*').in(column, part).order(column).range(a, b))),
    );
    return parts.flat();
  };

  const [headers, breakdowns, lines, statementProducts, orderProducts, refundProducts, orderGifts] = await Promise.all([
    inChunks<{ id: string; reference: string | null; net_egp: number }>('v_settlements', 'id', statementIds),
    inChunks<{ settlement_id: string; goods_egp: number }>('v_settlement_breakdown', 'settlement_id', statementIds),
    inChunks<HandoverDetails['lines'][number]>('v_settlement_statement', 'settlement_id', statementIds),
    inChunks<HandoverDetails['statementProducts'][number] & ProductRow>('v_settlement_products', 'settlement_id', statementIds),
    inChunks<HandoverDetails['orderProducts'][number] & ProductRow>('v_order_products', 'order_id', orderIds),
    inChunks<HandoverDetails['refundProducts'][number] & ProductRow>('v_return_refund_products', 'return_id', refundIds),
    inChunks<NonNullable<HandoverDetails['orderGifts']>[number]>('v_offer_gifts', 'order_id', orderIds),
  ]);

  // Parcels whose shipping the customer paid in advance: the advance is put on
  // their line, and the parcel's number beside the products it carried.
  const lineOrders = [...new Set(lines.filter((line) => line.outcome === 'delivered' && line.order_id).map((line) => line.order_id as string))];
  const prepaidOrders = (
    await Promise.all(
      chunks(lineOrders).map((part) =>
        readAll<{ id: string; shipping_prepaid_egp: number; shipping_egp: number }>((a, b) =>
          supabase.from('orders').select('id, shipping_prepaid_egp, shipping_egp').in('id', part).gt('shipping_prepaid_egp', 0).order('id').range(a, b),
        ),
      ),
    )
  ).flat();
  if (prepaidOrders.length > 0) {
    const prepaidOf = new Map(prepaidOrders.map((row) => [row.id, Math.min(Number(row.shipping_prepaid_egp), Number(row.shipping_egp))]));
    const pieces = await inChunks<{ order_id: string; title: string }>('order_line_items', 'order_id', [...prepaidOf.keys()]);
    for (const line of lines) {
      const prepaid = line.outcome === 'delivered' && line.order_id ? prepaidOf.get(line.order_id) : undefined;
      if (!prepaid) continue;
      line.shipping_prepaid_egp = prepaid;
      if (!line.tracking_number) continue;
      const titles = new Set(pieces.filter((piece) => piece.order_id === line.order_id).map((piece) => piece.title));
      for (const title of titles) {
        const row = statementProducts.find(
          (product) => product.settlement_id === line.settlement_id && product.title === title && !product.exchanged_back && !product.refunded_back,
        );
        if (row) row.prepaid_parcels = [...(row.prepaid_parcels ?? []), line.tracking_number];
      }
    }
  }

  const goodsOf = new Map(breakdowns.map((row) => [row.settlement_id, Number(row.goods_egp)]));
  return {
    statements: headers.map((row) => ({
      id: row.id,
      reference: row.reference,
      net_egp: Number(row.net_egp),
      goods_egp: goodsOf.get(row.id) ?? 0,
    })),
    lines,
    statementProducts,
    orderProducts,
    refundProducts,
    orderGifts,
  };
}

export function Handover({ onClose }: { onClose: () => void }) {
  const { t, locale } = useLocale();
  const [open, setOpen] = useState<HandoverItem[] | null>(null);
  const [past, setPast] = useState<HandoverRow[]>([]);
  // A closed handover being read, and its rows; null is the open one.
  const [viewing, setViewing] = useState<HandoverRow | null>(null);
  const [viewed, setViewed] = useState<HandoverItem[]>([]);
  const [unticked, setUnticked] = useState<Set<string>>(new Set());
  const [details, setDetails] = useState<HandoverDetails | null>(null);
  const [closing, setClosing] = useState(false);
  const [deleting, setDeleting] = useState(false);
  const [note, setNote] = useState('');
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [status, setStatus] = useState<'idle' | 'copied' | 'selected'>('idle');
  const messageBox = useRef<HTMLTextAreaElement>(null);

  const load = useCallback(async () => {
    try {
      const [rows, handovers] = await Promise.all([
        readAll<HandoverItem>((a, b) =>
          supabase.from('v_handover_open').select('*').order('received_on').order('ref_id').range(a, b),
        ),
        supabase.from('v_handovers').select('*').order('number', { ascending: false }).limit(50),
      ]);
      setOpen(rows);
      setPast((handovers.data ?? []) as HandoverRow[]);
    } catch (caught) {
      setError(arabicError(caught as { message?: string; code?: string }));
    }
  }, []);

  useEffect(() => {
    void load();
  }, [load]);

  const items = viewing ? viewed : open;

  // The pieces and statement lines behind every row, read once; ticking only filters them.
  useEffect(() => {
    if (!items) return;
    let cancelled = false;
    setDetails(null);
    readDetails(items)
      .then((read) => {
        if (!cancelled) setDetails(read);
      })
      .catch((caught: { message?: string; code?: string }) => {
        if (!cancelled) setError(arabicError(caught));
      });
    return () => {
      cancelled = true;
    };
  }, [items]);

  const picked = useMemo(
    () => (items ?? []).filter((item) => viewing || !unticked.has(itemKey(item))),
    [items, unticked, viewing],
  );

  const sourceLabel = useCallback(
    (key: string) =>
      key === 'shippingWith' || key === 'refundNoPiece' ? t(`handover.${key}`) : t(`handover.source.${key}`),
    [t],
  );

  // The message names a product as the page does: its batch, and whether it was a gift.
  const named = useMemo(() => {
    if (!details) return null;
    const withTitle = <T extends ProductRow>(row: T): T => ({ ...row, title: productTitle(row, t) });
    return {
      ...details,
      statementProducts: (details.statementProducts as (ProductRow & { settlement_id: string })[]).map(withTitle),
      orderProducts: (details.orderProducts as (ProductRow & { order_id: string })[]).map(withTitle),
      refundProducts: (details.refundProducts as (ProductRow & { return_id: string })[]).map(withTitle),
    } as HandoverDetails;
  }, [details, t]);

  const input = useMemo(
    () => (named ? handoverMessageInput(picked, named, sourceLabel) : null),
    [named, picked, sourceLabel],
  );

  // One row per product and what it is: sold, back in an exchange, or refunded.
  const products = useMemo(() => {
    if (!details) return [];
    const statementIds = new Set(picked.filter((item) => item.source === 'courier_transfer').map((item) => item.ref_id));
    const orderIds = new Set(picked.filter((item) => ORDER_SOURCES.includes(item.source)).map((item) => item.order_id));
    const refundIds = new Set(picked.filter((item) => item.source === 'refund').map((item) => item.ref_id));
    const all: ProductRow[] = [
      ...(details.statementProducts as (ProductRow & { settlement_id: string })[]).filter(
        (row) => statementIds.has(row.settlement_id) && !row.refunded_back,
      ),
      ...(details.orderProducts as (ProductRow & { order_id: string; list_total_egp?: number | null })[])
        .filter((row) => orderIds.has(row.order_id))
        .map((row) => ({ ...row, total_egp: Number(row.list_total_egp ?? row.total_egp) })),
      ...(details.refundProducts as (ProductRow & { return_id: string })[])
        .filter((row) => refundIds.has(row.return_id))
        .map((row) => ({ ...row, refunded_back: true })),
    ];
    const rows = new Map<string, ProductRow>();
    for (const p of all) {
      const title = productTitle(p, t);
      const key = `${title}\u0000${p.exchanged_back ? 1 : 0}${p.refunded_back ? 1 : 0}`;
      const row = rows.get(key) ?? {
        title,
        unit_price_egp: Number(p.unit_price_egp),
        quantity: 0,
        total_egp: 0,
        exchanged_back: Boolean(p.exchanged_back),
        refunded_back: Boolean(p.refunded_back),
        prepaid_parcels: [],
      };
      for (const parcel of p.prepaid_parcels ?? []) if (!row.prepaid_parcels?.includes(parcel)) row.prepaid_parcels?.push(parcel);
      row.quantity += Number(p.quantity);
      row.total_egp = sumMoney([row.total_egp, Number(p.total_egp)]);
      rows.set(key, row);
    }
    return [...rows.values()].sort((a, b) => b.total_egp - a.total_egp);
  }, [details, picked, t]);

  const message = useMemo(
    () =>
      input
        ? accountantMessage(input.products, input.lines, t, input.goods, input.statements, {
            net: t('handover.moneyIn'),
            afterRefunds: t('handover.toHandOver'),
            funded: true,
            extraGifts: input.extraGifts,
          })
        : '',
    [input, t],
  );

  async function openPast(row: HandoverRow) {
    setError(null);
    try {
      const rows = await readAll<HandoverItem>((a, b) =>
        supabase.from('handover_items').select('*').eq('handover_id', row.id).order('received_on').order('ref_id').range(a, b),
      );
      setViewed(rows);
      setViewing(row);
    } catch (caught) {
      setError(arabicError(caught as { message?: string; code?: string }));
    }
  }

  async function close() {
    setBusy(true);
    setError(null);
    const { error: rpcError } = await supabase.rpc('close_handover', {
      p_items: picked.map((item) => ({ source: item.source, ref_id: item.ref_id })),
      p_note: note,
      p_gift_fund_egp: input?.giftFund ?? 0,
      p_shipping_covered_egp: input?.shippingCovered ?? 0,
    });
    setBusy(false);
    if (rpcError) {
      setError(rpcError.hint === 'handover_changed' ? t('handover.changed') : arabicError(rpcError));
      setClosing(false);
      void load();
      return;
    }
    toast(t('handover.closed'));
    setClosing(false);
    setNote('');
    setUnticked(new Set());
    void load();
  }

  async function remove() {
    if (!viewing) return;
    setBusy(true);
    setError(null);
    const { error: rpcError } = await supabase.rpc('delete_handover', { p_handover_id: viewing.id });
    setBusy(false);
    setDeleting(false);
    if (rpcError) {
      setError(arabicError(rpcError));
      return;
    }
    toast(t('handover.deleted'));
    setViewing(null);
    void load();
  }

  async function copy() {
    const result = await copyText(message, messageBox.current);
    setStatus(result);
    if (result === 'copied') setTimeout(() => setStatus('idle'), 2000);
  }

  function toggle(item: HandoverItem) {
    setUnticked((current) => {
      const next = new Set(current);
      const key = itemKey(item);
      if (next.has(key)) next.delete(key);
      else next.add(key);
      return next;
    });
  }

  if (!items) return error ? <ErrorNote>{error}</ErrorNote> : <Spinner label={t('app.loading')} />;

  const total = sumMoney(picked.map((item) => Number(item.amount_egp)));
  const refunds = -sumMoney(picked.filter((item) => item.source === 'refund').map((item) => Number(item.amount_egp)));

  return (
    <div className="space-y-4">
      <div className="no-print flex flex-wrap items-center gap-3">
        <Button variant="ghost" className="text-sm" onClick={viewing ? () => setViewing(null) : onClose}>
          ←
        </Button>
        <h1 className="flex-1 text-lg font-extrabold">
          {viewing ? t('handover.titleClosed', { number: viewing.number }) : t('handover.title')}
        </h1>
        <Badge tone={viewing ? 'good' : 'warn'}>{viewing ? t('handover.closedBadge') : t('handover.openBadge')}</Badge>
      </div>

      <p className="hidden text-sm font-bold print:block">
        {viewing
          ? `${t('handover.titleClosed', { number: viewing.number })} · ${formatDate(viewing.closed_at, locale)}`
          : t('handover.title')}
      </p>

      {viewing ? (
        <p className="text-xs text-stone-500">
          {[formatDate(viewing.closed_at, locale), viewing.closed_by_name, viewing.note].filter(Boolean).join(' · ')}
        </p>
      ) : (
        <p className="no-print text-xs text-stone-500">{t('handover.help')}</p>
      )}

      {error ? <ErrorNote>{error}</ErrorNote> : null}

      <div className="grid grid-cols-2 gap-3 sm:grid-cols-5">
        {[
          [t('handover.cashIn'), total + refunds],
          [t('settlements.refundsPaid'), -refunds],
          [t('handover.giftFund'), input?.giftFund ?? 0],
          [t('handover.shippingCovered'), input?.shippingCovered ?? 0],
          [t('handover.toHandOver'), total + (input?.giftFund ?? 0) + (input?.shippingCovered ?? 0)],
        ].map(([label, value]) => (
          <Card key={String(label)} className="space-y-1">
            <p className="text-xs text-stone-500">{label}</p>
            <p className="tabular text-lg font-extrabold">{formatEGP(Number(value), locale)}</p>
          </Card>
        ))}
      </div>

      {items.length === 0 ? <EmptyState title={t('handover.nothing')} /> : null}

      {HANDOVER_SOURCES.map((source) => {
        const rows = items.filter((item) => item.source === source);
        if (rows.length === 0) return null;
        const sum = sumMoney(rows.filter((row) => picked.includes(row)).map((row) => Number(row.amount_egp)));
        return (
          <Card key={source} className="space-y-2">
            <div className="flex items-center gap-2">
              <h3 className="flex-1 text-xs font-bold text-stone-500">{t(`handover.source.${source}`)}</h3>
              <span className="tabular text-sm font-bold">{formatEGP(sum, locale)}</span>
            </div>
            <ul className="divide-y divide-duch-line">
              {rows.map((row) => (
                <li key={itemKey(row)} className="flex items-center gap-3 py-2 text-sm">
                  {viewing ? null : (
                    <input
                      type="checkbox"
                      className="no-print size-5"
                      checked={!unticked.has(itemKey(row))}
                      onChange={() => toggle(row)}
                      aria-label={t('handover.include', { label: row.label ?? '—' })}
                    />
                  )}
                  <span className="min-w-0 flex-1">
                    <span className="tabular block font-semibold">{row.label ?? '—'}</span>
                    <span className="block text-xs text-stone-500">
                      <bdi>{[row.customer_name, formatDate(row.received_on, locale)].filter(Boolean).join(' · ')}</bdi>
                    </span>
                  </span>
                  <span className="tabular font-semibold">{formatEGP(Number(row.amount_egp), locale)}</span>
                </li>
              ))}
            </ul>
          </Card>
        );
      })}

      {picked.length > 0 ? (
        <Card className="space-y-3">
          <h3 className="text-xs font-bold text-stone-500">{t('handover.products')}</h3>
          {!details ? (
            <Spinner label={t('app.loading')} />
          ) : (
            <div className="overflow-x-auto">
              <table className="w-full min-w-[22rem] text-sm">
                <tbody className="divide-y divide-duch-line">
                  {products.map((p) => (
                    <tr key={`${p.title}:${p.exchanged_back ? 1 : 0}${p.refunded_back ? 1 : 0}`}>
                      <td className="py-2 font-semibold">
                        <bdi>{backMarker(p, t) ? `${p.title} · ${backMarker(p, t)}` : p.title}</bdi>
                        {p.prepaid_parcels?.length ? (
                          <span className="block text-xs font-normal text-stone-500">
                            {t('settlements.prepaidParcel')} <bdi className="tabular">{p.prepaid_parcels.join(', ')}</bdi>
                          </span>
                        ) : null}
                      </td>
                      <td className="tabular w-16 py-2 text-center font-bold">{p.quantity}</td>
                      <td className="tabular w-28 py-2 text-end font-semibold">{formatEGP(Number(p.total_egp), locale)}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}

          {details ? (
            <section className="no-print border-t border-duch-line pt-3">
              <textarea
                ref={messageBox}
                readOnly
                dir="auto"
                value={message}
                onFocus={(event) => event.currentTarget.select()}
                rows={Math.min(18, message.split('\n').length + 1)}
                className="w-full resize-y rounded-lg border border-duch-line bg-stone-50 p-3 text-xs leading-relaxed"
              />
              {status === 'selected' ? <p className="mt-1 text-xs text-amber-700">{t('settlements.copyManually')}</p> : null}
            </section>
          ) : null}

          <div className="no-print flex flex-wrap gap-2">
            {viewing ? null : (
              <Button disabled={!input || busy} onClick={() => setClosing(true)}>
                {t('handover.close')}
              </Button>
            )}
            <Button variant="secondary" disabled={!details} onClick={() => void copy()}>
              {status === 'copied' ? t('handover.copied') : t('handover.copy')}
            </Button>
            <Button variant="secondary" onClick={() => window.print()}>
              {t('handover.print')}
            </Button>
            {viewing ? (
              <Button variant="secondary" className="ms-auto" disabled={busy} onClick={() => setDeleting(true)}>
                {t('handover.delete')}
              </Button>
            ) : null}
          </div>
        </Card>
      ) : null}

      {!viewing && past.length > 0 ? (
        <Card className="no-print space-y-2">
          <h3 className="text-xs font-bold text-stone-500">{t('handover.past')}</h3>
          <ul className="divide-y divide-duch-line">
            {past.map((row) => (
              <li key={row.id}>
                <button
                  type="button"
                  className="flex w-full items-center gap-3 py-2 text-start text-sm hover:bg-stone-50"
                  onClick={() => void openPast(row)}
                >
                  <span className="min-w-0 flex-1">
                    <span className="block font-semibold">{t('handover.titleClosed', { number: row.number })}</span>
                    <span className="block text-xs text-stone-500">
                      {[formatDate(row.closed_at, locale), t('handover.rows', { count: row.item_count }), row.note]
                        .filter(Boolean)
                        .join(' · ')}
                    </span>
                  </span>
                  <span className="tabular font-bold">
                    {formatEGP(
                      Number(row.total_egp) + Number(row.gift_fund_egp ?? 0) + Number(row.shipping_covered_egp ?? 0),
                      locale,
                    )}
                  </span>
                </button>
              </li>
            ))}
          </ul>
        </Card>
      ) : null}

      <Modal open={closing} title={t('handover.closeTitle')} onClose={() => setClosing(false)}>
        <div className="space-y-3">
          <p className="rounded-lg bg-stone-50 px-3 py-2 text-xs text-stone-600">
            {t('handover.closeHelp', {
              count: picked.length,
              amount: formatEGP(total + (input?.giftFund ?? 0) + (input?.shippingCovered ?? 0), locale),
            })}
          </p>
          <Field label={t('queue.note')}>
            <Input value={note} onChange={(event) => setNote(event.target.value)} />
          </Field>
          <div className="flex gap-2">
            <Button disabled={busy} onClick={() => void close()}>
              {busy ? t('app.loading') : t('handover.close')}
            </Button>
            <Button variant="secondary" disabled={busy} onClick={() => setClosing(false)}>
              {t('app.cancel')}
            </Button>
          </div>
        </div>
      </Modal>

      <Modal open={deleting} title={t('handover.deleteTitle')} onClose={() => setDeleting(false)}>
        <div className="space-y-3">
          <p className="rounded-lg bg-stone-50 px-3 py-2 text-xs text-stone-600">{t('handover.deleteHelp')}</p>
          <div className="flex gap-2">
            <Button disabled={busy} onClick={() => void remove()}>
              {busy ? t('app.loading') : t('handover.delete')}
            </Button>
            <Button variant="secondary" disabled={busy} onClick={() => setDeleting(false)}>
              {t('app.cancel')}
            </Button>
          </div>
        </div>
      </Modal>
    </div>
  );
}
