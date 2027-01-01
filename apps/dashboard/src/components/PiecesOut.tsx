import { useEffect, useMemo, useState } from 'react';
import { Link } from 'react-router';
import { ChevronDown } from 'lucide-react';
import { cairoDatePlusDays, cairoStartOfDayISO, formatDate, formatEGP } from '@duch/shared';
import { supabase } from '../lib/supabase';
import { arabicError } from '../lib/errors';
import { PIECE_STATES, piecesByProduct, type PieceState, type StockOutRow } from '../lib/piecesOut';
import { sinceLabel, whereNow, type OrderRow } from '../pages/orders/model';
import { useLocale } from '../i18n';
import { Card, Code, EmptyState, ErrorNote, Input, ListSkeleton, StatusPill, cx, type StatusTone } from './ui';

/**
 * Every piece sold, by product: where it is and whether it is paid (the
 * owner, 2026-11-29). Orders not finished yet, and - on request - those
 * finished in the last 30 days, so a paid delivery can be checked too. And
 * the pieces taken out without an order that are due back - at the
 * factory, at a photoshoot - with whoever has them.
 */

const PAGE = 1000;

const STATE_TONE: Record<PieceState, StatusTone> = {
  here: 'wait',
  away: 'wait',
  road: 'road',
  customer: 'done',
  returning: 'back',
  back: 'closed',
};

async function readOrders(finished: boolean): Promise<OrderRow[]> {
  const rows: OrderRow[] = [];
  for (let from = 0; ; from += PAGE) {
    let query = supabase
      .from('v_order_list')
      .select('*')
      .neq('stage', 'cancelled')
      .eq('is_closed', finished)
      .order('created_at', { ascending: false })
      .range(from, from + PAGE - 1);
    if (finished) query = query.gte('created_at', cairoStartOfDayISO(cairoDatePlusDays(-29)));
    const { data, error } = await query;
    if (error) throw error;
    const batch = (data ?? []) as OrderRow[];
    rows.push(...batch);
    if (batch.length < PAGE) return rows;
  }
}

/** Why it went out, in words: the reason typed in, for "other". */
const outReason = (out: StockOutRow, t: (key: string) => string) =>
  out.reason === 'other' ? (out.reason_text ?? t('stockOut.reason.other')) : t(`stockOut.reason.${out.reason}`);

export function PiecesOut() {
  const { t, locale } = useLocale();
  const [open, setOpen] = useState<OrderRow[] | null>(null);
  // Out without an order and due back. Read only for whoever sees stock;
  // anyone else simply gets none.
  const [away, setAway] = useState<StockOutRow[]>([]);
  const [finished, setFinished] = useState<OrderRow[]>([]);
  const [withFinished, setWithFinished] = useState(false);
  const [search, setSearch] = useState('');
  const [expanded, setExpanded] = useState<string | null>(null);
  const [error, setError] = useState<string | null>(null);

  useEffect(() => {
    let cancelled = false;
    readOrders(false)
      .then((rows) => !cancelled && setOpen(rows))
      .catch((caught) => !cancelled && setError(arabicError(caught)));
    supabase
      .from('v_stock_outs')
      .select('id, reason, reason_text, taken_by, return_by, created_at, status, lines')
      .in('status', ['out', 'overdue'])
      .order('created_at', { ascending: true })
      .then(({ data }) => {
        if (!cancelled) setAway((data ?? []) as StockOutRow[]);
      });
    return () => {
      cancelled = true;
    };
  }, []);

  useEffect(() => {
    if (!withFinished || finished.length > 0) return;
    let cancelled = false;
    readOrders(true)
      .then((rows) => !cancelled && setFinished(rows))
      .catch((caught) => !cancelled && setError(arabicError(caught)));
    return () => {
      cancelled = true;
    };
  }, [withFinished, finished.length]);

  const term = search.trim().toLowerCase();
  const groups = useMemo(() => {
    const all = piecesByProduct([...(open ?? []), ...(withFinished ? finished : [])], away);
    if (!term) return all;
    // A product by its name or a SKU; or the products in one order or for one customer.
    return all
      .map((group) =>
        group.title.toLowerCase().includes(term)
          ? group
          : {
              ...group,
              pieces: group.pieces.filter((piece) =>
                [
                  piece.sku,
                  piece.order?.order_number,
                  piece.order?.customer_name,
                  piece.order?.customer_phone,
                  piece.stockOut?.taken_by,
                  piece.stockOut?.reason_text,
                ].some((text) => (text ?? '').toLowerCase().includes(term)),
              ),
            },
      )
      .filter((group) => group.pieces.length > 0);
  }, [open, finished, withFinished, away, term]);

  if (error) return <ErrorNote>{error}</ErrorNote>;
  if (!open) return <ListSkeleton label={t('app.loading')} />;

  return (
    <div className="space-y-3">
      <p className="text-xs text-stone-500">{t('pieces.help')}</p>
      <div className="flex flex-wrap items-center gap-3">
        <Input
          value={search}
          onChange={(event) => setSearch(event.target.value)}
          placeholder={t('pieces.search')}
          inputMode="search"
          autoComplete="off"
          className="min-w-0 flex-1"
        />
        <label className="flex min-h-11 items-center gap-2 text-sm font-semibold">
          <input
            type="checkbox"
            className="size-5 accent-duch-ink"
            checked={withFinished}
            onChange={(event) => setWithFinished(event.target.checked)}
          />
          {t('pieces.withFinished')}
        </label>
      </div>

      {groups.length === 0 ? (
        <EmptyState title={t('pieces.empty')} />
      ) : (
        <div className="space-y-2">
          {groups.map((group) => {
            const isOpen = expanded === group.title || Boolean(term);
            return (
              <Card key={group.title} className="p-0">
                <button
                  type="button"
                  onClick={() => setExpanded((current) => (current === group.title ? null : group.title))}
                  aria-expanded={isOpen}
                  className="flex w-full flex-wrap items-center gap-x-3 gap-y-2 px-4 py-3 text-start"
                >
                  <span className="min-w-0 flex-1">
                    <span className="block font-bold">
                      <bdi>{group.title}</bdi>
                    </span>
                    <span className="mt-1 flex flex-wrap gap-1.5">
                      {PIECE_STATES.filter((state) => group.counts[state] > 0).map((state) => (
                        <StatusPill key={state} tone={STATE_TONE[state]}>
                          {t(`pieces.state.${state}`)} {group.counts[state]}
                        </StatusPill>
                      ))}
                    </span>
                  </span>
                  <span className="flex shrink-0 flex-col items-end gap-0.5">
                    <span className="tabular text-sm font-extrabold">{t('analytics.pieces', { count: group.out })}</span>
                    {group.unpaidValue > 0 ? (
                      <span className="tabular text-xs font-semibold text-amber-700">
                        {t('pieces.unpaid', { amount: formatEGP(group.unpaidValue, locale) })}
                      </span>
                    ) : null}
                  </span>
                  <ChevronDown
                    className={cx('size-4 shrink-0 text-stone-400 transition-transform', isOpen && 'rotate-180')}
                    aria-hidden="true"
                  />
                </button>

                {isOpen ? (
                  <ul className="divide-y divide-duch-line border-t border-duch-line">
                    {group.pieces.map((piece) => {
                      if (piece.stockOut) {
                        const out = piece.stockOut;
                        const late = out.status === 'overdue';
                        return (
                          <li key={piece.key} className="flex flex-wrap items-center gap-x-3 gap-y-1 px-4 py-2 text-sm">
                            <span className="tabular w-8 shrink-0 text-center font-bold">×{piece.quantity}</span>
                            <span className="min-w-0 flex-1">
                              <span className="flex flex-wrap items-baseline gap-x-2">
                                {piece.variant ? <bdi className="font-semibold">{piece.variant}</bdi> : null}
                                <Code className="text-xs text-stone-500">{piece.sku}</Code>
                              </span>
                              <span className="flex flex-wrap items-baseline gap-x-2 text-xs text-stone-600">
                                <bdi className="font-semibold">{outReason(out, t)}</bdi>
                                {out.taken_by ? <bdi>{t('pieces.with', { name: out.taken_by })}</bdi> : null}
                              </span>
                            </span>
                            <span className="flex shrink-0 flex-wrap items-center justify-end gap-2 text-xs">
                              <StatusPill tone={late ? 'back' : 'wait'}>
                                {late ? t('stockOut.status.overdue') : t('pieces.state.away')}
                              </StatusPill>
                              <span className="text-stone-500">{sinceLabel(piece.since, t)}</span>
                              {out.return_by ? (
                                <span className={cx(late ? 'font-semibold text-red-700' : 'text-stone-500')}>
                                  {t('pieces.dueBack', { date: formatDate(out.return_by, locale) })}
                                </span>
                              ) : null}
                            </span>
                          </li>
                        );
                      }
                      const order = piece.order!;
                      const where = whereNow(order, t);
                      return (
                        <li key={piece.key} className="flex flex-wrap items-center gap-x-3 gap-y-1 px-4 py-2 text-sm">
                          <span className="tabular w-8 shrink-0 text-center font-bold">×{piece.quantity}</span>
                          <span className="min-w-0 flex-1">
                            <span className="flex flex-wrap items-baseline gap-x-2">
                              {piece.variant ? <bdi className="font-semibold">{piece.variant}</bdi> : null}
                              <Code className="text-xs text-stone-500">{piece.sku}</Code>
                            </span>
                            <span className="flex flex-wrap items-baseline gap-x-2 text-xs text-stone-600">
                              <Link
                                to={`/orders?q=${encodeURIComponent(order.order_number)}`}
                                className="font-semibold underline decoration-stone-300 underline-offset-2"
                              >
                                <Code>{order.order_number}</Code>
                              </Link>
                              <bdi>{order.customer_name ?? t('queue.walkIn')}</bdi>
                            </span>
                          </span>
                          <span className="flex shrink-0 flex-wrap items-center justify-end gap-2 text-xs">
                            {/* The piece's own place when part of the order came
                                back; the order's place otherwise. */}
                            {piece.state === 'returning' || piece.state === 'back' ? (
                              <StatusPill tone={STATE_TONE[piece.state]}>{t(`pieces.state.${piece.state}`)}</StatusPill>
                            ) : (
                              <StatusPill tone={where.tone} courier={where.courier}>{where.label}</StatusPill>
                            )}
                            <span className="text-stone-500">{sinceLabel(order.stage_since, t)}</span>
                            {piece.state === 'returning' || piece.state === 'back' ? null : piece.paid ? (
                              <span className="font-semibold text-emerald-700">{t('paymentStatus.paid')}</span>
                            ) : (
                              <span className="font-semibold text-amber-700">{t('paymentStatus.pending')}</span>
                            )}
                          </span>
                        </li>
                      );
                    })}
                  </ul>
                ) : null}
              </Card>
            );
          })}
        </div>
      )}
    </div>
  );
}
