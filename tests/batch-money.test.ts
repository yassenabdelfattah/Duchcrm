import { describe, expect, it } from 'vitest';
import { batchMoney, paidShare, readLedger, type LedgerMove, type MoneySale } from '../apps/dashboard/src/lib/batchMoney';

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

  it('does not sell the second batch a piece that was taken out of the first and never came back', () => {
    // One M from the factory, taken out for good; five more later; one sold after that.
    const batches = batchMoney({
      variants: [{ ...variants[0]!, left: 4 }],
      receipts: [
        { variant_id: 'm', on: '2026-09-27', quantity: 1 },
        { variant_id: 'm', on: '2026-12-14', quantity: 5 },
      ],
      sales: [sale('a', 'm', '2026-12-16', 0)],
      returns: [],
      others: [{ variant_id: 'm', on: '2026-11-09', quantity: -1 }],
    });
    expect(batches[0]?.totals).toMatchObject({ made: 1, paid: 0, moving: 0, stock: 0 });
    expect(batches[1]?.totals).toMatchObject({ made: 5, paid: 0, moving: 1, stock: 4 });
  });

  it('puts a piece found in a count with the batch there was', () => {
    const [batch] = batchMoney({
      variants: [{ ...variants[0]!, left: 0 }],
      receipts: [{ variant_id: 'm', on: '2026-09-27', quantity: 1 }],
      sales: [sale('a', 'm', '2026-10-01', 1), sale('b', 'm', '2026-11-10', 1)],
      returns: [],
      others: [{ variant_id: 'm', on: '2026-11-09', quantity: 1 }],
    });
    expect(batch?.totals).toMatchObject({ made: 1, paid: 2, received: 3000 });
  });

  it('keeps a found piece on the shelf of the batch its count named', () => {
    const others = (batch?: number) => [{ variant_id: 'm', on: '2026-12-22', quantity: 1, ...(batch ? { batch } : {}) }];
    const input = {
      variants: [{ ...variants[0]!, left: 1 }],
      receipts: [
        { variant_id: 'm', on: '2026-09-27', quantity: 1 },
        { variant_id: 'm', on: '2026-12-14', quantity: 5 },
      ],
      sales: [sale('a', 'm', '2026-10-01', 1), { ...sale('b', 'm', '2026-12-16', 1), quantity: 5, net_egp: 7500 }],
      returns: [],
    };
    const named = batchMoney({ ...input, others: others(1) });
    expect(named.map((batch) => batch.totals.stock)).toEqual([1, 0]);
    const unnamed = batchMoney({ ...input, others: others() });
    expect(unnamed.map((batch) => batch.totals.stock)).toEqual([0, 1]);
  });

  it('takes pieces a count says were never in a batch off it from the start', () => {
    // Three entered in September, two of them never there; the December sale is of the second batch.
    const input = {
      variants: [{ ...variants[0]!, left: 4 }],
      receipts: [
        { variant_id: 'm', on: '2026-09-27', quantity: 3 },
        { variant_id: 'm', on: '2026-12-14', quantity: 5 },
      ],
      sales: [sale('a', 'm', '2026-10-01', 1), sale('b', 'm', '2026-12-16', 0)],
      returns: [],
    };
    const named = batchMoney({ ...input, others: [{ variant_id: 'm', on: '2026-12-23', quantity: -2, batch: 1 }] });
    expect(named.map((batch) => [batch.totals.paid, batch.totals.moving])).toEqual([[1, 0], [0, 1]]);
    expect(named.map((batch) => batch.totals.made)).toEqual([1, 5]);
    const unnamed = batchMoney({ ...input, others: [{ variant_id: 'm', on: '2026-12-23', quantity: -2 }] });
    expect(unnamed.map((batch) => [batch.totals.paid, batch.totals.moving])).toEqual([[1, 1], [0, 0]]);
    expect(unnamed.map((batch) => batch.totals.made)).toEqual([3, 5]);
  });
});

describe('batchMoney, with the batches as told', () => {
  it('keeps a receipt long after the last in the batch that is running', () => {
    // The second batch was said to start on 14 December; 29 December is fifteen days on.
    const input = {
      variants: [{ ...variants[0]!, left: 60 }],
      receipts: [
        { variant_id: 'm', on: '2026-09-27', quantity: 10 },
        { variant_id: 'm', on: '2026-10-27', quantity: 1 },
        { variant_id: 'm', on: '2026-12-14', quantity: 21 },
        { variant_id: 'm', on: '2026-12-29', quantity: 59 },
      ],
      sales: [],
      returns: [],
    };
    const told = batchMoney({ ...input, batchStarts: ['2026-12-14'] });
    expect(told.map((batch) => [batch.number, batch.from, batch.to, batch.totals.made])).toEqual([
      [1, '2026-09-27', '2026-10-27', 11],
      [2, '2026-12-14', '2026-12-29', 80],
    ]);
    // Worked out from the gaps, the same receipts made a third batch.
    expect(batchMoney(input).map((batch) => batch.totals.made)).toEqual([11, 21, 59]);
  });

  it('numbers a batch as it was said, when a product has nothing from the one before', () => {
    const [batch] = batchMoney({
      variants: [{ ...variants[0]!, left: 5 }],
      receipts: [{ variant_id: 'm', on: '2026-12-27', quantity: 5 }],
      sales: [],
      returns: [],
      batchStarts: ['2026-12-14'],
    });
    expect(batch?.number).toBe(2);
  });
});

describe('readLedger', () => {
  const move = (variant: string, delta: number, at: string, type: string, id: string, reason = 'adjustment'): LedgerMove => ({
    variant_id: variant,
    quantity_delta: delta,
    reason,
    reference_type: type,
    reference_id: id,
    at,
    on: at.slice(0, 10),
  });

  it('dates a size swapped into an old order from the day of the swap', () => {
    // Ordered an L in November; swapped for an M in December.
    const ledger = readLedger(
      [
        move('l', -1, '2026-11-24T10:00:00Z', 'order', 'a', 'store_sale'),
        move('l', 1, '2026-12-14T10:00:00Z', 'order', 'a'),
        move('m', -1, '2026-12-14T10:00:00Z', 'order', 'a'),
      ],
      [sale('a', 'm', '2026-11-24', 0)],
      (reference) => reference,
    );
    expect(ledger.sales).toEqual([sale('a', 'm', '2026-12-14', 0)]);
    expect(ledger.others).toEqual([]);
  });

  it('keeps the first day of a piece moved to another order the same day', () => {
    // Three sold in October on one order; in December two are rung again on their own order.
    const ledger = readLedger(
      [
        move('m', -3, '2026-10-18T10:00:00Z', 'order', 'a', 'store_sale'),
        move('m', 2, '2026-12-22T10:00:00Z', 'order', 'a'),
        move('m', -2, '2026-12-22T10:01:00Z', 'order', 'b', 'store_sale'),
        move('m', -1, '2026-12-22T11:00:00Z', 'order', 'c', 'store_sale'),
      ],
      [sale('a', 'm', '2026-10-18', 0), { ...sale('b', 'm', '2026-12-22', 1), quantity: 2 }, sale('c', 'm', '2026-12-22', 1)],
      (reference) => reference,
    );
    expect(ledger.sales).toEqual([
      sale('a', 'm', '2026-10-18', 0),
      { ...sale('b', 'm', '2026-10-18', 1), quantity: 2 },
      sale('c', 'm', '2026-12-22', 1),
    ]);
  });

  it('reads the batch of a found piece from the note of its count', () => {
    const found = { ...move('m', 1, '2026-12-22T10:00:00Z', 'stock_count', ''), note: 'Found in shop, batch 1' };
    const plain = { ...move('l', 1, '2026-12-22T10:00:00Z', 'stock_count', ''), note: 'جرد' };
    const ledger = readLedger([found, plain], [], (reference) => reference);
    expect(ledger.others).toEqual([
      { variant_id: 'm', on: '2026-12-22', quantity: 1, batch: 1 },
      { variant_id: 'l', on: '2026-12-22', quantity: 1 },
    ]);
  });

  it('finds a Shopify order by its Shopify id, and keeps the order day when the ledger is silent', () => {
    const ledger = readLedger(
      [move('m', -1, '2026-10-02T10:00:00Z', 'shopify_order', '555', 'online_order')],
      [sale('a', 'm', '2026-10-01', 1), sale('b', 'l', '2026-10-03', 1)],
      (reference) => (reference === '555' ? 'a' : undefined),
    );
    expect(ledger.sales.map((row) => row.placed_on)).toEqual(['2026-10-02', '2026-10-03']);
  });

  it('nets the pieces that moved without a sale by day', () => {
    const ledger = readLedger(
      [
        move('m', 5, '2026-12-16T11:00:00Z', 'stock_count', 'c'),
        move('m', -5, '2026-12-16T11:00:01Z', 'batch_correction', 'c'),
        move('m', 5, '2026-12-16T11:00:01Z', 'batch_correction', 'c', 'production_in'),
        move('l', -1, '2026-11-09T09:00:00Z', 'stock_out', 's', 'stock_out'),
      ],
      [],
      (reference) => reference,
    );
    expect(ledger.others).toEqual([{ variant_id: 'l', on: '2026-11-09', quantity: -1 }]);
  });
});
