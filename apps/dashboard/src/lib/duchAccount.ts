import { cairoDate, toPiastres } from '@duch/shared';

/**
 * What should be in the Duch account (the owner, 2027-01-02): the sales
 * money held until a handover, and what is left of the gift money the
 * accountant gave, less the expenses paid out of it that he has not paid
 * back. Beside it, what was actually found there - the difference is what
 * still needs explaining.
 */

export interface AccountEntry {
  id: string;
  kind: 'gift_money' | 'expense';
  happened_on: string;
  description: string;
  amount_egp: number;
  settled_on: string | null;
}

export interface AccountCount {
  id: string;
  counted_on: string;
  amount_egp: number;
  note: string | null;
  created_at: string;
}

export interface AccountInput {
  /** v_handover_open: every row of money in that is on no handover. */
  open: { amount_egp: number }[];
  entries: AccountEntry[];
  /** Closed handovers: each took its gift share out of the gift money. */
  handovers: { closed_at: string; gift_fund_egp?: number | null }[];
  counts: AccountCount[];
}

export function duchAccount({ open, entries, handovers, counts }: AccountInput) {
  const sum = (values: number[]) => toPiastres(values.reduce((total, value) => total + Number(value), 0));
  const sales = sum(open.map((row) => row.amount_egp));

  const gifts = entries.filter((entry) => entry.kind === 'gift_money');
  const giftIn = sum(gifts.map((entry) => entry.amount_egp));
  // A handover from before any gift money was recorded took nothing from it.
  const since = gifts.reduce<string | null>((first, entry) => (first === null || entry.happened_on < first ? entry.happened_on : first), null);
  const giftUsed =
    since === null
      ? 0
      : sum(handovers.filter((row) => cairoDate(row.closed_at) >= since).map((row) => Number(row.gift_fund_egp ?? 0)));
  const giftLeft = toPiastres(giftIn - giftUsed);

  const owed = entries.filter((entry) => entry.kind === 'expense' && !entry.settled_on);
  const expensesOwed = sum(owed.map((entry) => entry.amount_egp));

  const expected = toPiastres(sales + giftLeft - expensesOwed);
  const latest = [...counts].sort((a, b) => b.counted_on.localeCompare(a.counted_on) || b.created_at.localeCompare(a.created_at))[0] ?? null;
  return {
    sales,
    giftIn,
    giftUsed,
    giftLeft,
    expensesOwed,
    expected,
    counted: latest,
    /** More in the account than the CRM can explain (or, below zero, less). */
    extra: latest ? toPiastres(Number(latest.amount_egp) - expected) : null,
  };
}
