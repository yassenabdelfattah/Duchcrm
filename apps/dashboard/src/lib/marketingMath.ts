import { toPiastres } from '@duch/shared';
import { adShare, type AdSpendRow } from './profitMath';
import { WAITING, completedSales, daysBetween, within, type Range, type ReportOrder, type ReturnLine, type SaleLine } from './reportMath';

/**
 * The two marketing figures (the owner, 2027-01-02).
 *
 * Net ROAS is the money actually collected from the orders ads bring - the
 * website and DM orders placed in the period, delivered and paid, less what
 * came back, without shipping - over what the ads cost in the period.
 *
 * The conversion rate is the website's: orders placed on the site over the
 * sessions Shopify counted, for the days that have a session count. A day
 * without one is left out of both sides, so a half-filled month still gives
 * a true rate for the days it knows.
 */

/** One Cairo day's sessions on the website. */
export interface VisitDay {
  day: string;
  sessions: number;
  source: 'shopify' | 'manual';
}

/** Where an ad sends people: the site, or a message to us. The shop is walk-ins. */
export const AD_CHANNELS: readonly string[] = ['online', 'dm'];

export interface MarketingInput {
  range: Range;
  lines: SaleLine[];
  returns: ReturnLine[];
  orders: ReportOrder[];
  ads: AdSpendRow[];
  visits: VisitDay[];
  /** The Cairo day of every order placed on the website, cancelled ones too: Shopify counts them all. */
  siteOrderDays: string[];
}

export function marketing({ range, lines, returns, orders, ads, visits, siteOrderDays }: MarketingInput) {
  // A replacement belongs with the order it replaces, whatever desk rang it up.
  const byId = new Map(orders.map((order) => [order.order_id, order]));
  const fromAds = orders.filter((order) => {
    let at = order;
    for (let hops = 0; at.exchange_for_order_id && hops < 20; hops += 1) {
      const parent = byId.get(at.exchange_for_order_id);
      if (!parent) break;
      at = parent;
    }
    return AD_CHANNELS.includes(at.channel);
  });
  const done = completedSales(lines, returns, fromAds, range);
  const spend = toPiastres(ads.reduce((total, row) => total + adShare(row, range), 0));

  const counted = visits.filter((row) => within(row.day, range));
  const known = new Set(counted.map((row) => row.day));
  const sessions = counted.reduce((total, row) => total + Number(row.sessions), 0);
  const placed = siteOrderDays.filter((day) => within(day, range));
  const placedOnKnown = placed.filter((day) => known.has(day)).length;

  return {
    /** Collected from website and DM sales of the period, without shipping. */
    collected: done.net,
    paidOrders: done.orders,
    /** Sold but not delivered and paid yet: it will raise the ROAS as it lands. */
    waiting: toPiastres(WAITING.reduce((total, standing) => total + done.byStanding[standing].net, 0)),
    waitingOrders: WAITING.reduce((total, standing) => total + done.byStanding[standing].orders, 0),
    spend,
    roas: spend > 0 ? done.net / spend : null,
    sessions,
    visitDays: known.size,
    days: daysBetween(range.from, range.to),
    siteOrders: placed.length,
    siteOrdersCounted: placedOnKnown,
    conversion: sessions > 0 ? placedOnKnown / sessions : null,
  };
}

export type Marketing = ReturnType<typeof marketing>;
