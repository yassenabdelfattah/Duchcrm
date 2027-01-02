/**
 * A handover to the accountant: the money that came in and is handed over
 * together (the owner, 2026-12-27). Courier statements keep their own
 * arithmetic; this lays the rest beside them - shop sales, orders collected
 * another way, shipping paid in advance, refunds - so one message says all
 * of it, each piece once, and ends on what is handed over.
 */

import { toPiastres } from '@duch/shared';
import { putInBeside, type MessageLine, type MessageProduct, type MessageStatement } from './accountantMessage';

/** One row of money in: v_handover_open, or handover_items. */
export interface HandoverItem {
  source: string;
  ref_id: string;
  order_id: string | null;
  label: string | null;
  received_on: string;
  amount_egp: number;
  customer_name?: string | null;
}

/** Orders whose money did not come on a courier statement. */
export const ORDER_SOURCES = ['shop', 'own_driver', 'courier_by_hand', 'paid_before_shipping'];
/** The order the sources are listed in. */
export const HANDOVER_SOURCES = ['courier_transfer', ...ORDER_SOURCES, 'shipping_advance', 'refund'];

export const itemKey = (item: Pick<HandoverItem, 'source' | 'ref_id'>) => `${item.source}:${item.ref_id}`;

export interface HandoverDetails {
  /** Each statement: its reference and what it transferred. */
  statements: { id: string; reference: string | null; net_egp: number; goods_egp: number }[];
  /**
   * The statements' lines, with settlement_id. `shipping_prepaid_egp` is what
   * the line's order paid for shipping in advance, when it did.
   */
  lines: (MessageLine & { settlement_id: string; order_id?: string | null; shipping_prepaid_egp?: number | null })[];
  /** The statements' products, with settlement_id. */
  statementProducts: (MessageProduct & { settlement_id: string })[];
  /** v_order_products: the pieces of orders paid another way; list_total_egp is at their price. */
  orderProducts: (MessageProduct & { order_id: string; list_total_egp?: number | null })[];
  /** v_offer_gifts: what an offer gave on those orders. */
  orderGifts?: { order_id: string; offer_name: string; value_egp: number }[];
  /** v_return_refund_products: the pieces of refunds. */
  refundProducts: (MessageProduct & { return_id: string })[];
}

export interface HandoverMessageInput {
  products: MessageProduct[];
  lines: MessageLine[];
  goods: number;
  statements: MessageStatement[];
  /** The cash: what the rows brought in, refunds taken off. */
  total: number;
  moneyIn: number;
  refunds: number;
  /** Offer gifts on orders paid another way, which no product row says. */
  extraGifts: { offer: string; amount: number }[];
  /** Put in beside the cash: from the gift fund, per offer and in all, and the shipping we cover. */
  gifts: { offer: string; amount: number }[];
  giftFund: number;
  shippingCovered: number;
  /** All that is handed over: the cash and what is put in beside it. */
  handedOver: number;
}

const adjustment = (note: string, amount: number): MessageLine => ({
  outcome: 'adjustment',
  tracking_number: null,
  order_number: null,
  // An addition is a charge with a minus: money collected with no fee.
  collected_egp: amount > 0 ? amount : 0,
  fee_egp: amount < 0 ? -amount : 0,
  net_egp: amount,
  note,
});

/**
 * What the accountant message needs for the rows picked. `label` names a
 * source, and the lines this adds that no statement has.
 */
export function handoverMessageInput(
  picked: HandoverItem[],
  details: HandoverDetails,
  label: (key: string) => string,
): HandoverMessageInput {
  const products: MessageProduct[] = [];
  const lines: MessageLine[] = [];
  const statements: MessageStatement[] = [];
  const extraGifts = new Map<string, number>();
  let goods = 0;

  // The statements, as they print on their own - but for the pieces of a
  // refund placed on one: a refund is a row of its own here, with its money.
  const statementIds = new Set(picked.filter((item) => item.source === 'courier_transfer').map((item) => item.ref_id));
  for (const statement of details.statements) {
    if (!statementIds.has(statement.id)) continue;
    statements.push({ reference: statement.reference, net_egp: Number(statement.net_egp) });
    goods += Number(statement.goods_egp);
  }
  // Shipping paid in advance pays the courier's fee on its parcel (the owner,
  // 2027-01-02): the courier keeps the fee out of the goods and the advance
  // makes them whole. With its statement, the advance is read as shipping
  // collected with the parcel, so nothing is added or taken off and nothing
  // is ours to cover. Handed over apart from it, the fee still is not ours.
  const advanceOf = new Map<string, number>();
  for (const item of picked) {
    if (item.source === 'shipping_advance' && item.order_id) advanceOf.set(item.order_id, Number(item.amount_egp));
  }
  const withParcel = new Set<string>();
  for (const line of details.lines) {
    if (!statementIds.has(line.settlement_id)) continue;
    const prepaid = line.outcome === 'delivered' ? Number(line.shipping_prepaid_egp ?? 0) : 0;
    const here = line.order_id && !withParcel.has(line.order_id) ? advanceOf.get(line.order_id) : undefined;
    if (prepaid <= 0) {
      lines.push(line);
    } else if (here !== undefined && line.order_id) {
      withParcel.add(line.order_id);
      lines.push({
        ...line,
        collected_egp: toPiastres(Number(line.collected_egp) + here),
        net_egp: toPiastres(Number(line.net_egp) + here),
        customer_shipping_egp: toPiastres(Number(line.customer_shipping_egp ?? 0) + here),
      });
    } else {
      lines.push({ ...line, prepaid_apart_egp: prepaid });
    }
  }
  for (const product of details.statementProducts) {
    if (statementIds.has(product.settlement_id) && !product.refunded_back) products.push(product);
  }

  // Orders paid another way: their pieces at what was paid for them, and
  // whatever came with them on top - shipping - as an addition per source.
  for (const source of ORDER_SOURCES) {
    const items = picked.filter((item) => item.source === source);
    if (items.length === 0) continue;
    let sourceTotal = 0;
    let sourceGoods = 0;
    for (const item of items) {
      sourceTotal += Number(item.amount_egp);
      const own = details.orderProducts.filter((product) => product.order_id === item.order_id);
      // Each piece's share of an order's discount is rounded: a piastre or
      // two off the order's money is that, not shipping on top.
      const shares = own.reduce((sum, product) => sum + Number(product.total_egp), 0);
      const orderGoods = Math.abs(shares - Number(item.amount_egp)) < 0.05 ? Number(item.amount_egp) : shares;
      sourceGoods += orderGoods;
      // Listed at their price, as on a statement; a piece an exchange brought
      // back is simply off the products here. What an offer gave on the order
      // is named beside, so its gift pieces are not marked as gifts twice.
      for (const product of own) {
        products.push({ title: product.title, quantity: product.quantity, total_egp: Number(product.list_total_egp ?? product.total_egp) });
      }
      for (const gift of details.orderGifts ?? []) {
        if (gift.order_id === item.order_id) extraGifts.set(gift.offer_name, (extraGifts.get(gift.offer_name) ?? 0) + Number(gift.value_egp));
      }
      lines.push({
        outcome: 'delivered',
        tracking_number: null,
        order_number: item.label,
        collected_egp: orderGoods,
        fee_egp: 0,
        net_egp: orderGoods,
        note: null,
      });
    }
    goods += sourceGoods;
    const onTop = toPiastres(sourceTotal - sourceGoods);
    if (onTop !== 0) lines.push(adjustment(`${label('shippingWith')} ${label(source)}`, onTop));
    statements.push({ reference: label(source), net_egp: toPiastres(sourceTotal) });
  }

  const advances = picked.filter((item) => item.source === 'shipping_advance');
  if (advances.length > 0) {
    const total = toPiastres(advances.reduce((sum, item) => sum + Number(item.amount_egp), 0));
    // Those read with their parcel above are already in its line.
    const alone = toPiastres(
      advances.reduce((sum, item) => sum + (item.order_id && withParcel.has(item.order_id) ? 0 : Number(item.amount_egp)), 0),
    );
    if (alone !== 0) lines.push(adjustment(label('shipping_advance'), alone));
    statements.push({ reference: label('shipping_advance'), net_egp: total });
  }

  // Refunds: the pieces come off the products, worth what was paid back.
  // Money paid back with no piece behind it - an exchange's leftover - is a
  // deduction of its own.
  let refunds = 0;
  let withoutPieces = 0;
  for (const item of picked.filter((row) => row.source === 'refund')) {
    const paidBack = -Number(item.amount_egp);
    refunds += paidBack;
    const own = details.refundProducts.filter((product) => product.return_id === item.ref_id);
    for (const product of own) {
      products.push({ title: product.title, quantity: product.quantity, total_egp: product.total_egp, refunded_back: true });
    }
    withoutPieces += paidBack + own.reduce((sum, product) => sum + Number(product.total_egp), 0);
  }
  if (toPiastres(withoutPieces) !== 0) lines.push(adjustment(label('refundNoPiece'), -toPiastres(withoutPieces)));

  const total = toPiastres(picked.reduce((sum, item) => sum + Number(item.amount_egp), 0));
  refunds = toPiastres(refunds);
  const named = [...extraGifts].map(([offer, amount]) => ({ offer, amount: toPiastres(amount) }));
  const beside = putInBeside(products, lines, named);
  return {
    products,
    lines,
    goods: toPiastres(goods),
    statements,
    total,
    moneyIn: toPiastres(total + refunds),
    refunds,
    extraGifts: named,
    gifts: beside.gifts,
    giftFund: beside.giftFund,
    shippingCovered: beside.shipping,
    handedOver: toPiastres(total + beside.giftFund + beside.shipping),
  };
}
