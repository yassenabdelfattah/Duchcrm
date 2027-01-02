import { useMemo, useRef, useState } from 'react';
import { formatDate, formatEGP, sumMoney } from '@duch/shared';
import { useLocale } from '../i18n';
import { accountantMessage } from '../lib/accountantMessage';
import { copyText } from '../lib/clipboard';
import { Button, Card, EmptyState } from './ui';

export interface StatementLine {
  note: string | null;
  line_id: string;
  tracking_number: string | null;
  outcome: string;
  collected_egp: number;
  fee_egp: number;
  net_egp: number;
  order_number: string | null;
  customer_name: string | null;
  governorate: string | null;
  items: string | null;
  order_id: string | null;
  /** Where what Accurate wrote and what the CRM knows disagree; null when they agree. */
  mismatch: 'not_back' | 'crm_delivered' | 'crm_returned' | 'crm_not_delivered' | null;
  /** Shipping the customer paid at the door; null on lines entered before 2026-10-27. */
  customer_shipping_egp: number | null;
  /** That shipping less what Accurate charged for it, on a delivery. */
  shipping_gain_egp: number | null;
  /** On an exchange's replacement: what the returned piece paid of it. */
  exchange_credit_egp: number | null;
}

export interface ProductRow {
  title: string;
  unit_price_egp: number;
  quantity: number;
  total_egp: number;
  /** The factory batch the pieces came from; marked on the statement from the second on. */
  batch?: number | null;
  /** The offer the pieces were a gift of, listed at their price; null when customers paid for them. */
  gift_offer?: string | null;
  /** A piece an exchange brought back: a minus row, worth the credit it gave its replacement. */
  exchanged_back?: boolean | null;
  /** A piece of a refund paid out of the statement's money: a minus row, worth the refund. */
  refunded_back?: boolean | null;
  /** On a handover: parcels among these pieces whose shipping was paid in advance. */
  prepaid_parcels?: string[] | null;
}

/** What a minus row is: a piece an exchange brought back, or one refunded out of the statement's money. */
export function backMarker(
  row: Pick<ProductRow, 'exchanged_back' | 'refunded_back'>,
  t: (key: string) => string,
): string | null {
  if (row.refunded_back) return t('settlements.refundedBack');
  if (row.exchanged_back) return t('settlements.exchangedBack');
  return null;
}

/** A product's name on a statement, with its batch when it is not the first. */
export function productTitle(
  row: Pick<ProductRow, 'title' | 'batch' | 'gift_offer'>,
  t: (key: string, values?: Record<string, unknown>) => string,
): string {
  const marks = [
    Number(row.batch) > 1 ? t('settlements.batchMarker', { n: Number(row.batch) }) : null,
    row.gift_offer ? t('settlements.giftMarker', { offer: row.gift_offer }) : null,
  ].filter(Boolean);
  return marks.length > 0 ? `${row.title} · ${marks.join(' · ')}` : row.title;
}

export interface Breakdown {
  goods_egp: number;
  collected_egp: number;
  fees_egp: number;
  net_egp: number;
  collection_difference_egp: number;
  /** The shipping customers paid at the door, inside what was collected. */
  customer_shipping_egp: number;
}

export interface StatementHeader {
  reference: string | null;
  received_at: string | null;
  net_received_egp: number | null;
}

/**
 * What the accountant gets.
 *
 * He keeps a paper ledger, and what he writes down is products and prices, not
 * order numbers - "this transfer was three hoodies at 1,450 and two cargos at
 * 1,850". So the products lead, and the arithmetic underneath shows how they
 * become the figure that reached the bank: goods, plus the shipping customers
 * paid, less what the courier charged.
 *
 * The refused parcels are listed after that, because they are what explains
 * the courier's charges being larger than the deliveries would suggest.
 *
 * Offered both ways because both get used: a copyable block for the message
 * that actually gets sent, and a printable sheet to go with the cash.
 */
export function AccountantSummary({
  header,
  lines,
  products: rows,
  breakdown,
}: {
  header: StatementHeader;
  lines: StatementLine[];
  products: ProductRow[];
  breakdown: Breakdown | null;
}) {
  const { t, locale } = useLocale();
  // A product that came in more than one batch is a row per batch, named for it.
  const products = useMemo(() => rows.map((row) => ({ ...row, title: productTitle(row, t) })), [rows, t]);
  const [status, setStatus] = useState<'idle' | 'copied' | 'selected'>('idle');
  const messageBox = useRef<HTMLTextAreaElement>(null);

  // Every charge but the shipping on a delivery the customer paid shipping
  // for at the door - that is in the shipping line above, not a deduction.
  const deductions = lines.filter(
    (l) => l.outcome !== 'delivered' || (Number(l.fee_egp) > 0 && !(Number(l.customer_shipping_egp) > 0)),
  );

  const message = useMemo(
    () => accountantMessage(products, lines, t, breakdown ? Number(breakdown.goods_egp) : undefined),
    [products, lines, t, breakdown],
  );

  async function copy() {
    const result = await copyText(message, messageBox.current);
    setStatus(result);
    if (result === 'copied') setTimeout(() => setStatus('idle'), 2000);
  }

  // Refunds paid to customers out of this statement's money.
  const refundsPaid = -sumMoney(rows.filter((row) => row.refunded_back).map((row) => Number(row.total_egp)));

  if (!breakdown) return null;

  return (
    <Card className="space-y-4">
      {/* The page heading does not print; the sheet that goes with the cash
          still has to say which statement it is. */}
      <p className="hidden text-sm font-bold print:block">
        {[header.reference, header.received_at ? formatDate(header.received_at, locale) : null]
          .filter(Boolean)
          .join(' · ')}
      </p>
      <div className="no-print flex flex-wrap items-center gap-2">
        <h2 className="text-sm font-bold">{t('settlements.forAccountant')}</h2>
        <div className="ms-auto flex gap-2">
          <Button variant="secondary" className="min-h-9 text-xs" onClick={copy}>
            {status === 'copied' ? t('settlements.copied') : t('settlements.copy')}
          </Button>
          <Button variant="secondary" className="min-h-9 text-xs" onClick={() => window.print()}>
            {t('settlements.print')}
          </Button>
        </div>
      </div>

      {/* The part he actually writes into the ledger. */}
      <section>
        <h3 className="mb-2 text-xs font-bold text-stone-500">{t('settlements.products')}</h3>
        {products.length === 0 ? (
          <EmptyState title={t('settlements.noProducts')} />
        ) : (
          <div className="overflow-x-auto">
            <table className="w-full min-w-[26rem] text-sm">
              <thead className="text-xs uppercase text-stone-500">
                <tr>
                  <th className="py-2 text-start font-semibold">{t('settlements.product')}</th>
                  <th className="w-16 py-2 text-center font-semibold">{t('settlements.qty')}</th>
                  <th className="w-28 py-2 text-end font-semibold">{t('settlements.unitPrice')}</th>
                  <th className="w-28 py-2 text-end font-semibold">{t('settlements.lineTotal')}</th>
                </tr>
              </thead>
              <tbody className="divide-y divide-duch-line">
                {products.map((p, index) => (
                  <tr key={`${p.title}:${p.unit_price_egp}:${index}`}>
                    <td className="py-2 font-semibold">
                      {backMarker(p, t) ? `${p.title} · ${backMarker(p, t)}` : p.title}
                    </td>
                    <td className="tabular py-2 text-center text-base font-bold">{p.quantity}</td>
                    <td className="tabular py-2 text-end">
                      {formatEGP(Number(p.unit_price_egp), locale)}
                    </td>
                    <td className="tabular py-2 text-end font-semibold">
                      {formatEGP(Number(p.total_egp), locale)}
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </section>

      {/* How those products become the figure that reached the bank. */}
      <dl className="space-y-1 border-t border-duch-line pt-3 text-sm">
        <Line label={t('settlements.goodsTotal')} value={formatEGP(Number(breakdown.goods_egp), locale)} />
        {Number(breakdown.customer_shipping_egp) !== 0 ? (
          <Line
            label={t('settlements.shippingTotal')}
            value={formatEGP(Number(breakdown.customer_shipping_egp), locale)}
          />
        ) : null}
        {Number(breakdown.collection_difference_egp) !== 0 ? (
          <Line
            label={t('settlements.collectionDifference')}
            value={formatEGP(Number(breakdown.collection_difference_egp), locale)}
            tone="warn"
          />
        ) : null}
        {Number(breakdown.fees_egp) !== 0 ? (
          <Line
            label={t('settlements.courierCharges')}
            value={`−${formatEGP(Number(breakdown.fees_egp), locale)}`}
            tone="bad"
          />
        ) : null}
        <div className="tabular flex justify-between border-t-2 border-duch-ink pt-2 text-base font-extrabold">
          <span>{t('settlements.netLine')}</span>
          <span>{formatEGP(Number(breakdown.net_egp), locale)}</span>
        </div>
        {refundsPaid !== 0 ? (
          <>
            <Line label={t('settlements.refundsPaid')} value={`−${formatEGP(refundsPaid, locale)}`} tone="bad" />
            <div className="tabular flex justify-between pt-1 text-base font-extrabold">
              <span>{t('settlements.afterRefunds')}</span>
              <span>{formatEGP(Number(breakdown.net_egp) - refundsPaid, locale)}</span>
            </div>
          </>
        ) : null}
      </dl>

      {/* Exactly what gets sent, and the fallback when the browser will not
          copy for us. Shown rather than hidden because seeing the message
          before sending it is worth something on its own. */}
      <section className="no-print border-t border-duch-line pt-3">
        <textarea
          ref={messageBox}
          readOnly
          dir="auto"
          value={message}
          onFocus={(event) => event.currentTarget.select()}
          rows={Math.min(14, message.split('\n').length + 1)}
          className="w-full resize-y rounded-lg border border-duch-line bg-stone-50 p-3 text-xs leading-relaxed"
        />
        {status === 'selected' ? (
          <p className="mt-1 text-xs text-amber-700">{t('settlements.copyManually')}</p>
        ) : null}
      </section>

      {deductions.length > 0 ? (
        <section className="border-t border-duch-line pt-3">
          <h3 className="mb-1 text-xs font-bold text-stone-500">{t('settlements.debits')}</h3>
          <ul className="divide-y divide-duch-line">
            {deductions.map((line) => (
              <li key={line.line_id} className="flex items-start gap-3 py-2 text-sm">
                <span className="min-w-0 flex-1">
                  <span className="tabular block font-semibold">
                    {line.order_number ?? t('settlements.unmatched')}
                  </span>
                  <span className="block text-xs text-stone-500">
                    {[line.customer_name, t(`settlementOutcome.${line.outcome}`)]
                      .filter(Boolean)
                      .join(' · ')}
                  </span>
                </span>
                <span className="tabular font-semibold text-red-700">
                  −{formatEGP(Number(line.fee_egp), locale)}
                </span>
              </li>
            ))}
          </ul>
        </section>
      ) : null}
    </Card>
  );
}

function Line({
  label,
  value,
  tone,
}: {
  label: string;
  value: string;
  tone?: 'warn' | 'bad';
}) {
  return (
    <div className="flex justify-between">
      <dt className="text-stone-600">{label}</dt>
      <dd
        className={
          tone === 'bad'
            ? 'tabular font-semibold text-red-700'
            : tone === 'warn'
              ? 'tabular font-semibold text-amber-700'
              : 'tabular font-semibold'
        }
      >
        {value}
      </dd>
    </div>
  );
}
