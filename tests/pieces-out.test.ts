import { describe, expect, it } from 'vitest';
import { piecesByProduct } from '../apps/dashboard/src/lib/piecesOut';
import type { OrderItem, OrderRow } from '../apps/dashboard/src/pages/orders/model';

const item = (fields: Partial<OrderItem>): OrderItem => ({
  sku: 'LH-M',
  title: 'Leather Hoodie',
  variant_title: 'M',
  quantity: 1,
  unit_price_egp: 1000,
  total_egp: 1000,
  ...fields,
});

const order = (fields: Partial<OrderRow>): OrderRow =>
  ({
    id: fields.order_number ?? 'o',
    order_number: '#1',
    channel: 'online',
    created_at: '2026-11-20T10:00:00Z',
    fulfillment_status: 'pending',
    payment_status: 'pending',
    payment_method: 'cod',
    cancelled_at: null,
    stage: 'to_ship',
    stage_since: '2026-11-20T10:00:00Z',
    items: [item({})],
    ...fields,
  }) as OrderRow;

describe('piecesByProduct', () => {
  it('puts each piece where its order is, and says whether it is paid', () => {
    const [hoodie] = piecesByProduct([
      order({ order_number: '#1', stage: 'to_ship', payment_status: 'paid' }),
      order({ order_number: '#2', stage: 'on_the_road', fulfillment_status: 'in_transit' }),
      order({ order_number: '#3', stage: 'delivered', fulfillment_status: 'delivered', items: [item({ quantity: 2, total_egp: 2000 })] }),
    ]);

    expect(hoodie!.counts).toEqual({ here: 1, road: 1, customer: 2, returning: 0, back: 0 });
    expect(hoodie!.out).toBe(4);
    expect(hoodie!.pieces.map((p) => [p.order.order_number, p.state, p.paid])).toEqual([
      ['#1', 'here', true],
      ['#2', 'road', false],
      ['#3', 'customer', false],
    ]);
    // Owed: the courier parcel and the two delivered pieces, not the paid one.
    expect(hoodie!.unpaidValue).toBe(3000);
  });

  it('splits a line the customer kept part of: kept, on its way back, back on the shelf', () => {
    const [hoodie] = piecesByProduct([
      order({
        order_number: '#9',
        stage: 'delivered',
        fulfillment_status: 'delivered',
        items: [item({ quantity: 4, total_egp: 4000, returned: 1, coming_back: 1 })],
      }),
    ]);

    expect(hoodie!.counts).toEqual({ here: 0, road: 0, customer: 2, returning: 1, back: 1 });
    // Home again is not out; only the two kept pieces are still owed for.
    expect(hoodie!.out).toBe(3);
    expect(hoodie!.unpaidValue).toBe(2000);
  });

  it('a refused parcel on its way back owes nothing; cancelled orders are left out', () => {
    const groups = piecesByProduct([
      order({ order_number: '#5', stage: 'back', fulfillment_status: 'return_in_transit' }),
      order({ order_number: '#6', stage: 'cancelled', cancelled_at: '2026-11-21T00:00:00Z' }),
    ]);

    expect(groups).toHaveLength(1);
    expect(groups[0]!.counts.returning).toBe(1);
    expect(groups[0]!.unpaidValue).toBe(0);
  });

  it('one row per product, the most pieces out first', () => {
    const groups = piecesByProduct([
      order({ order_number: '#1', items: [item({ title: 'Cargo Pants', sku: 'CP-L' })] }),
      order({ order_number: '#2', items: [item({}), item({ sku: 'LH-L', variant_title: 'L' })] }),
    ]);

    expect(groups.map((g) => [g.title, g.out])).toEqual([
      ['Leather Hoodie', 2],
      ['Cargo Pants', 1],
    ]);
  });
});
