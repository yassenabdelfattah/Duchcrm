import { describe, expect, it } from 'vitest';
import ar from '../apps/dashboard/src/i18n/ar.json';
import { accountantMessage, type MessageLine } from '../apps/dashboard/src/lib/accountantMessage';

// The Arabic the message is actually sent in.
const t = (key: string) =>
  key.split('.').reduce<unknown>((node, part) => (node as Record<string, unknown>)[part], ar) as string;

const line = (fields: Partial<MessageLine>): MessageLine => ({
  outcome: 'delivered',
  tracking_number: null,
  order_number: null,
  collected_egp: 0,
  fee_egp: 0,
  net_egp: (fields.collected_egp ?? 0) - (fields.fee_egp ?? 0),
  note: null,
  ...fields,
});

describe('accountantMessage', () => {
  it('lists the products, then what was taken off as totals, their total and what is left', () => {
    const message = accountantMessage(
      [
        { title: 'Brown Baseball Leather Jacket', quantity: 2, total_egp: 1400 },
        { title: 'Leather Hoodie', quantity: 1, total_egp: 550 },
        // The same product at a second price is still one line.
        { title: 'Brown Baseball Leather Jacket', quantity: 1, total_egp: 700 },
      ],
      [
        line({ order_number: '#1407', collected_egp: 1400 }),
        line({ order_number: '#1408', collected_egp: 1250 }),
        // Every parcel that came back, whatever Accurate called it: one loss.
        line({ outcome: 'returned_other', order_number: '#1413', fee_egp: 80 }),
        line({ outcome: 'returned_refused', order_number: '#1419', fee_egp: 15 }),
        line({ outcome: 'returned_no_response', order_number: '#1427', fee_egp: 20 }),
        line({ order_number: '#1414', fee_egp: 80 }),
        line({ outcome: 'adjustment', note: 'فلايرات', fee_egp: 210 }),
      ],
      t,
    );

    expect(message).toBe(
      [
        'Brown Baseball Leather Jacket * 3 = 2,100',
        '--------------------',
        'Leather Hoodie * 1 = 550',
        '--------------------',
        'اجمالي المنتجات = 2,650',
        '--------------------',
        'خصومات',
        'خساير شحن = 115',
        'مصاريف شحن = 80',
        'فلايرات = 210',
        '--------------------',
        'اجمالي الخصومات = 405',
        '--------------------',
        'صافي التحويل = 2,245',
      ].join('\n'),
    );
  });

  it('adds up even when a parcel was collected for a little less than its goods', () => {
    const message = accountantMessage(
      [{ title: 'Slim Fit T-shirt', quantity: 3, total_egp: 615 }],
      [line({ order_number: '#1415', collected_egp: 605 })],
      t,
    );

    expect(message).toBe(
      [
        'Slim Fit T-shirt * 3 = 615',
        '--------------------',
        'اجمالي المنتجات = 615',
        '--------------------',
        'خصومات',
        'فرق في التحصيل = 10',
        '--------------------',
        'اجمالي الخصومات = 10',
        '--------------------',
        'صافي التحويل = 605',
      ].join('\n'),
    );
  });

  it('tells a discount on the order apart from a difference in what was collected', () => {
    // 615 of shirts, 15 off the order, and Accurate collected 605 - 5 more
    // than the 600 the order came to.
    const message = accountantMessage(
      [{ title: 'Slim Fit T-shirt', quantity: 3, total_egp: 615 }],
      [line({ order_number: '#1415', collected_egp: 605 })],
      t,
      600,
    );

    expect(message).toBe(
      [
        'Slim Fit T-shirt * 3 = 615',
        '--------------------',
        'اجمالي المنتجات = 615',
        '--------------------',
        'إضافات',
        'فرق في التحصيل = 5',
        '--------------------',
        'اجمالي الإضافات = 5',
        '--------------------',
        'خصومات',
        'خصم للعملاء = 15',
        '--------------------',
        'اجمالي الخصومات = 15',
        '--------------------',
        'صافي التحويل = 605',
      ].join('\n'),
    );
  });

  it('counts a piece swapped in an exchange once (CSHP--031204)', () => {
    // #1503's Grey XXL came back for a Grey XL, and a Black jacket was added:
    // W2611-00068 is 3,000 of jackets, 1,500 of it paid by the XXL. A second
    // order swapped a Brown for a Brown, with only shipping at the door.
    const message = accountantMessage(
      [
        { title: 'Grey Puffer Jacket', quantity: 1, total_egp: 1500 },
        { title: 'Black Puffer Jacket', quantity: 1, total_egp: 1500 },
        { title: 'Grey Puffer Jacket', quantity: -1, total_egp: -1500, exchanged_back: true },
        { title: 'Brown Puffer Jacket', quantity: 1, total_egp: 1500 },
        { title: 'Brown Puffer Jacket', quantity: -1, total_egp: -1500, exchanged_back: true },
      ],
      [
        line({ order_number: 'W2611-00068', collected_egp: 1580, fee_egp: 80, customer_shipping_egp: 80, exchange_credit_egp: 1500 }),
        line({ order_number: 'W2612-00111', collected_egp: 85, fee_egp: 85, customer_shipping_egp: 85, exchange_credit_egp: 1500 }),
      ],
      t,
      1500,
    );

    expect(message).toBe(
      ['Black Puffer Jacket * 1 = 1,500', '--------------------', 'اجمالي المنتجات = 1,500', '--------------------', 'صافي التحويل = 1,500'].join('\n'),
    );
  });

  it('still takes an exchange off as money when the products do not say what came back', () => {
    // As it was before the pieces sent back were listed: the credit is a deduction.
    const message = accountantMessage(
      [{ title: 'Black Baseball Leather Jacket', quantity: 1, total_egp: 700 }],
      [line({ order_number: 'W2610-00044', collected_egp: 150, exchange_credit_egp: 550 })],
      t,
      150,
    );
    expect(message).toContain('استبدال = 550');
  });

  it('takes a refund paid from the statement off the products, and ends on what is left', () => {
    // Two jackets delivered on this statement; out of its money a customer who
    // had paid for a jacket on an earlier one was given the 1,500 back.
    const message = accountantMessage(
      [
        { title: 'Grey Puffer Jacket', quantity: 2, total_egp: 3000 },
        { title: 'Grey Puffer Jacket', quantity: -1, total_egp: -1500, refunded_back: true },
      ],
      [
        line({ order_number: '#1700', collected_egp: 1580, fee_egp: 80, customer_shipping_egp: 80 }),
        line({ order_number: '#1701', collected_egp: 1580, fee_egp: 80, customer_shipping_egp: 80 }),
      ],
      t,
      3000,
    );

    expect(message).toBe(
      [
        'Grey Puffer Jacket * 1 = 1,500',
        '--------------------',
        'اجمالي المنتجات = 1,500',
        '--------------------',
        'صافي التحويل = 3,000',
        'مرتجعات مدفوعة للعملاء = 1,500',
        '--------------------',
        'الصافي بعد المرتجعات = 1,500',
      ].join('\n'),
    );
  });

  it('names an exchange as one, not as a discount to customers (CSHP--030330)', () => {
    // W2610-00044: a 700 jacket for #1407's faulty 550 hoodie. The customer
    // paid the 150 difference and 110 shipping at the door; Accurate charged
    // 110 for it. A second order took 50 off.
    const message = accountantMessage(
      [
        { title: 'Black Baseball Leather Jacket', quantity: 1, total_egp: 700 },
        { title: 'Leather Hoodie', quantity: 1, total_egp: 550 },
      ],
      [
        line({
          order_number: 'W2610-00044',
          collected_egp: 260,
          fee_egp: 110,
          customer_shipping_egp: 110,
          exchange_credit_egp: 550,
        }),
        line({ order_number: 'D2610-00039', collected_egp: 500 }),
      ],
      t,
      650,
    );

    expect(message).toBe(
      [
        'Black Baseball Leather Jacket * 1 = 700',
        '--------------------',
        'Leather Hoodie * 1 = 550',
        '--------------------',
        'اجمالي المنتجات = 1,250',
        '--------------------',
        'خصومات',
        'استبدال = 550',
        'خصم للعملاء = 50',
        '--------------------',
        'اجمالي الخصومات = 600',
        '--------------------',
        'صافي التحويل = 650',
      ].join('\n'),
    );
  });

  it('sums what Accurate charged above or below the shipping customers paid into one line', () => {
    // Entered as their statement reads: collected with the shipping, charged
    // their fee. 90 paid and 95 charged; 150 paid and 140 charged.
    const message = accountantMessage(
      [
        { title: 'Two-Strap Slipper', quantity: 1, total_egp: 500 },
        { title: 'Brown Baseball Leather Jacket', quantity: 1, total_egp: 700 },
      ],
      [
        line({ order_number: '#1401', collected_egp: 590, fee_egp: 95, customer_shipping_egp: 90 }),
        line({ order_number: '#1411', collected_egp: 850, fee_egp: 140, customer_shipping_egp: 150 }),
        line({ outcome: 'returned_other', order_number: '#1413', fee_egp: 15, customer_shipping_egp: 110 }),
      ],
      t,
      1200,
    );

    expect(message).toBe(
      [
        'Two-Strap Slipper * 1 = 500',
        '--------------------',
        'Brown Baseball Leather Jacket * 1 = 700',
        '--------------------',
        'اجمالي المنتجات = 1,200',
        '--------------------',
        'إضافات',
        'فرق الشحن = 5',
        '--------------------',
        'اجمالي الإضافات = 5',
        '--------------------',
        'خصومات',
        'خساير شحن = 15',
        '--------------------',
        'اجمالي الخصومات = 15',
        '--------------------',
        'صافي التحويل = 1,190',
      ].join('\n'),
    );
  });

  it('lists what Accurate added as an addition, not a deduction with a minus (CSHP--030330)', () => {
    const message = accountantMessage(
      [{ title: 'Grey Puffer Jacket', quantity: 1, total_egp: 1500 }],
      [
        line({ order_number: '#1434', collected_egp: 1500 }),
        line({ outcome: 'adjustment', note: 'زيادة شحن', collected_egp: 10 }),
        line({ outcome: 'adjustment', note: 'مصاريف تحويل', fee_egp: 13 }),
      ],
      t,
      1500,
    );

    expect(message).toBe(
      [
        'Grey Puffer Jacket * 1 = 1,500',
        '--------------------',
        'اجمالي المنتجات = 1,500',
        '--------------------',
        'إضافات',
        'زيادة شحن = 10',
        '--------------------',
        'اجمالي الإضافات = 10',
        '--------------------',
        'خصومات',
        'مصاريف تحويل = 13',
        '--------------------',
        'اجمالي الخصومات = 13',
        '--------------------',
        'صافي التحويل = 1,497',
      ].join('\n'),
    );
  });

  it('names a code the CRM does not know by its code, and has no deductions block without deductions', () => {
    const message = accountantMessage([], [line({ tracking_number: 'N193892', collected_egp: 570 })], t);

    expect(message).toBe(
      ['N193892 = 570', '--------------------', 'اجمالي المنتجات = 570', '--------------------', 'صافي التحويل = 570'].join(
        '\n',
      ),
    );
  });

  it('several statements printed together: each transfer first, then one message for all of them', () => {
    // Two statements' products and lines, simply put together.
    const message = accountantMessage(
      [
        { title: 'Leather Hoodie', quantity: 1, total_egp: 550 },
        { title: 'Leather Hoodie', quantity: 2, total_egp: 1100 },
        { title: 'Cargo Pants', quantity: 1, total_egp: 900 },
      ],
      [
        line({ order_number: '#1501', collected_egp: 550 }),
        line({ outcome: 'returned_refused', order_number: '#1502', fee_egp: 35 }),
        line({ order_number: '#1510', collected_egp: 1100 }),
        line({ order_number: '#1511', collected_egp: 900 }),
        line({ outcome: 'returned_other', order_number: '#1512', fee_egp: 40 }),
      ],
      t,
      undefined,
      [
        { reference: 'CSHP--033113', net_egp: 515 },
        { reference: 'CSHP--033190', net_egp: 1960 },
      ],
    );

    expect(message).toBe(
      [
        'CSHP--033113 = 515',
        'CSHP--033190 = 1,960',
        '--------------------',
        'Leather Hoodie * 3 = 1,650',
        '--------------------',
        'Cargo Pants * 1 = 900',
        '--------------------',
        'اجمالي المنتجات = 2,550',
        '--------------------',
        'خصومات',
        'خساير شحن = 75',
        '--------------------',
        'اجمالي الخصومات = 75',
        '--------------------',
        'صافي التحويل = 2,475',
      ].join('\n'),
    );
  });

  it('one statement says nothing about statements', () => {
    const one = accountantMessage([], [line({ tracking_number: 'N1', collected_egp: 100 })], t, undefined, [
      { reference: 'CSHP--1', net_egp: 100 },
    ]);
    expect(one.startsWith('CSHP--1')).toBe(false);
  });

  it('takes an offer\'s gifts off as one line, not as a customer discount', () => {
    // #1703: the sweatpants paid for, the jacket a Winter Offer gift (its 700 taken off on the order).
    const message = accountantMessage(
      [
        { title: 'Silver Baggy Sweatpants', quantity: 1, total_egp: 675 },
        { title: 'Brown Baseball Leather Jacket · هدية', quantity: 1, total_egp: 700, gift_offer: 'عرض الشتاء' },
      ],
      [line({ order_number: '#1703', collected_egp: 675 })],
      t,
      675,
    );
    expect(message).toBe(
      [
        'Silver Baggy Sweatpants * 1 = 675',
        '--------------------',
        'Brown Baseball Leather Jacket · هدية * 1 = 700',
        '--------------------',
        'اجمالي المنتجات = 1,375',
        '--------------------',
        'خصومات',
        'هدايا عرض الشتاء = 700',
        '--------------------',
        'اجمالي الخصومات = 700',
        '--------------------',
        'صافي التحويل = 675',
      ].join('\n'),
    );
    expect(message).not.toContain(t('settlements.customerDiscounts'));
  });
});
