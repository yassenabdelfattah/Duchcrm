/**
 * One product before restocking (the owner, 2026-12-19): over a period, how
 * many pieces each size sold and for how much, how many came back and why,
 * what is left now, and every piece that had a defect.
 *
 * Sold is what was ordered in the period less what came back from those same
 * orders, whenever it came back, so a return never lands in another period's
 * sales. Orders still out with the courier count as sold until they return.
 */

export interface CheckSale {
  order_id: string;
  order_number: string;
  variant_id: string | null;
  quantity: number;
  net_egp: number;
}

export interface CheckReturn {
  return_line_id: string;
  order_id: string;
  order_number: string;
  variant_id: string | null;
  quantity: number;
  value_egp: number;
  reason: string | null;
  return_type: string;
  returned_on: string;
}

/** What the warehouse found on a return line when it came in. */
export interface CheckReturnCondition {
  id: string;
  quantity_damaged: number;
  condition_note: string | null;
}

/** A piece taken out of stock as damaged (for repair, or written off). */
export interface CheckDamagedOut {
  variant_id: string;
  quantity: number;
  quantity_returned: number;
  taken_on: string;
  note: string | null;
}

export interface CheckVariant {
  variant_id: string;
  label: string;
  left: number;
}

export interface SizeLine {
  variant_id: string;
  label: string;
  ordered: number;
  returned: number;
  sold: number;
  money: number;
  left: number;
  defects: number;
}

export type DefectKind = 'customer' | 'arrived_damaged' | 'from_stock';

export interface Defect {
  kind: DefectKind;
  on: string;
  variant_id: string | null;
  label: string;
  quantity: number;
  note: string | null;
  order_number: string | null;
  /** From stock only: how many came back fixed. */
  back: number | null;
}

export interface ProductCheck {
  sizes: SizeLine[];
  totals: Omit<SizeLine, 'variant_id' | 'label'>;
  /** Why pieces came back, most first. */
  reasons: { reason: string; quantity: number }[];
  defects: Defect[];
}

const round = (value: number) => Math.round(value * 100) / 100;

export function inRange(day: string, from: string, to: string): boolean {
  return (!from || day >= from) && (!to || day <= to);
}

export function productCheck(input: {
  variants: CheckVariant[];
  sales: CheckSale[];
  /** Every return of the product; the ones from the period's orders are used. */
  returns: CheckReturn[];
  conditions: CheckReturnCondition[];
  damagedOut: CheckDamagedOut[];
  from: string;
  to: string;
}): ProductCheck {
  const { variants, sales, returns, conditions, damagedOut, from, to } = input;
  const label = new Map(variants.map((v) => [v.variant_id, v.label]));
  const lines = new Map<string, SizeLine>(
    variants.map((v) => [
      v.variant_id,
      { variant_id: v.variant_id, label: v.label, ordered: 0, returned: 0, sold: 0, money: 0, left: v.left, defects: 0 },
    ]),
  );
  const line = (id: string | null) => (id ? lines.get(id) : undefined);

  for (const sale of sales) {
    const row = line(sale.variant_id);
    if (!row) continue;
    row.ordered += sale.quantity;
    row.money += Number(sale.net_egp);
  }

  const periodOrders = new Set(sales.map((sale) => sale.order_id));
  const reasons = new Map<string, number>();
  for (const back of returns) {
    if (!periodOrders.has(back.order_id)) continue;
    const row = line(back.variant_id);
    if (!row) continue;
    row.returned += back.quantity;
    row.money -= Number(back.value_egp);
    const why = back.return_type === 'exchange' && !back.reason ? 'exchange' : (back.reason ?? 'unknown');
    reasons.set(why, (reasons.get(why) ?? 0) + back.quantity);
  }

  // Defects are counted when they happened, whatever order they came from.
  const condition = new Map(conditions.map((c) => [c.id, c]));
  const defects: Defect[] = [];
  for (const back of returns) {
    if (!inRange(back.returned_on, from, to)) continue;
    const found = condition.get(back.return_line_id);
    const damaged = found?.quantity_damaged ?? 0;
    const faulty = back.reason === 'faulty';
    if (!faulty && damaged <= 0) continue;
    defects.push({
      kind: faulty ? 'customer' : 'arrived_damaged',
      on: back.returned_on,
      variant_id: back.variant_id,
      label: (back.variant_id && label.get(back.variant_id)) || '',
      quantity: faulty ? Math.max(back.quantity, damaged) : damaged,
      note: found?.condition_note ?? null,
      order_number: back.order_number,
      back: null,
    });
  }
  for (const out of damagedOut) {
    if (!inRange(out.taken_on, from, to)) continue;
    defects.push({
      kind: 'from_stock',
      on: out.taken_on,
      variant_id: out.variant_id,
      label: label.get(out.variant_id) ?? '',
      quantity: out.quantity,
      note: out.note,
      order_number: null,
      back: out.quantity_returned,
    });
  }
  defects.sort((a, b) => b.on.localeCompare(a.on));
  for (const defect of defects) {
    const row = line(defect.variant_id);
    if (row) row.defects += defect.quantity;
  }

  const sizes = [...lines.values()].map((row) => ({ ...row, sold: row.ordered - row.returned, money: round(row.money) }));
  const totals = sizes.reduce(
    (sum, row) => ({
      ordered: sum.ordered + row.ordered,
      returned: sum.returned + row.returned,
      sold: sum.sold + row.sold,
      money: round(sum.money + row.money),
      left: sum.left + row.left,
      defects: sum.defects + row.defects,
    }),
    { ordered: 0, returned: 0, sold: 0, money: 0, left: 0, defects: 0 },
  );

  return {
    sizes,
    totals,
    reasons: [...reasons.entries()].map(([reason, quantity]) => ({ reason, quantity })).sort((a, b) => b.quantity - a.quantity),
    defects,
  };
}

export interface CombinedCheck {
  totals: ProductCheck['totals'];
  /** One size across every product, so L of all colours reads as one line. */
  bySize: Omit<SizeLine, 'variant_id'>[];
  reasons: ProductCheck['reasons'];
  /** Every defect, with the product it is on. */
  defects: (Defect & { product: string })[];
}

/** Several products at once (black, grey and brown together, 2026-12-19). */
export function combineChecks(checks: { title: string; check: ProductCheck }[]): CombinedCheck {
  const zero = { ordered: 0, returned: 0, sold: 0, money: 0, left: 0, defects: 0 };
  const add = <T extends typeof zero>(sum: T, row: typeof zero): T => ({
    ...sum,
    ordered: sum.ordered + row.ordered,
    returned: sum.returned + row.returned,
    sold: sum.sold + row.sold,
    money: round(sum.money + row.money),
    left: sum.left + row.left,
    defects: sum.defects + row.defects,
  });

  let totals = { ...zero };
  const sizes = new Map<string, Omit<SizeLine, 'variant_id'>>();
  const reasons = new Map<string, number>();
  const defects: CombinedCheck['defects'] = [];
  for (const { title, check } of checks) {
    totals = add(totals, check.totals);
    for (const row of check.sizes) {
      const key = row.label;
      sizes.set(key, add(sizes.get(key) ?? { label: key, ...zero }, row));
    }
    for (const row of check.reasons) reasons.set(row.reason, (reasons.get(row.reason) ?? 0) + row.quantity);
    for (const defect of check.defects) defects.push({ ...defect, product: title });
  }
  defects.sort((a, b) => b.on.localeCompare(a.on));
  return {
    totals,
    bySize: [...sizes.values()],
    reasons: [...reasons.entries()].map(([reason, quantity]) => ({ reason, quantity })).sort((a, b) => b.quantity - a.quantity),
    defects,
  };
}
