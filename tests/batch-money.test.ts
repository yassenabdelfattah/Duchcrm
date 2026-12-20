import { describe, expect, it } from 'vitest';
import { batchMoney, paidShare, type MoneySale } from '../apps/dashboard/src/lib/batchMoney';

const variants = [
  { variant_id: 'm', product: 'Black', size: 'M', left: 0, price: 1500 },
  { variant_id: 'l', product: 'Black', size: 'L', left: 0, price: 1500 },
];

const sale = (order: string, variant: string, on: string, share: number, net = 1500, quantity = 1): MoneySale => ({
  order_id: order,
  variant_id: variant,
  quantity,
  net_egp: net,
  placed_on: on,
  paidShare: share,
});

describe('paidShare', () => {
  it('is all or nothing for an ordinary order', () => {
    expect(paidShare({ payment_status: 'paid', exchange_for_order_id: null, discount_egp: 0, total_egp: 1500 }, undefined)).toBe(1);
    expect(paidShare({ payment_status: 'pending', exchange_for_order_id: null, discount_egp: 0, total_egp: 1500 }, undefined)).toBe(0);
  });

  it('counts an even exchange as paid when the first order was paid', () => {
    const swap = { payment_status: 'pending', exchange_for_order_id: 'a', discount_egp: 1500, total_egp: 0 };
    expect(paidShare(swap, { payment_status: 'paid' })).toBe(1);
    expect(paidShare(swap, { payment_status: 'pending' })).toBe(0);
  });

  it('splits an exchange with money on top', () => {
    const swap = { payment_status: 'pending', exchange_for_order_id: 'a', discount_egp: 1500, total_egp: 500 };
    expect(paidShare(swap, { payment_status: 'paid' })).toBe(0.75);
    expect(paidShare({ ...swap, payment_status: 'paid' }, { payment_status: 'paid' })).toBe(1);
  });
});

describe('batchMoney', () => {
  it('splits a batch into paid, still moving and in stock', () => {
    const [batch] = batchMoney({
      variants: [{ ...variants[0]!, left: 1 }],
      receipts: [{ variant_id: 'm', on: '2026-09-27', quantity: 4 }],
      sales: [sale('a', 'm', '2026-10-01', 1, 1300), sale('b', 'm', '2026-10-02', 0)],
      returns: [],
    });
    expect(batch?.totals).toEqual({ made: 4, paid: 1, received: 1300, moving: 1, toCome: 1500, comingBack: 0, stock: 1, stockValue: 1500 });
  });

  it('gives sales to the oldest batch and the shelf to the newest', () => {
    const batches = batchMoney({
      variants: [{ ...variants[0]!, left: 4 }],
      receipts: [
        { variant_id: 'm', on: '2026-09-27', quantity: 2 },
        { variant_id: 'm', on: '2026-12-16', quantity: 5 },
      ],
      sales: [sale('a', 'm', '2026-10-01', 1), sale('b', 'm', '2026-12-17', 1), sale('c', 'm', '2026-12-18', 1)],
      returns: [],
    });
    expect(batches.map((b) => [b.from, b.totals.paid, b.totals.stock])).toEqual([
      ['2026-09-27', 2, 0],
      ['2026-12-16', 1, 4],
    ]);
  });

  it('keeps receipts within two weeks in one batch', () => {
    const batches = batchMoney({
      variants,
      receipts: [
        { variant_id: 'l', on: '2026-12-14', quantity: 1 },
        { variant_id: 'm', on: '2026-12-16', quantity: 5 },
      ],
      sales: [],
      returns: [],
    });
    expect(batches).toHaveLength(1);
    expect(batches[0]?.totals.made).toBe(6);
  });

  it('adds a few pieces received on their own to the batch before', () => {
    const batches = batchMoney({
      variants,
      receipts: [
        { variant_id: 'm', on: '2026-09-27', quantity: 20 },
        { variant_id: 'm', on: '2026-10-27', quantity: 1 },
        { variant_id: 'l', on: '2026-12-16', quantity: 20 },
      ],
      sales: [],
      returns: [],
    });
    expect(batches.map((b) => [b.from, b.to, b.totals.made])).toEqual([
      ['2026-09-27', '2026-10-27', 21],
      ['2026-12-16', '2026-12-16', 20],
    ]);
  });

  it('counts pieces sold beyond the batch (found in stock counts) in the batch they were sold from', () => {
    const batches = batchMoney({
      variants,
      receipts: [
        { variant_id: 'm', on: '2026-09-27', quantity: 1 },
        { variant_id: 'm', on: '2026-12-16', quantity: 5 },
      ],
      sales: [sale('a', 'm', '2026-10-01', 1), sale('b', 'm', '2026-11-01', 1), sale('c', 'm', '2026-12-17', 1)],
      returns: [],
    });
    expect(batches.map((b) => [b.totals.made, b.totals.paid])).toEqual([
      [1, 2],
      [5, 1],
    ]);
  });

  it('takes a return off the sale and shows it coming back until it is checked in', () => {
    const run = (received: boolean) =>
      batchMoney({
        variants: [{ ...variants[0]!, left: received ? 1 : 0 }],
        receipts: [{ variant_id: 'm', on: '2026-09-27', quantity: 1 }],
        sales: [sale('a', 'm', '2026-10-01', 1)],
        returns: [{ order_id: 'a', variant_id: 'm', quantity: 1, returned_on: '2026-10-05', received }],
      })[0]?.totals;
    expect(run(false)).toMatchObject({ paid: 0, received: 0, comingBack: 1, stock: 0 });
    expect(run(true)).toMatchObject({ paid: 0, received: 0, comingBack: 0, stock: 1 });
  });

  it('moves the money with an exchange', () => {
    // Paid for an M, swapped for an L: the M is back on the shelf, the L is paid.
    const [batch] = batchMoney({
      variants: [
        { ...variants[0]!, left: 1 },
        { ...variants[1]!, left: 0 },
      ],
      receipts: [
        { variant_id: 'm', on: '2026-09-27', quantity: 1 },
        { variant_id: 'l', on: '2026-09-27', quantity: 1 },
      ],
      sales: [
        sale('a', 'm', '2026-10-01', 1),
        sale('b', 'l', '2026-10-05', paidShare({ payment_status: 'pending', exchange_for_order_id: 'a', discount_egp: 1500, total_egp: 0 }, { payment_status: 'paid' })),
      ],
      returns: [{ order_id: 'a', variant_id: 'm', quantity: 1, returned_on: '2026-10-05', received: true }],
    });
    expect(batch?.totals).toMatchObject({ made: 2, paid: 1, received: 1500, moving: 0, stock: 1 });
    expect(batch?.lines.find((line) => line.size === 'L')).toMatchObject({ paid: 1, received: 1500 });
  });
});
