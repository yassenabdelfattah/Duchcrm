import { sumMoney, toPiastres } from '@duch/shared';
import type { OrderRow } from '../pages/orders/model';
import { isClosed } from '../pages/orders/model';

/**
 * Where every piece sold is, by product (the owner, 2026-11-29): still here
 * waiting to go out, with the courier or our driver, with the customer, on
 * its way back, or back on the shelf - and whether its order is paid.
 *
 * Built from v_order_list rows, whose `items` already say how many of each
 * line came back (checked in) and how many are on their way back. The rest
 * of a line is wherever its order is.
 *
 * And the pieces taken off the shelf without an order that are expected
 * back and not back yet - at the factory, at a photoshoot (the owner,
 * 2026-11-29) - from v_stock_outs: "away", with whoever has them.
 */

export type PieceState = 'here' | 'away' | 'road' | 'customer' | 'returning' | 'back';

/** The order the states read in, from "not gone yet" to "home again". */
export const PIECE_STATES: PieceState[] = ['here', 'away', 'road', 'customer', 'returning', 'back'];

/** A stock-out still waiting for pieces to come back, as v_stock_outs gives it. */
export interface StockOutRow {
  id: string;
  reason: 'photoshoot' | 'factory' | 'gift' | 'damaged' | 'other';
  reason_text: string | null;
  taken_by: string | null;
  return_by: string | null;
  created_at: string;
  status: string;
  lines: Array<{ sku: string; title: string; size: string | null; color: string | null; quantity: number; returned: number }> | null;
}

export interface Piece {
  key: string;
  /** The order it went out on; null for a piece taken out without one. */
  order: OrderRow | null;
  /** The stock-out it went out on; null for a piece sold. */
  stockOut: StockOutRow | null;
  /** Since when it has been where it is. */
  since: string;
  sku: string;
  variant: string | null;
  quantity: number;
  state: PieceState;
  paid: boolean;
  /** What these pieces sold for, when nothing is owed on them yet; 0 otherwise. */
  unpaidValue: number;
}

export interface ProductPieces {
  title: string;
  pieces: Piece[];
  counts: Record<PieceState, number>;
  /** Pieces not back home: here, away (factory, photoshoot), on the road, with a customer, or coming back. */
  out: number;
  unpaidValue: number;
}

/** Where the part of an order that was neither returned nor is coming back is. */
function stateOf(order: OrderRow): PieceState | null {
  switch (order.stage) {
    case 'to_ship':
      return 'here';
    case 'on_the_road':
      return 'road';
    case 'delivered':
      return 'customer';
    case 'back':
      return order.fulfillment_status === 'returned' ? 'back' : 'returning';
    default:
      return null;
  }
}

const emptyGroup = (title: string): ProductPieces => ({
  title,
  pieces: [],
  counts: { here: 0, away: 0, road: 0, customer: 0, returning: 0, back: 0 },
  out: 0,
  unpaidValue: 0,
});

export function piecesByProduct(orders: OrderRow[], stockOuts: StockOutRow[] = []): ProductPieces[] {
  const products = new Map<string, ProductPieces>();

  for (const order of orders) {
    const where = stateOf(order);
    if (!where) continue;
    const paid = order.payment_status === 'paid';
    // Cancelled, or the goods came back: nothing is owed on it.
    const owes = !paid && !isClosed(order);

    for (const [index, item] of (order.items ?? []).entries()) {
      const quantity = Number(item.quantity);
      const returned = Math.min(quantity, Number(item.returned ?? 0));
      const comingBack = Math.min(quantity - returned, Number(item.coming_back ?? 0));
      const kept = quantity - returned - comingBack;

      const parts: Array<[PieceState, number]> = [
        [where, kept],
        ['returning', comingBack],
        ['back', returned],
      ];

      let group = products.get(item.title);
      if (!group) {
        group = emptyGroup(item.title);
        products.set(item.title, group);
      }

      for (const [state, count] of parts) {
        if (count <= 0) continue;
        const valued = owes && (state === 'here' || state === 'road' || state === 'customer');
        group.pieces.push({
          key: `${order.id}:${index}:${state}`,
          order,
          stockOut: null,
          since: order.stage_since,
          sku: item.sku,
          variant: item.variant_title,
          quantity: count,
          state,
          paid,
          unpaidValue: valued && quantity > 0 ? toPiastres((Number(item.total_egp) * count) / quantity) : 0,
        });
        group.counts[state] += count;
      }
    }
  }

  // Out without an order and expected back: whatever has not come back yet.
  // A gift, or pieces given up on, are not coming back and are not listed.
  for (const out of stockOuts) {
    if (out.status !== 'out' && out.status !== 'overdue') continue;
    for (const [index, line] of (out.lines ?? []).entries()) {
      const count = Number(line.quantity) - Number(line.returned ?? 0);
      if (count <= 0) continue;
      let group = products.get(line.title);
      if (!group) {
        group = emptyGroup(line.title);
        products.set(line.title, group);
      }
      group.pieces.push({
        key: `out:${out.id}:${index}`,
        order: null,
        stockOut: out,
        since: out.created_at,
        sku: line.sku,
        variant: [line.size, line.color].filter(Boolean).join(' / ') || null,
        quantity: count,
        state: 'away',
        paid: false,
        unpaidValue: 0,
      });
      group.counts.away += count;
    }
  }

  return [...products.values()]
    .map((group) => ({
      ...group,
      out: group.counts.here + group.counts.away + group.counts.road + group.counts.customer + group.counts.returning,
      unpaidValue: sumMoney(group.pieces.map((piece) => piece.unpaidValue)),
      pieces: [...group.pieces].sort(
        (a, b) =>
          PIECE_STATES.indexOf(a.state) - PIECE_STATES.indexOf(b.state) ||
          new Date(a.since).getTime() - new Date(b.since).getTime(),
      ),
    }))
    .sort((a, b) => b.out - a.out || b.unpaidValue - a.unpaidValue || a.title.localeCompare(b.title));
}
