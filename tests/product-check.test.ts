import { describe, expect, it } from 'vitest';
import { productCheck } from '../apps/dashboard/src/lib/productCheck';

const variants = [
  { variant_id: 'L', label: 'L', left: 4 },
  { variant_id: 'XL', label: 'XL', left: 0 },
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
      { variant_id: 'L', label: 'L', ordered: 2, returned: 1, sold: 1, money: 1500, left: 4, defects: 0 },
      { variant_id: 'XL', label: 'XL', ordered: 2, returned: 0, sold: 2, money: 2800, left: 0, defects: 0 },
    ]);
    expect(check.totals).toEqual({ ordered: 4, returned: 1, sold: 3, money: 4300, left: 4, defects: 0 });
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
    expect(check.defects.map((d) => [d.kind, d.label, d.quantity, d.back])).toEqual([
      ['from_stock', 'L', 2, 1],
      ['arrived_damaged', 'XL', 1, null],
      ['customer', 'L', 1, null],
    ]);
    expect(check.sizes.map((s) => s.defects)).toEqual([3, 1]);
  });
});

describe('combineChecks', () => {
  it('adds products together, size by size, keeping which product each defect is on', async () => {
    const { combineChecks } = await import('../apps/dashboard/src/lib/productCheck');
    const one = (left: number, defects = 0) =>
      productCheck({
        variants: [{ variant_id: 'L', label: 'L', left }],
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
    expect(combined.totals).toEqual({ ordered: 2, returned: 0, sold: 2, money: 3000, left: 2, defects: 3 });
    expect(combined.bySize).toEqual([{ label: 'L', ordered: 2, returned: 0, sold: 2, money: 3000, left: 2, defects: 3 }]);
    expect(combined.defects.map((d) => [d.product, d.quantity])).toEqual([['Grey', 3]]);
  });
});
