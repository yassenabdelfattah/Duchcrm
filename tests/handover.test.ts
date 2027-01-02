import { describe, expect, it } from 'vitest';
import ar from '../apps/dashboard/src/i18n/ar.json';
import { accountantMessage } from '../apps/dashboard/src/lib/accountantMessage';
import { handoverMessageInput, type HandoverDetails, type HandoverItem } from '../apps/dashboard/src/lib/handover';

const t = (key: string) =>
  key.split('.').reduce<unknown>((node, part) => (node as Record<string, unknown>)[part], ar) as string;
const label = (key: string) => ({ shop: 'المحل', shipping_advance: 'شحن مقدم', shippingWith: 'شحن مع', refundNoPiece: 'فرق استبدال' })[key] ?? key;

const item = (source: string, ref: string, amount: number, order: string | null = null): HandoverItem => ({
  source,
  ref_id: ref,
  order_id: order,
  label: ref,
  received_on: '2026-12-10',
  amount_egp: amount,
});

// One statement: two jackets delivered for 3,000 of goods, 80 shipping each
// collected at the door and charged back. One shop sale of a 700 jacket. One
// order paid before shipping, 1,500 and 95 shipping. 70 of shipping paid in
// advance. A 1,500 jacket refunded, and 20 handed back on an exchange.
const details: HandoverDetails = {
  statements: [{ id: 's1', reference: 'CSHP--1', net_egp: 3000, goods_egp: 3000 }],
  lines: [
    { settlement_id: 's1', outcome: 'delivered', tracking_number: 'A', order_number: '#1', collected_egp: 1580, fee_egp: 80, net_egp: 1500, note: null, customer_shipping_egp: 80 },
    { settlement_id: 's1', outcome: 'delivered', tracking_number: 'B', order_number: '#2', collected_egp: 1580, fee_egp: 80, net_egp: 1500, note: null, customer_shipping_egp: 80 },
  ],
  statementProducts: [
    { settlement_id: 's1', title: 'Grey Puffer Jacket', quantity: 2, total_egp: 3000 },
    // A refund placed on the statement: here it is the refund's own row.
    { settlement_id: 's1', title: 'Grey Puffer Jacket', quantity: -1, total_egp: -1500, refunded_back: true },
  ],
  orderProducts: [
    { order_id: 'o1', title: 'Leather Jacket', quantity: 1, total_egp: 700 },
    { order_id: 'o2', title: 'Grey Puffer Jacket', quantity: 1, total_egp: 1500 },
  ],
  refundProducts: [{ return_id: 'r1', title: 'Grey Puffer Jacket', quantity: -1, total_egp: -1500 }],
};

const everything = [
  item('courier_transfer', 's1', 3000),
  item('shop', 'o1', 700, 'o1'),
  item('paid_before_shipping', 'o2', 1595, 'o2'),
  item('shipping_advance', 'o9', 70, 'o9'),
  item('refund', 'r1', -1500),
  item('refund', 'o7', -20, 'o7'),
];

describe('handoverMessageInput', () => {
  it('adds up to what is handed over', () => {
    const input = handoverMessageInput(everything, details, label);
    expect(input.total).toBe(3845);
    expect(input.moneyIn).toBe(5365);
    expect(input.refunds).toBe(1520);
  });

  it('counts each piece once, a refunded piece off the products', () => {
    const input = handoverMessageInput(everything, details, label);
    const pieces = input.products.reduce((sum, product) => sum + Number(product.quantity), 0);
    // Two on the statement, one in the shop, one paid before shipping, one refunded.
    expect(pieces).toBe(3);
  });

  it('writes one message that ends on the handover total, with nothing left unexplained', () => {
    const input = handoverMessageInput(everything, details, label);
    const message = accountantMessage(input.products, input.lines, t, input.goods, input.statements, {
      net: 'اجمالي الوارد',
      afterRefunds: 'صافي التوريد',
    });
    expect(message).toBe(
      [
        'CSHP--1 = 3,000',
        'المحل = 700',
        'paid_before_shipping = 1,595',
        'شحن مقدم = 70',
        '--------------------',
        'Grey Puffer Jacket * 2 = 3,000',
        '--------------------',
        'Leather Jacket * 1 = 700',
        '--------------------',
        'اجمالي المنتجات = 3,700',
        '--------------------',
        'إضافات',
        'شحن مع paid_before_shipping = 95',
        'شحن مقدم = 70',
        '--------------------',
        'اجمالي الإضافات = 165',
        '--------------------',
        'خصومات',
        'فرق استبدال = 20',
        '--------------------',
        'اجمالي الخصومات = 20',
        '--------------------',
        'اجمالي الوارد = 5,345',
        'مرتجعات مدفوعة للعملاء = 1,500',
        '--------------------',
        'صافي التوريد = 3,845',
      ].join('\n'),
    );
  });

  it('adds what the gift fund and the courier shipping put in beside the cash', () => {
    // A statement with a 1,500 jacket sold and a 700 jacket given under an
    // offer, the courier charging 100 where the customer paid 80; and a shop
    // sale of a 700 jacket at 600, the 100 off under the same offer.
    const funded: HandoverDetails = {
      statements: [{ id: 's1', reference: 'CSHP--1', net_egp: 1480, goods_egp: 1500 }],
      lines: [
        { settlement_id: 's1', outcome: 'delivered', tracking_number: 'A', order_number: '#1', collected_egp: 1580, fee_egp: 100, net_egp: 1480, note: null, customer_shipping_egp: 80 },
      ],
      statementProducts: [
        { settlement_id: 's1', title: 'Grey Puffer Jacket', quantity: 1, total_egp: 1500 },
        { settlement_id: 's1', title: 'Leather Jacket · هدية', quantity: 1, total_egp: 700, gift_offer: 'Winter' },
      ],
      orderProducts: [{ order_id: 'o1', title: 'Leather Jacket', quantity: 1, total_egp: 600, list_total_egp: 700 }],
      orderGifts: [{ order_id: 'o1', offer_name: 'Winter', value_egp: 100 }],
      refundProducts: [],
    };
    const input = handoverMessageInput([item('courier_transfer', 's1', 1480), item('shop', 'o1', 600, 'o1')], funded, label);
    expect(input.total).toBe(2080);
    expect(input.giftFund).toBe(800);
    expect(input.shippingCovered).toBe(20);
    expect(input.handedOver).toBe(2900);

    const message = accountantMessage(input.products, input.lines, t, input.goods, input.statements, {
      afterRefunds: 'صافي التوريد',
      funded: true,
      extraGifts: input.extraGifts,
    });
    expect(message).toBe(
      [
        'CSHP--1 = 1,480',
        'المحل = 600',
        '--------------------',
        'Grey Puffer Jacket * 1 = 1,500',
        '--------------------',
        'Leather Jacket · هدية * 1 = 700',
        '--------------------',
        'Leather Jacket * 1 = 700',
        '--------------------',
        'اجمالي المنتجات = 2,900',
        '--------------------',
        'صافي التوريد = 2,900',
      ].join('\n'),
    );
  });

  it('reads as a statement does: a refunded piece off the products, one fee line, one figure', () => {
    // Two statements, each with a jacket delivered and a transfer fee; and a
    // jacket refunded out of the money.
    const two: HandoverDetails = {
      statements: [
        { id: 's1', reference: 'CSHP--1', net_egp: 1490, goods_egp: 1500 },
        { id: 's2', reference: 'CSHP--2', net_egp: 1485, goods_egp: 1500 },
      ],
      lines: [
        { settlement_id: 's1', outcome: 'delivered', tracking_number: 'A', order_number: '#1', collected_egp: 1580, fee_egp: 80, net_egp: 1500, note: null, customer_shipping_egp: 80 },
        { settlement_id: 's1', outcome: 'adjustment', tracking_number: null, order_number: null, collected_egp: 0, fee_egp: 10, net_egp: -10, note: 'مصاريف تحويل' },
        { settlement_id: 's2', outcome: 'delivered', tracking_number: 'B', order_number: '#2', collected_egp: 1580, fee_egp: 80, net_egp: 1500, note: null, customer_shipping_egp: 80 },
        { settlement_id: 's2', outcome: 'adjustment', tracking_number: null, order_number: null, collected_egp: 0, fee_egp: 15, net_egp: -15, note: 'مصاريف تحويل' },
      ],
      statementProducts: [
        { settlement_id: 's1', title: 'Grey Puffer Jacket', quantity: 1, total_egp: 1500 },
        { settlement_id: 's2', title: 'Grey Puffer Jacket', quantity: 1, total_egp: 1500 },
      ],
      orderProducts: [],
      refundProducts: [{ return_id: 'r1', title: 'Grey Puffer Jacket', quantity: -1, total_egp: -1500 }],
    };
    const input = handoverMessageInput(
      [item('courier_transfer', 's1', 1490), item('courier_transfer', 's2', 1485), item('refund', 'r1', -1500)],
      two,
      label,
    );
    const message = accountantMessage(input.products, input.lines, t, input.goods, input.statements, {
      afterRefunds: 'صافي التوريد',
      funded: true,
    });
    expect(message).toBe(
      [
        'CSHP--1 = 1,490',
        'CSHP--2 = 1,485',
        '--------------------',
        'Grey Puffer Jacket * 1 = 1,500',
        '--------------------',
        'اجمالي المنتجات = 1,500',
        '--------------------',
        'خصومات',
        'مصاريف تحويل = 25',
        '--------------------',
        'اجمالي الخصومات = 25',
        '--------------------',
        'صافي التوريد = 1,475',
      ].join('\n'),
    );
  });

  it('leaves out what is not picked', () => {
    const input = handoverMessageInput([item('shop', 'o1', 700, 'o1')], details, label);
    expect(input.total).toBe(700);
    expect(input.products).toEqual([{ title: 'Leather Jacket', quantity: 1, total_egp: 700 }]);
    expect(input.handedOver).toBe(700);
    expect(input.statements).toEqual([{ reference: 'المحل', net_egp: 700 }]);
  });
});

// A 1,500 jacket whose 80 shipping was paid by Instapay before it shipped:
// the courier collected 1,500, kept its 80, and transferred 1,420.
describe('shipping paid in advance on a delivered parcel', () => {
  const prepaid: HandoverDetails = {
    statements: [{ id: 's9', reference: 'CSHP--9', net_egp: 1420, goods_egp: 1500 }],
    lines: [
      { settlement_id: 's9', order_id: 'o9', shipping_prepaid_egp: 80, outcome: 'delivered', tracking_number: 'N900', order_number: '#9', collected_egp: 1500, fee_egp: 80, net_egp: 1420, note: null, customer_shipping_egp: 0 },
    ],
    statementProducts: [{ settlement_id: 's9', title: 'Grey Puffer Jacket', quantity: 1, total_egp: 1500, prepaid_parcels: ['N900'] }],
    orderProducts: [],
    refundProducts: [],
  };
  const say = (picked: HandoverItem[]) => {
    const input = handoverMessageInput(picked, prepaid, label);
    const text = accountantMessage(input.products, input.lines, t, input.goods, input.statements, { funded: true, extraGifts: input.extraGifts });
    return { input, text };
  };

  it('hands over the price of the jacket, with nothing for us to cover', () => {
    const { input, text } = say([item('courier_transfer', 's9', 1420), item('shipping_advance', 'o9', 80, 'o9')]);
    expect(input.total).toBe(1500);
    expect(input.shippingCovered).toBe(0);
    expect(input.handedOver).toBe(1500);
    expect(text.trim().split('\n').at(-1)).toMatch(/= 1,500$/);
    // The two sums of money are named at the top; nothing is added or taken off below.
    expect(text).not.toContain(t('settlements.additions'));
    expect(text).not.toContain(t('settlements.debits'));
  });

  it('notes the parcel beside the product', () => {
    const { text } = say([item('courier_transfer', 's9', 1420), item('shipping_advance', 'o9', 80, 'o9')]);
    expect(text).toContain('N900');
  });

  it('still covers nothing when the advance was handed over before the statement', () => {
    const { input, text } = say([item('courier_transfer', 's9', 1420)]);
    expect(input.shippingCovered).toBe(0);
    expect(input.handedOver).toBe(1420);
    expect(text).toContain(`${t('settlements.prepaidApart')} = 80`);
    expect(text.trim().split('\n').at(-1)).toMatch(/= 1,420$/);
  });

  it('adds an advance with no parcel on these statements as before', () => {
    const { input } = say([item('shipping_advance', 'o5', 70, 'o5')]);
    expect(input.handedOver).toBe(70);
  });
});
