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
  /** The gift share of the handover still open: owed, and still in the account. */
  giftOwed?: number;
  counts: AccountCount[];
}

/** One lot of gift money, and what has come out of it. */
export interface GiftPool {
  entry: AccountEntry;
  /** Already paid to the accountant with closed handovers. */
  paid: number;
  /** Owed with the open handover; still in the account. */
  owed: number;
  /** Free: neither paid nor owed. */
  left: number;
}

export function duchAccount({ open, entries, handovers, giftOwed = 0, counts }: AccountInput) {
  const sum = (values: number[]) => toPiastres(values.reduce((total, value) => total + Number(value), 0));
  const sales = sum(open.map((row) => row.amount_egp));

  // Oldest first: gifts come out of the earliest gift money that still has
  // any (the owner, 2027-01-02: December's gifts are paid from December's
  // money, and January's stays whole until that runs out).
  const gifts = entries
    .filter((entry) => entry.kind === 'gift_money')
    .sort((a, b) => a.happened_on.localeCompare(b.happened_on) || a.id.localeCompare(b.id));
  const giftIn = sum(gifts.map((entry) => entry.amount_egp));
  // A handover from before any gift money was recorded took nothing from it.
  const since = gifts[0]?.happened_on ?? null;
  const giftUsed =
    since === null
      ? 0
      : sum(handovers.filter((row) => cairoDate(row.closed_at) >= since).map((row) => Number(row.gift_fund_egp ?? 0)));
  const owedNow = since === null ? 0 : toPiastres(Number(giftOwed));

  let toPay = giftUsed;
  let toOwe = owedNow;
  const pools: GiftPool[] = gifts.map((entry, index) => {
    const last = index === gifts.length - 1;
    const amount = Number(entry.amount_egp);
    // What the money does not cover lands on the last lot, below zero.
    const paid = last ? toPay : Math.min(toPay, amount);
    toPay = toPiastres(toPay - paid);
    const owed = last ? toOwe : Math.min(toOwe, toPiastres(amount - paid));
    toOwe = toPiastres(toOwe - owed);
    return { entry, paid: toPiastres(paid), owed: toPiastres(owed), left: toPiastres(amount - paid - owed) };
  });

  /** Still in the account: what came, less what closed handovers took. */
  const giftHeld = toPiastres(giftIn - giftUsed);
  const giftLeft = toPiastres(giftHeld - owedNow);

  const owed = entries.filter((entry) => entry.kind === 'expense' && !entry.settled_on);
  const expensesOwed = sum(owed.map((entry) => entry.amount_egp));

  const expected = toPiastres(sales + giftHeld - expensesOwed);
  const latest = [...counts].sort((a, b) => b.counted_on.localeCompare(a.counted_on) || b.created_at.localeCompare(a.created_at))[0] ?? null;
  return {
    sales,
    giftIn,
    giftUsed,
    giftOwed: owedNow,
    giftHeld,
    giftLeft,
    pools,
    expensesOwed,
    expected,
    counted: latest,
    /** More in the account than the CRM can explain (or, below zero, less). */
    extra: latest ? toPiastres(Number(latest.amount_egp) - expected) : null,
  };
}
