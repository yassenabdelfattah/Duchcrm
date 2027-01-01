import { describe, expect, it } from 'vitest';
import { marketing, type VisitDay } from '../apps/dashboard/src/lib/marketingMath';
import type { ReportOrder, SaleLine } from '../apps/dashboard/src/lib/reportMath';

const range = { from: '2026-12-01', to: '2026-12-10' };

function order(id: string, channel: string, over: Partial<ReportOrder> = {}): ReportOrder {
  return {
    order_id: id,
    order_number: id,
    placed_on: '2026-12-02',
    channel,
    payment_method: 'cod',
    governorate: null,
    customer_id: null,
    customer_name: null,
    customer_phone: null,
    is_exchange: false,
    net_egp: 1000,
    units: 1,
    courier: null,
    outcome: 'delivered',
    customer_order_no: null,
    fulfillment_status: 'delivered',
    shipping_egp: 80,
    payment_status: 'paid',
    exchange_for_order_id: null,
    ...over,
  };
}

function line(orderId: string, channel: string, net = 1000): SaleLine {
  return {
    line_id: `l-${orderId}`,
    order_id: orderId,
    order_number: orderId,
    placed_on: '2026-12-02',
    channel,
    payment_method: 'cod',
    governorate: null,
    customer_id: null,
    product_id: 'p',
    product_title: 'Jacket',
    variant_id: 'v',
    sku: 'J-M',
    size: 'M',
    color: null,
    quantity: 1,
    gross_egp: net,
    discounts_egp: 0,
    net_egp: net,
  };
}

const ad = { id: 'a', platform: 'meta', from_date: '2026-12-01', to_date: '2026-12-20', amount_egp: 1000, note: null };
const visits: VisitDay[] = [
  { day: '2026-12-02', sessions: 150, source: 'shopify' },
  { day: '2026-12-03', sessions: 50, source: 'shopify' },
  { day: '2026-11-30', sessions: 999, source: 'shopify' },
];

describe('marketing', () => {
  it('divides what website and DM orders paid by the ads of those days, and leaves the shop out', () => {
    const orders = [order('a', 'online'), order('b', 'dm'), order('c', 'store'), order('d', 'online', { fulfillment_status: 'in_transit', payment_status: 'pending' })];
    const lines = [line('a', 'online'), line('b', 'dm'), line('c', 'store'), line('d', 'online')];
    const result = marketing({ range, lines, returns: [], orders, ads: [ad], visits: [], siteOrderDays: [] });
    expect(result.collected).toBe(2000);
    expect(result.paidOrders).toBe(2);
    expect(result.waiting).toBe(1000);
    // Ten of the ad's twenty days are in the range.
    expect(result.spend).toBe(500);
    expect(result.roas).toBe(4);
  });

  it('gives no ROAS without ad spend', () => {
    const result = marketing({ range, lines: [line('a', 'online')], returns: [], orders: [order('a', 'online')], ads: [], visits: [], siteOrderDays: [] });
    expect(result.roas).toBeNull();
  });

  it('counts website orders over visits, only on days that have a visit count', () => {
    const result = marketing({
      range,
      lines: [],
      returns: [],
      orders: [],
      ads: [],
      visits,
      siteOrderDays: ['2026-12-02', '2026-12-02', '2026-12-03', '2026-12-05', '2026-11-30'],
    });
    expect(result.sessions).toBe(200);
    expect(result.visitDays).toBe(2);
    expect(result.siteOrders).toBe(4);
    expect(result.siteOrdersCounted).toBe(3);
    expect(result.conversion).toBeCloseTo(0.015);
  });

  it('gives no rate without visits', () => {
    const result = marketing({ range, lines: [], returns: [], orders: [], ads: [], visits: [], siteOrderDays: ['2026-12-02'] });
    expect(result.conversion).toBeNull();
  });
});
