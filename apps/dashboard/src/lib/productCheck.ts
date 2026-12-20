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
  /** The money for its order is with us. */
  paid?: boolean;
  /** Where its order is now: to_ship, on_the_road, delivered, back. */
  stage?: string;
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
  /** Who has it (the factory, usually). */
  taken_by?: string | null;
  /** Still waiting for it: not closed, not given up on. */
  open?: boolean;
}

export interface CheckVariant {
  variant_id: string;
  sku: string;
  label: string;
  left: number;
  /** Its selling price, to value what is on the shelf. */
  price: number;
}

/**
 * An order not finished yet, as v_order_list gives it: its lines carry how
 * many came back or are on their way back; the rest is where the order is.
 */
export interface CheckOpenOrder {
  stage: string;
  payment_status: string;
  items: { sku: string; quantity: number; total_egp: number; returned?: number; coming_back?: number }[] | null;
}

/** Every figure a size has; all of them add up across sizes and products. */
export interface Figures {
  ordered: number;
  returned: number;
  sold: number;
  money: number;
  /** Of those, the pieces whose money we have, and that money. */
  paid: number;
  paidMoney: number;
  defects: number;
  /** Right now, whatever the dates: on the shelf ... */
  left: number;
  leftValue: number;
  /** ... ordered and still here, not handed to the courier yet ... */
  toShip: number;
  toShipValue: number;
  /** ... with the courier or our driver ... */
  road: number;
  roadValue: number;
  /** ... delivered, the money not with us yet ... */
  payLater: number;
  payLaterValue: number;
  /** ... and taken out as damaged, not back yet (at the factory). */
  atFactory: number;
  atFactoryValue: number;
}

export interface SizeLine extends Figures {
  variant_id: string;
  label: string;
}

export const NO_FIGURES: Figures = {
  ordered: 0,
  returned: 0,
  sold: 0,
  money: 0,
  paid: 0,
  paidMoney: 0,
  defects: 0,
  left: 0,
  leftValue: 0,
  toShip: 0,
  toShipValue: 0,
  road: 0,
  roadValue: 0,
  payLater: 0,
  payLaterValue: 0,
  atFactory: 0,
  atFactoryValue: 0,
};

const MONEY_KEYS = new Set<keyof Figures>(['money', 'paidMoney', 'leftValue', 'toShipValue', 'roadValue', 'payLaterValue', 'atFactoryValue']);

export function addFigures<T extends Figures>(sum: T, row: Figures): T {
  const next = { ...sum };
  for (const key of Object.keys(NO_FIGURES) as (keyof Figures)[]) {
    const value = sum[key] + row[key];
    next[key] = MONEY_KEYS.has(key) ? round(value) : value;
  }
  return next;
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
  /** From stock only: how many are still away (at the factory), and with whom. */
  stillAway: number;
  takenBy: string | null;
}

export interface ProductCheck {
  sizes: SizeLine[];
  totals: Figures;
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
  /** Orders not finished yet, for what is on its way or not paid for. */
  openOrders?: CheckOpenOrder[];
  from: string;
  to: string;
}): ProductCheck {
  const { variants, sales, returns, conditions, damagedOut, from, to } = input;
  const label = new Map(variants.map((v) => [v.variant_id, v.label]));
  const lines = new Map<string, SizeLine>(
    variants.map((v) => [
      v.variant_id,
      { ...NO_FIGURES, variant_id: v.variant_id, label: v.label, left: v.left, leftValue: round(v.left * Number(v.price)) },
    ]),
  );
  const line = (id: string | null) => (id ? lines.get(id) : undefined);

  // Where the pieces of unfinished orders are right now.
  const bySku = new Map(variants.map((v) => [v.sku, v.variant_id]));
  for (const order of input.openOrders ?? []) {
    const paid = order.payment_status === 'paid';
    for (const item of order.items ?? []) {
      const row = line(bySku.get(item.sku) ?? null);
      const quantity = Number(item.quantity);
      if (!row || quantity <= 0) continue;
      const kept = quantity - Math.min(quantity, Number(item.returned ?? 0) + Number(item.coming_back ?? 0));
      if (kept <= 0) continue;
      const value = (Number(item.total_egp) * kept) / quantity;
      if (order.stage === 'to_ship') {
        row.toShip += kept;
        row.toShipValue = round(row.toShipValue + value);
      } else if (order.stage === 'on_the_road') {
        row.road += kept;
        row.roadValue = round(row.roadValue + value);
      } else if (order.stage === 'delivered' && !paid) {
        row.payLater += kept;
        row.payLaterValue = round(row.payLaterValue + value);
      }
    }
  }

  for (const sale of sales) {
    const row = line(sale.variant_id);
    if (!row) continue;
    row.ordered += sale.quantity;
    row.money += Number(sale.net_egp);
    if (sale.paid) {
      row.paid += sale.quantity;
      row.paidMoney += Number(sale.net_egp);
    }
  }

  const periodOrders = new Set(sales.map((sale) => sale.order_id));
  const paidOrders = new Set(sales.filter((sale) => sale.paid).map((sale) => sale.order_id));
  const reasons = new Map<string, number>();
  for (const back of returns) {
    if (!periodOrders.has(back.order_id)) continue;
    const row = line(back.variant_id);
    if (!row) continue;
    row.returned += back.quantity;
    row.money -= Number(back.value_egp);
    // Pieces of a paid order that came back were not paid for.
    if (paidOrders.has(back.order_id)) {
      row.paid -= back.quantity;
      row.paidMoney -= Number(back.value_egp);
    }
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
      stillAway: 0,
      takenBy: null,
    });
  }
  // Damaged and not back yet, whenever it went: that is right now.
  const price = new Map(variants.map((v) => [v.variant_id, Number(v.price)]));
  for (const out of damagedOut) {
    const away = out.open === false ? 0 : Math.max(out.quantity - out.quantity_returned, 0);
    const row = line(out.variant_id);
    if (row && away > 0) {
      row.atFactory += away;
      row.atFactoryValue = round(row.atFactoryValue + away * (price.get(out.variant_id) ?? 0));
    }
  }
  for (const out of damagedOut) {
    const away = out.open === false ? 0 : Math.max(out.quantity - out.quantity_returned, 0);
    // A piece still away is listed whatever the dates.
    if (!inRange(out.taken_on, from, to) && away === 0) continue;
    defects.push({
      kind: 'from_stock',
      on: out.taken_on,
      variant_id: out.variant_id,
      label: label.get(out.variant_id) ?? '',
      quantity: out.quantity,
      note: out.note,
      order_number: null,
      back: out.quantity_returned,
      stillAway: away,
      takenBy: out.taken_by ?? null,
    });
  }
  // Still away first, then the newest.
  defects.sort((a, b) => Number(b.stillAway > 0) - Number(a.stillAway > 0) || b.on.localeCompare(a.on));
  for (const defect of defects) {
    const row = line(defect.variant_id);
    if (row && inRange(defect.on, from, to)) row.defects += defect.quantity;
  }

  const sizes = [...lines.values()].map((row) => ({ ...row, sold: row.ordered - row.returned, money: round(row.money), paidMoney: round(row.paidMoney) }));
  const totals = sizes.reduce<Figures>((sum, row) => addFigures(sum, row), { ...NO_FIGURES });

  return {
    sizes,
    totals,
    reasons: [...reasons.entries()].map(([reason, quantity]) => ({ reason, quantity })).sort((a, b) => b.quantity - a.quantity),
    defects,
  };
}

export interface CombinedCheck {
  totals: Figures;
  /** One size across every product, so L of all colours reads as one line. */
  bySize: (Figures & { label: string })[];
  reasons: ProductCheck['reasons'];
  /** Every defect, with the product it is on. */
  defects: (Defect & { product: string })[];
}

/** Several products at once (black, grey and brown together, 2026-12-19). */
export function combineChecks(checks: { title: string; check: ProductCheck }[]): CombinedCheck {
  let totals: Figures = { ...NO_FIGURES };
  const sizes = new Map<string, Figures & { label: string }>();
  const reasons = new Map<string, number>();
  const defects: CombinedCheck['defects'] = [];
  for (const { title, check } of checks) {
    totals = addFigures(totals, check.totals);
    for (const row of check.sizes) {
      sizes.set(row.label, addFigures(sizes.get(row.label) ?? { ...NO_FIGURES, label: row.label }, row));
    }
    for (const row of check.reasons) reasons.set(row.reason, (reasons.get(row.reason) ?? 0) + row.quantity);
    for (const defect of check.defects) defects.push({ ...defect, product: title });
  }
  defects.sort((a, b) => Number(b.stillAway > 0) - Number(a.stillAway > 0) || b.on.localeCompare(a.on));
  return {
    totals,
    bySize: [...sizes.values()],
    reasons: [...reasons.entries()].map(([reason, quantity]) => ({ reason, quantity })).sort((a, b) => b.quantity - a.quantity),
    defects,
  };
}

// --- Batches ------------------------------------------------------------------
//
// A batch is what came from the factory together (the owner, 2026-12-20: the
// puffer jackets came in September, and black again in December). It is read
// from the stock received from the factory: receipts within two weeks of a
// batch's first one belong to it. Pieces leave oldest first, so a sale is
// matched to the oldest batch that still had that size when it was ordered;
// a return goes back to the batch it was sold from; what is on the shelf now
// is the newest pieces.

export interface CheckReceipt {
  variant_id: string;
  on: string;
  quantity: number;
}

export interface BatchLine {
  /** 0 for pieces from no batch: sold before any receipt, or beyond it. */
  number: number;
  from: string | null;
  to: string | null;
  made: number;
  sold: number;
  returned: number;
  money: number;
  paid: number;
  paidMoney: number;
  defects: number;
  left: number;
  leftValue: number;
  /** Of the pieces sold and not paid for yet: still here, with the courier, delivered. */
  toShip: number;
  toShipValue: number;
  road: number;
  roadValue: number;
  payLater: number;
  payLaterValue: number;
}

export const BATCH_GAP_DAYS = 14;

const EMPTY_BATCH: BatchLine = {
  number: 0,
  from: null,
  to: null,
  made: 0,
  sold: 0,
  returned: 0,
  money: 0,
  paid: 0,
  paidMoney: 0,
  defects: 0,
  left: 0,
  leftValue: 0,
  toShip: 0,
  toShipValue: 0,
  road: 0,
  roadValue: 0,
  payLater: 0,
  payLaterValue: 0,
};

const dayNumber = (day: string) => Math.floor(Date.parse(`${day}T00:00:00Z`) / 86_400_000);

export function batchCheck(input: {
  variants: CheckVariant[];
  /** Every sale of the products, all time, with the day it was ordered. */
  sales: (CheckSale & { placed_on: string })[];
  returns: CheckReturn[];
  conditions: CheckReturnCondition[];
  damagedOut: CheckDamagedOut[];
  receipts: CheckReceipt[];
}): BatchLine[] {
  const { variants, sales, returns, conditions, damagedOut, receipts } = input;
  const known = new Set(variants.map((v) => v.variant_id));
  const mine = receipts.filter((r) => known.has(r.variant_id) && r.quantity > 0);
  if (mine.length === 0) return [];

  // The batches: receipt days, grouped from each batch's first day.
  const days = [...new Set(mine.map((r) => r.on))].sort();
  const batchOfDay = new Map<string, number>();
  const batches: BatchLine[] = [];
  for (const day of days) {
    const last = batches[batches.length - 1];
    if (!last || dayNumber(day) - dayNumber(last.from!) > BATCH_GAP_DAYS) {
      batches.push({ ...EMPTY_BATCH, number: batches.length + 1, from: day, to: day });
    } else {
      last.to = day;
    }
    batchOfDay.set(day, batches.length);
  }
  const outside: BatchLine = { ...EMPTY_BATCH };
  const lineOf = (number: number): BatchLine => (number === 0 ? outside : (batches[number - 1] ?? outside));

  // Each receipt, oldest first, with what is still unsold of it.
  type Lot = { variant_id: string; on: string; batch: number; quantity: number; remaining: number };
  const lots: Lot[] = mine
    .map((r) => ({ variant_id: r.variant_id, on: r.on, batch: batchOfDay.get(r.on)!, quantity: r.quantity, remaining: r.quantity }))
    .sort((a, b) => a.on.localeCompare(b.on));
  for (const lot of lots) lineOf(lot.batch).made += lot.quantity;

  // Sales and returns in the order they happened; a sale before a return on the same day.
  type Taken = { batch: number; lot: Lot | null; count: number; unit: number; paid: boolean; stage: string };
  const taken = new Map<string, Taken[]>();
  const condition = new Map(conditions.map((c) => [c.id, c]));
  const events = [
    ...sales.filter((s) => s.variant_id && known.has(s.variant_id)).map((s) => ({ on: s.placed_on, order: 0, sale: s })),
    ...returns.filter((r) => r.variant_id && known.has(r.variant_id)).map((r) => ({ on: r.returned_on, order: 1, back: r })),
    ...damagedOut.filter((d) => known.has(d.variant_id)).map((d) => ({ on: d.taken_on, order: 2, out: d })),
  ].sort((a, b) => a.on.localeCompare(b.on) || a.order - b.order);

  for (const event of events) {
    if ('sale' in event && event.sale) {
      const sale = event.sale;
      const unit = sale.quantity > 0 ? Number(sale.net_egp) / sale.quantity : 0;
      const key = `${sale.order_id}:${sale.variant_id}`;
      const added: Taken[] = [];
      let left = sale.quantity;
      for (const lot of lots) {
        if (left <= 0) break;
        if (lot.variant_id !== sale.variant_id || lot.on > event.on || lot.remaining <= 0) continue;
        const count = Math.min(left, lot.remaining);
        lot.remaining -= count;
        left -= count;
        added.push({ batch: lot.batch, lot, count, unit, paid: !!sale.paid, stage: sale.stage ?? '' });
      }
      if (left > 0) added.push({ batch: 0, lot: null, count: left, unit, paid: !!sale.paid, stage: sale.stage ?? '' });
      for (const part of added) {
        const row = lineOf(part.batch);
        row.sold += part.count;
        row.money += part.count * part.unit;
        if (part.paid) {
          row.paid += part.count;
          row.paidMoney += part.count * part.unit;
        }
      }
      const list = [...(taken.get(key) ?? []), ...added];
      taken.set(key, list);
    } else if ('back' in event && event.back) {
      const back = event.back;
      const list = taken.get(`${back.order_id}:${back.variant_id}`) ?? [];
      const unit = back.quantity > 0 ? Number(back.value_egp) / back.quantity : 0;
      const damaged = condition.get(back.return_line_id)?.quantity_damaged ?? 0;
      const faulty = back.reason === 'faulty';
      let count = back.quantity;
      // Back to the newest pieces it was sold from.
      for (let i = list.length - 1; i >= 0 && count > 0; i--) {
        const part = list[i];
        if (!part) continue;
        const n = Math.min(count, part.count);
        if (n <= 0) continue;
        part.count -= n;
        count -= n;
        if (part.lot) part.lot.remaining += n;
        const row = lineOf(part.batch);
        row.sold -= n;
        row.returned += n;
        row.money -= n * unit;
        if (part.paid) {
          row.paid -= n;
          row.paidMoney -= n * unit;
        }
        if (faulty) row.defects += n;
        else if (damaged > 0) row.defects += Math.min(n, damaged);
      }
      // A return of a sale from before these checks: not from a batch.
      if (count > 0) {
        outside.returned += count;
        if (faulty) outside.defects += count;
      }
    } else if ('out' in event && event.out) {
      // Taken out as damaged: from the oldest pieces on the shelf then.
      const out = event.out;
      const lot = lots.find((l) => l.variant_id === out.variant_id && l.on <= event.on && l.remaining > 0);
      lineOf(lot ? lot.batch : 0).defects += out.quantity;
    }
  }

  // Sold and not paid for yet: where those pieces are now.
  for (const list of taken.values()) {
    for (const part of list) {
      if (part.count <= 0 || part.paid) continue;
      const row = lineOf(part.batch);
      const value = part.count * part.unit;
      if (part.stage === 'to_ship') {
        row.toShip += part.count;
        row.toShipValue += value;
      } else if (part.stage === 'on_the_road') {
        row.road += part.count;
        row.roadValue += value;
      } else if (part.stage === 'delivered') {
        row.payLater += part.count;
        row.payLaterValue += value;
      }
    }
  }

  // On the shelf now: the newest pieces, at their selling price.
  for (const variant of variants) {
    let left = variant.left;
    for (const lot of [...lots].reverse()) {
      if (left <= 0) break;
      if (lot.variant_id !== variant.variant_id) continue;
      const n = Math.min(left, lot.quantity);
      const row = lineOf(lot.batch);
      row.left += n;
      row.leftValue += n * Number(variant.price);
      left -= n;
    }
    if (left > 0) {
      outside.left += left;
      outside.leftValue += left * Number(variant.price);
    }
  }

  const rows = [...batches, outside].map((row) => ({
    ...row,
    money: round(row.money),
    paidMoney: round(row.paidMoney),
    leftValue: round(row.leftValue),
    toShipValue: round(row.toShipValue),
    roadValue: round(row.roadValue),
    payLaterValue: round(row.payLaterValue),
  }));
  return rows.filter((row) => row.number > 0 || row.sold !== 0 || row.returned !== 0 || row.left !== 0 || row.defects !== 0);
}
