/**
 * The message that goes to the accountant with a statement.
 *
 * What he writes into his ledger: each product, how many, what they came to,
 * a rule under each, and their total. Then anything added on top, and what
 * was taken off - each charge, their total - and what is left, which is the
 * transfer (the owner, 2026-10-26).
 *
 * It has to add up on paper: products plus additions less deductions is the
 * transfer. Where
 * the two would not meet - an order discount, Accurate charging more or less
 * for shipping than the customer paid, a parcel collected for a little more
 * or less than it should have been - the gap is written as its own line
 * rather than left for him to find.
 */

import { toPiastres } from '@duch/shared';

export interface MessageProduct {
  title: string;
  quantity: number;
  total_egp: number;
  /** The offer the pieces were a gift of, listed at their price; null when customers paid for them. */
  gift_offer?: string | null;
  /** A piece an exchange brought back: a minus row, worth the credit it gave its replacement. */
  exchanged_back?: boolean | null;
  /** A piece of a refund paid out of the statement's money: a minus row, worth the refund. */
  refunded_back?: boolean | null;
  /** Parcels among these pieces whose shipping the customer paid in advance: a note beside the product. */
  prepaid_parcels?: string[] | null;
}

export interface MessageLine {
  outcome: string;
  tracking_number: string | null;
  order_number: string | null;
  collected_egp: number;
  fee_egp: number;
  net_egp: number;
  note: string | null;
  /** Shipping the customer paid at the door, inside what was collected; null on older lines. */
  customer_shipping_egp?: number | null;
  /** On an exchange's replacement: what the piece sent back paid of it. */
  exchange_credit_egp?: number | null;
  /**
   * On a handover: shipping the customer paid in advance for this parcel that
   * is not in this money - it was handed over on its own. It paid the
   * courier's fee all the same, so the fee is not ours to cover.
   */
  prepaid_apart_egp?: number | null;
}

/** The shipping a customer paid for a parcel: at the door, and in advance where that is handed over apart. */
const shippingPaid = (line: MessageLine) => Number(line.customer_shipping_egp ?? 0) + Number(line.prepaid_apart_egp ?? 0);

/** Money without the currency and the .00: easier to read in a chat message. */
const PLAIN_NUMBER = new Intl.NumberFormat('en-EG', { maximumFractionDigits: 2 });
const RULE = '--------------------';

// The shared rounding, under the name this file always used.
const cents = toPiastres;

/** One statement in a combined message: its reference, and what it transferred. */
export interface MessageStatement {
  reference: string | null;
  net_egp: number;
}

/**
 * `goods` is what the delivered orders came to after their own discounts
 * (v_settlement_breakdown.goods_egp): the products less it is what customers
 * were let off, which is otherwise indistinguishable from a short collection.
 *
 * `statements`, when there are two or more, makes it one message for several
 * statements printed together: it opens with each statement and what it
 * transferred - the bank shows each as a transfer of its own - and everything
 * after is the statements added together, down to the combined net.
 *
 * An offer's gift pieces are listed with the products at their price and
 * taken off again as one line per offer: the offer's budget pays for them,
 * so they are not a discount to a customer (the owner, 2026-12-22).
 *
 * A piece an exchange brought back comes off the products it is listed
 * with, so a piece swapped for another is counted once; only what the
 * products do not already say of an exchange's credit is left as its own
 * deduction (the owner, 2026-12-27).
 *
 * A refund paid to a customer out of the statement's money takes its pieces
 * off the products too. The courier's transfer is not touched by it, so the
 * message then says the transfer, the refunds, and ends on what is left.
 */
export function accountantMessage(
  products: MessageProduct[],
  lines: MessageLine[],
  t: (key: string) => string,
  goods?: number,
  statements?: MessageStatement[],
  /**
   * Other words for the closing lines, where the message is not one courier's
   * transfer. `funded` is the owner's handover (2026-12-27): an offer's gifts
   * are paid from the gift fund and the shipping the courier charged is
   * covered by us, so neither is taken off. It reads as one of his statements
   * always did (2026-12-28): the products, each piece that is sold and closed
   * - a piece refunded is simply not among them - what was added, what was
   * taken off with charges of one name as one line, and one figure at the
   * end. The accountant needs nothing else.
   */
  labels?: {
    net?: string;
    afterRefunds?: string;
    funded?: boolean;
    extraGifts?: { offer: string; amount: number }[];
  },
): string {
  const n = (value: number) => PLAIN_NUMBER.format(cents(value));
  const out: string[] = [];
  let listed = 0;

  if (statements && statements.length > 1) {
    for (const statement of statements) out.push(`${statement.reference ?? '—'} = ${n(Number(statement.net_egp))}`);
    out.push(RULE);
  }

  // One line per product, whatever prices it sold at.
  const byProduct = new Map<string, { quantity: number; total: number; parcels: string[] }>();
  for (const p of products) {
    const row = byProduct.get(p.title) ?? { quantity: 0, total: 0, parcels: [] };
    row.quantity += Number(p.quantity);
    row.total += Number(p.total_egp);
    for (const parcel of p.prepaid_parcels ?? []) if (!row.parcels.includes(parcel)) row.parcels.push(parcel);
    byProduct.set(p.title, row);
  }
  for (const [title, row] of byProduct) {
    listed += row.total;
    // A piece swapped for the same product at the same price: nothing to write down.
    if (row.quantity === 0 && cents(row.total) === 0) continue;
    out.push(`${title} * ${row.quantity} = ${n(row.total)}`);
    // The small note the owner asked for (2027-01-02): which parcel's shipping was paid ahead.
    if (row.parcels.length > 0) out.push(`(${t('settlements.prepaidParcel')} ${row.parcels.join(', ')})`);
    out.push(RULE);
  }
  const productsTotal = listed;

  // The gifts, per offer, at the price they are listed at.
  const giftsByOffer = new Map<string, number>();
  for (const p of products) {
    if (p.gift_offer) giftsByOffer.set(p.gift_offer, (giftsByOffer.get(p.gift_offer) ?? 0) + Number(p.total_egp));
  }
  // Gifts on orders that are not listed as gift pieces: an offer's discount on a shop sale.
  for (const gift of labels?.extraGifts ?? []) {
    giftsByOffer.set(gift.offer, (giftsByOffer.get(gift.offer) ?? 0) + Number(gift.amount));
  }
  const giftsTotal = [...giftsByOffer.values()].reduce((sum, value) => sum + value, 0);

  // Money in for a code the CRM does not know: there is no product to name.
  for (const line of lines) {
    if (line.outcome === 'delivered' && !line.order_number && Number(line.collected_egp) > 0) {
      out.push(`${line.tracking_number ?? '—'} = ${n(Number(line.collected_egp))}`);
      out.push(RULE);
      listed += Number(line.collected_egp);
    }
  }

  // What the courier took off, as totals - the accountant needs no order
  // numbers (the owner, 2026-11-04): the fees on everything that came back,
  // as one shipping loss; the shipping on parcels the customer did not pay
  // shipping for at the door; and each charge on the whole statement, by its
  // note. A credit on the statement is one of these with a minus.
  //
  // Not the shipping on a delivery the customer paid shipping for at the
  // door: that was collected with the goods and charged straight back, and
  // all it leaves is whatever Accurate charged above or below it - one line
  // for the whole statement.
  let returnFees = 0;
  let shippingFees = 0;
  let shippingDifference = 0;
  let prepaidApart = 0;
  const statementCharges: { label: string; amount: number }[] = [];
  for (const line of lines) {
    if (line.outcome === 'adjustment') {
      statementCharges.push({
        label: line.note ?? t('settlementOutcome.adjustment'),
        amount: Number(line.fee_egp) - Number(line.collected_egp),
      });
    } else if (line.outcome === 'delivered' && shippingPaid(line) > 0) {
      shippingDifference += Number(line.fee_egp) - shippingPaid(line);
      prepaidApart += Number(line.prepaid_apart_egp ?? 0);
    } else if (line.outcome === 'delivered') {
      shippingFees += Number(line.fee_egp);
    } else {
      returnFees += Number(line.fee_egp);
    }
  }

  // An exchange's replacement is listed at its price, and the piece the
  // customer sent back paid part of it. Its own line, so it does not read as a
  // discount anyone was given - CSHP--030330's 550 was #1407's hoodie.
  let exchangeCredits = 0;
  for (const line of lines) {
    const credit = Number(line.exchange_credit_egp ?? 0);
    if (line.outcome === 'delivered' && Number(line.collected_egp) > 0 && credit > 0) exchangeCredits += credit;
  }
  // The pieces that came back are already off the products, at that credit.
  for (const p of products) {
    if (p.exchanged_back) exchangeCredits += Number(p.total_egp);
  }

  const funded = labels?.funded;
  const shippingCovered = cents(shippingFees + shippingDifference);
  // Put in beside the cash, when the gift fund and we pay for these.
  const putIn = funded ? cents(giftsTotal + shippingCovered) : 0;

  const charges = [
    { label: t('settlements.shippingLosses'), amount: cents(returnFees) },
    // The courier kept its fee out of the goods; the customer's advance for it was handed over apart.
    { label: t('settlements.prepaidApart'), amount: cents(prepaidApart) },
    ...(funded ? [] : [{ label: t('settlements.shippingFees'), amount: cents(shippingFees) }]),
    ...statementCharges,
    ...(funded
      ? []
      : [...giftsByOffer].map(([offer, value]) => ({ label: `${t('settlements.giftsOf')} ${offer}`, amount: cents(value) }))),
    ...(funded ? [] : [{ label: t('settlements.shippingGain'), amount: cents(shippingDifference) }]),
    { label: t('settlements.exchangeOf'), amount: cents(exchangeCredits) },
  ].filter((charge) => charge.amount !== 0);

  out.push(`${t('settlements.productsTotal')} = ${n(listed)}`);
  out.push(RULE);

  // The pieces refunded out of this money: off the products above, and not a discount.
  const refundsPaid = cents(-products.reduce((sum, p) => sum + (p.refunded_back ? Number(p.total_egp) : 0), 0));

  if (goods !== undefined) {
    const discounts = cents(productsTotal + refundsPaid - Number(goods) - exchangeCredits - giftsTotal);
    if (discounts !== 0) charges.push({ label: t('settlements.customerDiscounts'), amount: discounts });
  }

  // Whatever is left between the lines and the transfer: a parcel collected
  // for a little more or less than it should have been. The refunds paid out
  // of the transfer are already off the products, so the products meet the
  // transfer less those.
  const net = lines.reduce((sum, line) => sum + Number(line.net_egp), 0);
  const gap = cents(listed - charges.reduce((sum, charge) => sum + charge.amount, 0) - (net + putIn - refundsPaid));
  if (gap !== 0) charges.push({ label: t('settlements.collectionDifference'), amount: gap });

  // What came in on top - a credit on the statement, customers paying more
  // shipping than Accurate charged, a parcel collected for a little more - is
  // an addition in its own block, not a deduction with a minus: "زيادة شحن =
  // -10" under خصومات read as wrong (the owner, 2026-11-04).
  // On a handover, charges of one name are one line: eight statements' transfer fees are one fee to him.
  const listedCharges = funded
    ? [...charges.reduce((byLabel, charge) => byLabel.set(charge.label, (byLabel.get(charge.label) ?? 0) + charge.amount), new Map<string, number>())]
        .map(([label, amount]) => ({ label, amount: cents(amount) }))
        .filter((charge) => charge.amount !== 0)
    : charges;
  const additions = listedCharges.filter((charge) => charge.amount < 0).map((charge) => ({ ...charge, amount: -charge.amount }));
  const deductions = listedCharges.filter((charge) => charge.amount >= 0);

  for (const [block, heading, totalLabel] of [
    [additions, 'settlements.additions', 'settlements.totalAdditions'],
    [deductions, 'settlements.debits', 'settlements.totalDebits'],
  ] as const) {
    if (block.length === 0) continue;
    out.push(t(heading));
    for (const charge of block) out.push(`${charge.label} = ${n(charge.amount)}`);
    out.push(RULE);
    out.push(`${t(totalLabel)} = ${n(block.reduce((sum, charge) => sum + charge.amount, 0))}`);
    out.push(RULE);
  }

  if (funded) {
    // The refunded pieces are already off the products: the figure is what is left.
    out.push(`${labels?.afterRefunds ?? labels?.net ?? t('settlements.netLine')} = ${n(net + putIn - refundsPaid)}`);
    return out.join('\n');
  }
  out.push(`${labels?.net ?? t('settlements.netLine')} = ${n(net)}`);
  if (refundsPaid !== 0) {
    out.push(`${t('settlements.refundsPaid')} = ${n(refundsPaid)}`);
    out.push(RULE);
    out.push(`${labels?.afterRefunds ?? t('settlements.afterRefunds')} = ${n(net - refundsPaid)}`);
  }
  return out.join('\n');
}

/**
 * What is put in beside the cash on a funded handover: the offer gifts among
 * the products (and any named besides), per offer, and the shipping the
 * courier charged above what customers paid for it, at the door or in advance.
 */
export function putInBeside(
  products: MessageProduct[],
  lines: MessageLine[],
  extraGifts: { offer: string; amount: number }[] = [],
): { gifts: { offer: string; amount: number }[]; giftFund: number; shipping: number } {
  const byOffer = new Map<string, number>();
  for (const p of products) {
    if (p.gift_offer) byOffer.set(p.gift_offer, (byOffer.get(p.gift_offer) ?? 0) + Number(p.total_egp));
  }
  for (const gift of extraGifts) byOffer.set(gift.offer, (byOffer.get(gift.offer) ?? 0) + Number(gift.amount));
  let shipping = 0;
  for (const line of lines) {
    if (line.outcome !== 'delivered') continue;
    shipping += shippingPaid(line) > 0 ? Number(line.fee_egp) - shippingPaid(line) : Number(line.fee_egp);
  }
  const gifts = [...byOffer].map(([offer, amount]) => ({ offer, amount: cents(amount) })).filter((gift) => gift.amount !== 0);
  return { gifts, giftFund: cents(gifts.reduce((sum, gift) => sum + gift.amount, 0)), shipping: cents(shipping) };
}
