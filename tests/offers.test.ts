import { describe, expect, it } from 'vitest';
import { giftTotals, offerWarning, type OfferBudget, type OfferGift } from '../apps/dashboard/src/lib/offers';

const offer = (fields: Partial<OfferBudget>): OfferBudget => ({
  offer_id: 'o',
  name: 'Winter Offer',
  shopify_discount_title: 'WINTER OFFER',
  budget_egp: 10000,
  starts_on: '2026-12-06',
  ends_on: null,
  is_active: true,
  warn_at_pct: 80,
  used_egp: 0,
  pending_egp: 0,
  paid_egp: 0,
  left_egp: 10000,
  gifts: 0,
  gifts_back: 0,
  top_gift_egp: 0,
  kind: 'gift',
  courier_fees_egp: 0,
  ...fields,
});

describe('offerWarning', () => {
  it('never warns for an offer with no budget (free shipping with no limit)', () => {
    expect(
      offerWarning(offer({ kind: 'free_shipping', budget_egp: 0, used_egp: 1600, left_egp: -1600, top_gift_egp: 80 })),
    ).toBeNull();
  });

  it('says nothing while well within the budget', () => {
    expect(offerWarning(offer({ used_egp: 2800, left_egp: 7200, top_gift_egp: 700 }))).toBeNull();
  });

  it('warns at the share of the budget it was set to', () => {
    expect(offerWarning(offer({ used_egp: 8000, left_egp: 2000, top_gift_egp: 700 }))).toBe('near');
  });

  it('says full when what is left cannot pay for another gift as dear as the dearest given', () => {
    expect(offerWarning(offer({ used_egp: 9450, left_egp: 550, top_gift_egp: 700 }))).toBe('full');
    expect(offerWarning(offer({ used_egp: 10700, left_egp: -700, top_gift_egp: 700 }))).toBe('full');
  });

  it('says nothing for an offer already switched off', () => {
    expect(offerWarning(offer({ is_active: false, used_egp: 10000, left_egp: 0, top_gift_egp: 700 }))).toBeNull();
  });
});

describe('giftTotals', () => {
  const gift = (fields: Partial<OfferGift>): OfferGift =>
    ({ offer_id: 'o', offer_name: 'Winter Offer', value_egp: 700, state: 'pending', ...fields }) as OfferGift;

  it('sums the gifts given per offer, leaving out those that came back', () => {
    expect(
      giftTotals([
        gift({}),
        gift({ state: 'paid', value_egp: 550 }),
        gift({ state: 'cancelled' }),
        gift({ state: 'returned' }),
        gift({ offer_id: 'p', offer_name: 'Eid', value_egp: 300 }),
      ]),
    ).toEqual([
      { label: 'Winter Offer', count: 2, value: 1250 },
      { label: 'Eid', count: 1, value: 300 },
    ]);
  });
});
