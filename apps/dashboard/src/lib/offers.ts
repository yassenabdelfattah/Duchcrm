/**
 * Offers and their gifts, as v_offer_budget_month and v_offer_gifts give them
 * (20261216090000_offers.sql), and the one rule for when an offer's budget
 * needs someone to look: the home screen and the offers page say the same.
 */

export interface OfferBudget {
  offer_id: string;
  name: string;
  shopify_discount_title: string | null;
  budget_egp: number;
  starts_on: string;
  ends_on: string | null;
  is_active: boolean;
  warn_at_pct: number;
  used_egp: number;
  pending_egp: number;
  paid_egp: number;
  left_egp: number;
  gifts: number;
  gifts_back: number;
  top_gift_egp: number;
  /** gift: pieces given free. free_shipping: delivery fees waived, one per order. */
  kind: 'gift' | 'free_shipping';
  /** Free shipping: what the courier charged for those parcels, on statements so far. */
  courier_fees_egp: number;
  /** The first day of the Cairo month these figures are for (v_offer_budget_month). */
  month: string;
}

/** One of an offer's months: what the orders placed in it used (v_offer_months). */
export interface OfferMonth {
  offer_id: string;
  month: string;
  used_egp: number;
  pending_egp: number;
  paid_egp: number;
  gifts: number;
  gifts_back: number;
  top_gift_egp: number;
  courier_fees_egp: number;
}

/** An order a free-shipping offer covered (v_offer_shipping). */
export interface OfferShippingOrder {
  offer_id: string;
  offer_name: string;
  order_id: string;
  order_number: string;
  ordered_on: string;
  customer_name: string | null;
  goods_egp: number;
  waived_egp: number;
  discount_title: string | null;
  /** Null until the parcel is on a courier statement. */
  courier_fee_egp: number | null;
  fulfillment_status: string;
  payment_status: string;
  state: GiftState;
}

export type GiftState = 'pending' | 'paid' | 'cancelled' | 'returned';

export interface OfferGift {
  id: string;
  offer_id: string;
  offer_name: string;
  order_id: string;
  order_number: string;
  ordered_on: string;
  customer_name: string | null;
  order_line_item_id: string | null;
  gift_title: string | null;
  value_egp: number;
  source: 'shopify' | 'manual';
  note: string | null;
  fulfillment_status: string;
  payment_status: string;
  state: GiftState;
}

/** A gift that was given: still to be paid for, or paid. Cancelled and returned ones gave their value back. */
export const counts = (gift: Pick<OfferGift, 'state'>) => gift.state === 'pending' || gift.state === 'paid';

/**
 * Whether an offer that is on needs switching off in Shopify:
 *   full  what is left cannot pay for another gift as dear as the dearest given;
 *   near  the share of the budget it warns at has been used;
 *   null  neither, it is off already, or it has no budget.
 */
export function offerWarning(offer: OfferBudget): 'full' | 'near' | null {
  if (!offer.is_active) return null;
  const budget = Number(offer.budget_egp);
  // No budget set (free shipping often has none): nothing to run out of.
  if (budget <= 0) return null;
  const used = Number(offer.used_egp);
  const left = Number(offer.left_egp);
  const top = Number(offer.top_gift_egp);
  if (left <= 0 || (top > 0 && left < top)) return 'full';
  if (budget > 0 && used / budget >= Number(offer.warn_at_pct) / 100) return 'near';
  return null;
}

/** Gifts summed per offer, for the accountant: how many and worth how much. */
export function giftTotals(gifts: OfferGift[]): Array<{ label: string; count: number; value: number }> {
  const byOffer = new Map<string, { label: string; count: number; value: number }>();
  for (const gift of gifts) {
    if (!counts(gift)) continue;
    const row = byOffer.get(gift.offer_id) ?? { label: gift.offer_name, count: 0, value: 0 };
    row.count += 1;
    row.value += Number(gift.value_egp);
    byOffer.set(gift.offer_id, row);
  }
  return [...byOffer.values()];
}
