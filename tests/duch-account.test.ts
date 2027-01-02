import { describe, expect, it } from 'vitest';
import { duchAccount, type AccountEntry } from '../apps/dashboard/src/lib/duchAccount';

const entry = (kind: AccountEntry['kind'], amount: number, day = '2026-12-31', settled: string | null = null): AccountEntry => ({
  id: `${kind}-${amount}-${day}`,
  kind,
  happened_on: day,
  description: kind,
  amount_egp: amount,
  settled_on: settled,
});

describe('duchAccount', () => {
  it('is the sales held and the gift money, less expenses not paid back', () => {
    const result = duchAccount({
      open: [{ amount_egp: 40000 }, { amount_egp: 340 }],
      entries: [entry('gift_money', 10000), entry('expense', 2000), entry('expense', 940), entry('expense', 300, '2026-12-20', '2026-12-28')],
      handovers: [],
      counts: [{ id: 'c', counted_on: '2027-01-02', amount_egp: 55810, note: null, created_at: '2027-01-02T10:00:00Z' }],
    });
    expect(result.sales).toBe(40340);
    expect(result.giftLeft).toBe(10000);
    expect(result.expensesOwed).toBe(2940);
    expect(result.expected).toBe(47400);
    expect(result.extra).toBe(8410);
  });

  it('takes a handover\'s gift share out of the gift money, but not one from before it came', () => {
    const result = duchAccount({
      open: [],
      entries: [entry('gift_money', 10000)],
      handovers: [
        { closed_at: '2026-12-28T12:00:00Z', gift_fund_egp: 5300 },
        { closed_at: '2027-01-05T12:00:00Z', gift_fund_egp: 1400 },
      ],
      counts: [],
    });
    expect(result.giftUsed).toBe(1400);
    expect(result.giftLeft).toBe(8600);
    expect(result.extra).toBeNull();
  });

  it('reads the latest count', () => {
    const result = duchAccount({
      open: [{ amount_egp: 100 }],
      entries: [],
      handovers: [],
      counts: [
        { id: 'a', counted_on: '2027-01-01', amount_egp: 50, note: null, created_at: '2027-01-01T10:00:00Z' },
        { id: 'b', counted_on: '2027-01-03', amount_egp: 120, note: null, created_at: '2027-01-03T10:00:00Z' },
      ],
    });
    expect(result.extra).toBe(20);
  });
});
