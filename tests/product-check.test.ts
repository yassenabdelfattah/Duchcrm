import { describe, expect, it } from 'vitest';
import { NO_FIGURES, productCheck } from '../apps/dashboard/src/lib/productCheck';

const variants = [
  { variant_id: 'L', sku: 'P-L', label: 'L', left: 4, price: 1500 },
  { variant_id: 'XL', sku: 'P-XL', label: 'XL', left: 0, price: 1500 },
];

const sale = (order: string, variant: string, quantity = 1, net = 1500) => ({
  order_id: order,
  order_number: `#${order}`,
  variant_id: variant,
  quantity,
  net_egp: net,
});

describe('productCheck', () => {
  it('counts sold as ordered less what came back from those orders, size by size', () => {
    const check = productCheck({
      variants,
      sales: [sale('1', 'L'), sale('2', 'L'), sale('3', 'XL', 2, 2800)],
      returns: [
        { return_line_id: 'r1', order_id: '2', order_number: '#2', variant_id: 'L', quantity: 1, value_egp: 1500, reason: 'wrong_size', return_type: 'refusal', returned_on: '2026-12-10' },
        // From an order outside the period: not this period's return.
        { return_line_id: 'r2', order_id: '9', order_number: '#9', variant_id: 'XL', quantity: 1, value_egp: 1500, reason: 'no_response', return_type: 'refusal', returned_on: '2026-12-10' },
      ],
      conditions: [],
      damagedOut: [],
      from: '',
      to: '',
    });
    expect(check.sizes).toEqual([
      { ...NO_FIGURES, variant_id: 'L', label: 'L', ordered: 2, returned: 1, sold: 1, money: 1500, left: 4, leftValue: 6000 },
      { ...NO_FIGURES, variant_id: 'XL', label: 'XL', ordered: 2, returned: 0, sold: 2, money: 2800 },
    ]);
    expect(check.totals).toEqual({ ...NO_FIGURES, ordered: 4, returned: 1, sold: 3, money: 4300, left: 4, leftValue: 6000 });
    expect(check.reasons).toEqual([{ reason: 'wrong_size', quantity: 1 }]);
  });

  it('lists every defect within the dates: faulty, came back damaged, taken out of stock', () => {
    const check = productCheck({
      variants,
      sales: [sale('1', 'L')],
      returns: [
        { return_line_id: 'f', order_id: '1', order_number: '#1', variant_id: 'L', quantity: 1, value_egp: 1500, reason: 'faulty', return_type: 'refusal', returned_on: '2026-12-05' },
        { return_line_id: 'd', order_id: '7', order_number: '#7', variant_id: 'XL', quantity: 2, value_egp: 3000, reason: 'refused_after_inspection', return_type: 'refusal', returned_on: '2026-12-06' },
        { return_line_id: 'old', order_id: '8', order_number: '#8', variant_id: 'XL', quantity: 1, value_egp: 1500, reason: 'faulty', return_type: 'refusal', returned_on: '2026-10-01' },
      ],
      conditions: [{ id: 'd', quantity_damaged: 1, condition_note: 'zip broken' }],
      damagedOut: [
        { variant_id: 'L', quantity: 2, quantity_returned: 1, taken_on: '2026-12-07', note: 'تصليح' },
        { variant_id: 'XL', quantity: 1, quantity_returned: 0, taken_on: '2026-11-01', note: null },
      ],
      from: '2026-12-01',
      to: '2026-12-31',
    });
    // Still at the factory first, even from before the dates; then the newest.
    expect(check.defects.map((d) => [d.kind, d.label, d.quantity, d.stillAway])).toEqual([
      ['from_stock', 'L', 2, 1],
      ['from_stock', 'XL', 1, 1],
      ['arrived_damaged', 'XL', 1, 0],
      ['customer', 'L', 1, 0],
    ]);
    // Counted as defects only within the dates ...
    expect(check.sizes.map((s) => s.defects)).toEqual([3, 1]);
    // ... but what is at the factory right now is counted whatever the dates, at its selling price.
    expect([check.totals.atFactory, check.totals.atFactoryValue]).toEqual([2, 3000]);
  });

  it('does not count a damaged piece given up on, or one back, as at the factory', () => {
    const check = productCheck({
      variants,
      sales: [],
      returns: [],
      conditions: [],
      damagedOut: [
        { variant_id: 'L', quantity: 2, quantity_returned: 2, taken_on: '2026-12-07', note: null, open: false },
        { variant_id: 'XL', quantity: 1, quantity_returned: 0, taken_on: '2026-12-07', note: null, open: false },
      ],
      from: '',
      to: '',
    });
    expect(check.totals.atFactory).toBe(0);
  });
});

describe('combineChecks', () => {
  it('adds products together, size by size, keeping which product each defect is on', async () => {
    const { combineChecks } = await import('../apps/dashboard/src/lib/productCheck');
    const one = (left: number, defects = 0) =>
      productCheck({
        variants: [{ variant_id: 'L', sku: 'P-L', label: 'L', left, price: 1500 }],
        sales: [sale('1', 'L')],
        returns: [],
        conditions: [],
        damagedOut: defects ? [{ variant_id: 'L', quantity: defects, quantity_returned: defects, taken_on: '2026-12-01', note: null }] : [],
        from: '',
        to: '',
      });
    const combined = combineChecks([
      { title: 'Black', check: one(2) },
      { title: 'Grey', check: one(0, 3) },
    ]);
    expect(combined.totals).toEqual({ ...NO_FIGURES, ordered: 2, sold: 2, money: 3000, left: 2, leftValue: 3000, defects: 3 });
    expect(combined.bySize).toEqual([{ ...NO_FIGURES, label: 'L', ordered: 2, sold: 2, money: 3000, left: 2, leftValue: 3000, defects: 3 }]);
    expect(combined.defects.map((d) => [d.product, d.quantity])).toEqual([['Grey', 3]]);
  });
});

describe('right now', () => {
  it('splits unfinished orders into to ship, on the way and delivered not paid, with their value', () => {
    const check = productCheck({
      variants,
      sales: [],
      returns: [],
      conditions: [],
      damagedOut: [],
      openOrders: [
        { stage: 'to_ship', payment_status: 'pending', items: [{ sku: 'P-L', quantity: 1, total_egp: 1500 }] },
        { stage: 'on_the_road', payment_status: 'pending', items: [{ sku: 'P-L', quantity: 2, total_egp: 2800 }, { sku: 'OTHER', quantity: 1, total_egp: 900 }] },
        // Two delivered, one of them refused and on its way back.
        { stage: 'delivered', payment_status: 'pending', items: [{ sku: 'P-XL', quantity: 2, total_egp: 3000, coming_back: 1 }] },
        // Delivered and paid: nothing waiting.
        { stage: 'delivered', payment_status: 'paid', items: [{ sku: 'P-XL', quantity: 1, total_egp: 1500 }] },
      ],
      from: '',
      to: '',
    });
    const { toShip, toShipValue, road, roadValue, payLater, payLaterValue, left, leftValue } = check.totals;
    expect({ toShip, toShipValue, road, roadValue, payLater, payLaterValue, left, leftValue }).toEqual({
      toShip: 1,
      toShipValue: 1500,
      road: 2,
      roadValue: 2800,
      payLater: 1,
      payLaterValue: 1500,
      left: 4,
      leftValue: 6000,
    });
  });
});

describe('paid', () => {
  it('counts the money we have, less what came back from paid orders', () => {
    const check = productCheck({
      variants,
      sales: [
        { ...sale('1', 'L', 2, 3000), paid: true },
        sale('2', 'L'),
      ],
      returns: [
        { return_line_id: 'r', order_id: '1', order_number: '#1', variant_id: 'L', quantity: 1, value_egp: 1500, reason: 'wrong_size', return_type: 'refusal', returned_on: '2026-12-10' },
      ],
      conditions: [],
      damagedOut: [],
      from: '',
      to: '',
    });
    const { sold, money, paid, paidMoney } = check.totals;
    expect({ sold, money, paid, paidMoney }).toEqual({ sold: 2, money: 3000, paid: 1, paidMoney: 1500 });
  });
});

describe('batchCheck', () => {
  it('sells the oldest batch first, returns go back to their batch, and the shelf is the newest', async () => {
    const { batchCheck } = await import('../apps/dashboard/src/lib/productCheck');
    const rows = batchCheck({
      // 2 left on the shelf now.
      variants: [{ variant_id: 'L', sku: 'P-L', label: 'L', left: 2, price: 1500 }],
      receipts: [
        { variant_id: 'L', on: '2026-09-27', quantity: 4 },
        // Two days apart: the same batch.
        { variant_id: 'L', on: '2026-12-14', quantity: 1 },
        { variant_id: 'L', on: '2026-12-16', quantity: 2 },
      ],
      sales: [
        { ...sale('a', 'L', 3, 4500), placed_on: '2026-10-01', paid: true },
        // Comes back faulty: its piece is on the shelf again, batch 1's.
        { ...sale('b', 'L', 1, 1500), placed_on: '2026-10-05' },
        // The last of batch 1, then batch 2's first piece (the rest came on the 16th).
        { ...sale('c', 'L', 2, 3000), placed_on: '2026-12-15', paid: true },
      ],
      returns: [
        { return_line_id: 'r', order_id: 'b', order_number: '#b', variant_id: 'L', quantity: 1, value_egp: 1500, reason: 'faulty', return_type: 'refusal', returned_on: '2026-10-10' },
      ],
      conditions: [],
      damagedOut: [],
    });
    expect(rows.map((r) => [r.number, r.from, r.to, r.made, r.sold, r.returned, r.money, r.paid, r.defects, r.left])).toEqual([
      [1, '2026-09-27', '2026-09-27', 4, 4, 1, 6000, 4, 1, 0],
      [2, '2026-12-14', '2026-12-16', 3, 1, 0, 1500, 1, 0, 2],
    ]);
  });

  it('says where the unpaid pieces of each batch are, and what the shelf is worth', async () => {
    const { batchCheck } = await import('../apps/dashboard/src/lib/productCheck');
    const [row] = batchCheck({
      variants: [{ variant_id: 'L', sku: 'P-L', label: 'L', left: 1, price: 1500 }],
      receipts: [{ variant_id: 'L', on: '2026-09-27', quantity: 5 }],
      sales: [
        { ...sale('a', 'L', 1, 1500), placed_on: '2026-10-01', paid: true, stage: 'delivered' },
        { ...sale('b', 'L', 1, 1400), placed_on: '2026-10-02', stage: 'to_ship' },
        { ...sale('c', 'L', 1, 1500), placed_on: '2026-10-03', stage: 'on_the_road' },
        { ...sale('d', 'L', 1, 1500), placed_on: '2026-10-04', stage: 'delivered' },
      ],
      returns: [],
      conditions: [],
      damagedOut: [],
    });
    const { paid, paidMoney, left, leftValue, toShip, toShipValue, road, roadValue, payLater, payLaterValue } = row!;
    expect({ paid, paidMoney, left, leftValue, toShip, toShipValue, road, roadValue, payLater, payLaterValue }).toEqual({
      paid: 1,
      paidMoney: 1500,
      left: 1,
      leftValue: 1500,
      toShip: 1,
      toShipValue: 1400,
      road: 1,
      roadValue: 1500,
      payLater: 1,
      payLaterValue: 1500,
    });
  });

  it('keeps what sold beyond every batch apart', async () => {
    const { batchCheck } = await import('../apps/dashboard/src/lib/productCheck');
    const rows = batchCheck({
      variants: [{ variant_id: 'L', sku: 'P-L', label: 'L', left: 0, price: 1500 }],
      receipts: [{ variant_id: 'L', on: '2026-09-27', quantity: 1 }],
      sales: [{ ...sale('a', 'L', 2, 3000), placed_on: '2026-10-01' }],
      returns: [],
      conditions: [],
      damagedOut: [],
    });
    expect(rows.map((r) => [r.number, r.made, r.sold])).toEqual([
      [1, 1, 1],
      [0, 0, 1],
    ]);
  });
});
