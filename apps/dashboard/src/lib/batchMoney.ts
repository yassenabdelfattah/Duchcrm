/**
 * What a batch made us (the owner, 2026-12-20): of the pieces that came from
 * the factory together, the money we have for them, the pieces still moving
 * (sold and the money not with us yet, or on their way back to us), and the
 * pieces still on the shelf. By colour and size, and nothing else.
 *
 * A batch is the stock received from the factory within two weeks of its
 * first receipt; a handful of pieces received on their own later join the
 * batch before them (the owner: "anything before this month is the first
 * batch"). Pieces leave oldest first: a sale is matched to the oldest
 * batch that still had that size when it was ordered, a return puts the
 * piece back into the batch it was sold from, and the shelf now is the
 * newest pieces.
 *
 * Money is what customers paid for the pieces, after discounts, without
 * delivery. An exchange moves the money: the piece sent back gives up its
 * money, and the replacement is paid as far as the original order was (the
 * credit) plus whatever was paid on top.
 */

export interface MoneyVariant {
  variant_id: string;
  product: string;
  size: string;
  /** On the shelf now. */
  left: number;
  price: number;
}

export interface MoneyReceipt {
  variant_id: string;
  on: string;
  quantity: number;
}

export interface MoneySale {
  order_id: string;
  variant_id: string | null;
  quantity: number;
  /** What the customer pays for the line, after discounts; for a replacement, before the credit. */
  net_egp: number;
  placed_on: string;
  /** How much of the line's money we have: 0 to 1. */
  paidShare: number;
}

export interface MoneyReturn {
  order_id: string;
  variant_id: string | null;
  quantity: number;
  returned_on: string;
  /** Checked in on the shelf; otherwise still on its way back. */
  received: boolean;
}

/** Where a size of a batch stands. */
export interface MoneyLine {
  variant_id: string;
  product: string;
  size: string;
  made: number;
  /** Sold and paid for. */
  paid: number;
  received: number;
  /** Sold, the money not all with us yet ... */
  moving: number;
  /** ... and how much of it is still to come. */
  toCome: number;
  /** Returned, not back on the shelf yet. */
  comingBack: number;
  stock: number;
  stockValue: number;
}

export interface MoneyBatch {
  number: number;
  from: string;
  to: string;
  lines: MoneyLine[];
  totals: Omit<MoneyLine, 'variant_id' | 'product' | 'size'>;
}

export const BATCH_GAP_DAYS = 14;
/** Fewer pieces than this, received on their own, join the batch before. */
export const SMALL_RECEIPT = 5;

const dayNumber = (day: string) => Math.floor(Date.parse(`${day}T00:00:00Z`) / 86_400_000);
const round = (value: number) => Math.round(value * 100) / 100;

/** Of an order's money, how much we have: 0 to 1. */
export function paidShare(
  order: { payment_status: string; exchange_for_order_id: string | null; discount_egp: number; total_egp: number },
  original: { payment_status: string } | undefined,
): number {
  const isPaid = (status: string | undefined) => status === 'paid' || status === 'partially_refunded';
  if (!order.exchange_for_order_id) return isPaid(order.payment_status) ? 1 : 0;
  // A replacement: the credit from the piece sent back, plus anything on top.
  const credit = Number(order.discount_egp);
  const onTop = Number(order.total_egp);
  const base = credit + onTop;
  const have = (isPaid(original?.payment_status) ? credit : 0) + (isPaid(order.payment_status) ? onTop : 0);
  if (base <= 0) return isPaid(original?.payment_status) || isPaid(order.payment_status) ? 1 : 0;
  return Math.min(1, have / base);
}

const emptyTotals = (): MoneyBatch['totals'] => ({
  made: 0,
  paid: 0,
  received: 0,
  moving: 0,
  toCome: 0,
  comingBack: 0,
  stock: 0,
  stockValue: 0,
});

export function addLine(sum: MoneyBatch['totals'], line: MoneyBatch['totals']): MoneyBatch['totals'] {
  return {
    made: sum.made + line.made,
    paid: sum.paid + line.paid,
    received: round(sum.received + line.received),
    moving: sum.moving + line.moving,
    toCome: round(sum.toCome + line.toCome),
    comingBack: sum.comingBack + line.comingBack,
    stock: sum.stock + line.stock,
    stockValue: round(sum.stockValue + line.stockValue),
  };
}

export function batchMoney(input: {
  variants: MoneyVariant[];
  receipts: MoneyReceipt[];
  sales: MoneySale[];
  returns: MoneyReturn[];
}): MoneyBatch[] {
  const { variants, receipts, sales, returns } = input;
  const byId = new Map(variants.map((v) => [v.variant_id, v]));
  const mine = receipts.filter((r) => byId.has(r.variant_id) && r.quantity > 0);
  if (mine.length === 0) return [];

  // The batches.
  const days = [...new Set(mine.map((r) => r.on))].sort();
  const batches: { number: number; from: string; to: string }[] = [];
  const batchOfDay = new Map<string, number>();
  const piecesOn = new Map<string, number>();
  for (const r of mine) piecesOn.set(r.on, (piecesOn.get(r.on) ?? 0) + r.quantity);
  const groups: string[][] = [];
  for (const day of days) {
    const last = groups[groups.length - 1];
    if (!last || dayNumber(day) - dayNumber(last[0]!) > BATCH_GAP_DAYS) groups.push([day]);
    else last.push(day);
  }
  // A handful of pieces arriving on their own count with the batch before them.
  const merged: string[][] = [];
  for (const group of groups) {
    const pieces = group.reduce((sum, day) => sum + (piecesOn.get(day) ?? 0), 0);
    const last = merged[merged.length - 1];
    if (last && pieces < SMALL_RECEIPT) last.push(...group);
    else merged.push([...group]);
  }
  for (const group of merged) {
    batches.push({ number: batches.length + 1, from: group[0]!, to: group[group.length - 1]! });
    for (const day of group) batchOfDay.set(day, batches.length);
  }

  // One line per batch and size.
  const lines = new Map<string, MoneyLine>();
  const lineFor = (batch: number, variantId: string): MoneyLine | null => {
    if (batch === 0) return null;
    const key = `${batch}:${variantId}`;
    let line = lines.get(key);
    if (!line) {
      const v = byId.get(variantId)!;
      line = { variant_id: variantId, product: v.product, size: v.size, ...emptyTotals() };
      lines.set(key, line);
    }
    return line;
  };

  type Lot = { variant_id: string; on: string; batch: number; quantity: number; remaining: number };
  const lots: Lot[] = mine
    .map((r) => ({ variant_id: r.variant_id, on: r.on, batch: batchOfDay.get(r.on) ?? 0, quantity: r.quantity, remaining: r.quantity }))
    .sort((a, b) => a.on.localeCompare(b.on));
  for (const lot of lots) lineFor(lot.batch, lot.variant_id)!.made += lot.quantity;

  // Sales and returns as they happened; a sale before a return on the same day.
  type Part = { batch: number; lot: Lot | null; count: number; unit: number; share: number };
  const sold = new Map<string, Part[]>();
  const comingBack: { batch: number; variant_id: string; count: number }[] = [];
  const events = [
    ...sales.filter((s) => s.variant_id && byId.has(s.variant_id)).map((s) => ({ on: s.placed_on, kind: 0 as const, sale: s })),
    ...returns.filter((r) => r.variant_id && byId.has(r.variant_id)).map((r) => ({ on: r.returned_on, kind: 1 as const, back: r })),
  ].sort((a, b) => a.on.localeCompare(b.on) || a.kind - b.kind);

  for (const event of events) {
    if (event.kind === 0) {
      const sale = event.sale;
      const unit = sale.quantity > 0 ? Number(sale.net_egp) / sale.quantity : 0;
      const parts = sold.get(`${sale.order_id}:${sale.variant_id}`) ?? [];
      let left = sale.quantity;
      for (const lot of lots) {
        if (left <= 0) break;
        if (lot.variant_id !== sale.variant_id || lot.on > event.on || lot.remaining <= 0) continue;
        const n = Math.min(left, lot.remaining);
        lot.remaining -= n;
        left -= n;
        parts.push({ batch: lot.batch, lot, count: n, unit, share: sale.paidShare });
      }
      if (left > 0) {
        // More sold than received (pieces found in stock counts): from the
        // newest batch that had arrived by then.
        const latest = [...lots].reverse().find((lot) => lot.variant_id === sale.variant_id && lot.on <= event.on);
        if (latest) latest.remaining -= left;
        parts.push({ batch: latest?.batch ?? 0, lot: latest ?? null, count: left, unit, share: sale.paidShare });
      }
      sold.set(`${sale.order_id}:${sale.variant_id}`, parts);
    } else {
      const back = event.back;
      const parts = sold.get(`${back.order_id}:${back.variant_id}`) ?? [];
      let count = back.quantity;
      // Back into the newest pieces it was sold from.
      for (let i = parts.length - 1; i >= 0 && count > 0; i--) {
        const part = parts[i];
        if (!part || part.count <= 0) continue;
        const n = Math.min(count, part.count);
        part.count -= n;
        count -= n;
        if (part.lot) part.lot.remaining += n;
        if (!back.received) comingBack.push({ batch: part.batch, variant_id: back.variant_id!, count: n });
      }
    }
  }

  // What is sold now: paid, or still moving with money to come.
  for (const parts of sold.values()) {
    for (const part of parts) {
      if (part.count <= 0 || !part.lot) continue;
      const line = lineFor(part.batch, part.lot.variant_id)!;
      line.received += part.count * part.unit * part.share;
      if (part.share >= 1) line.paid += part.count;
      else {
        line.moving += part.count;
        line.toCome += part.count * part.unit * (1 - part.share);
      }
    }
  }
  for (const back of comingBack) {
    const line = lineFor(back.batch, back.variant_id);
    if (line) line.comingBack += back.count;
  }

  // On the shelf now: the newest pieces, at their selling price.
  for (const variant of variants) {
    let left = variant.left;
    for (const lot of [...lots].reverse()) {
      if (left <= 0) break;
      if (lot.variant_id !== variant.variant_id) continue;
      const n = Math.min(left, lot.quantity);
      const line = lineFor(lot.batch, variant.variant_id)!;
      line.stock += n;
      line.stockValue += n * Number(variant.price);
      left -= n;
    }
  }

  return batches.map((batch) => {
    const own = [...lines.entries()]
      .filter(([key]) => key.startsWith(`${batch.number}:`))
      .map(([, line]) => ({ ...line, received: round(line.received), toCome: round(line.toCome), stockValue: round(line.stockValue) }));
    return { ...batch, lines: own, totals: own.reduce<MoneyBatch['totals']>((sum, line) => addLine(sum, line), emptyTotals()) };
  });
}
