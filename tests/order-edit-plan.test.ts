import { describe, expect, it } from 'vitest';
import {
  planDiscount,
  planOrderEdit,
  type DiscountLine,
  type ShopifyEditLine,
} from '../supabase/functions/_shared/order-edit-plan';

const line = (id: string, variantId: number | null, sku: string, quantity: number, editable = quantity): ShopifyEditLine => ({
  id: `gid://shopify/CalculatedLineItem/${id}`,
  variantId,
  sku,
  quantity,
  editableQuantity: editable,
});

describe('planOrderEdit', () => {
  it('does nothing when Shopify already matches - a job that runs twice changes nothing the second time', () => {
    const plan = planOrderEdit(
      [line('1', 101, 'A', 1), line('2', 102, 'B', 2)],
      [
        { shopifyVariantId: 102, sku: 'B', quantity: 2 },
        { shopifyVariantId: 101, sku: 'A', quantity: 1 },
      ],
    );
    expect(plan).toEqual({ steps: [], problems: [] });
  });

  it('removes an item by setting its line to zero', () => {
    const plan = planOrderEdit(
      [line('1', 101, 'A', 1), line('2', 102, 'B', 1)],
      [{ shopifyVariantId: 101, sku: 'A', quantity: 1 }],
    );
    expect(plan.steps).toEqual([
      { kind: 'setQuantity', lineItemId: 'gid://shopify/CalculatedLineItem/2', quantity: 0 },
    ]);
  });

  it('adds a new variant, and raises the quantity of one already there', () => {
    const plan = planOrderEdit(
      [line('1', 101, 'A', 1)],
      [
        { shopifyVariantId: 101, sku: 'A', quantity: 3 },
        { shopifyVariantId: 103, sku: 'C', quantity: 2 },
      ],
    );
    expect(plan.steps).toEqual([
      { kind: 'setQuantity', lineItemId: 'gid://shopify/CalculatedLineItem/1', quantity: 3 },
      { kind: 'addVariant', variantId: 103, quantity: 2, allowDuplicates: false },
    ]);
  });

  it('swaps a size: one down to zero, the other added', () => {
    const plan = planOrderEdit(
      [line('1', 201, 'TEE-M', 1)],
      [{ shopifyVariantId: 202, sku: 'TEE-L', quantity: 1 }],
    );
    expect(plan.steps).toEqual([
      { kind: 'setQuantity', lineItemId: 'gid://shopify/CalculatedLineItem/1', quantity: 0 },
      { kind: 'addVariant', variantId: 202, quantity: 1, allowDuplicates: false },
    ]);
  });

  it('adds back an item removed by an earlier edit as a new line, since its old one is closed', () => {
    const plan = planOrderEdit(
      [line('1', 101, 'A', 0, 0), line('2', 102, 'B', 1)],
      [
        { shopifyVariantId: 101, sku: 'A', quantity: 1 },
        { shopifyVariantId: 102, sku: 'B', quantity: 1 },
      ],
    );
    expect(plan.steps).toEqual([{ kind: 'addVariant', variantId: 101, quantity: 1, allowDuplicates: true }]);
  });

  it('never takes a line below what was fulfilled in Shopify', () => {
    const plan = planOrderEdit([line('1', 101, 'A', 2, 1)], []);
    expect(plan.steps).toEqual([]);
    expect(plan.problems[0]).toMatch(/already fulfilled/);
  });

  it('refuses to add an item that has no Shopify variant', () => {
    const plan = planOrderEdit([], [{ shopifyVariantId: null, sku: 'LOCAL-ONLY', quantity: 1 }]);
    expect(plan.problems[0]).toMatch(/LOCAL-ONLY/);
  });

  it('leaves the shipping alone when the amount already matches', () => {
    const plan = planOrderEdit([], [], {
      current: [{ id: 's1', amount: 70, stagedStatus: 'NONE' }],
      target: 70,
    });
    expect(plan.steps).toEqual([]);
  });

  it('replaces the shipping line when the fee changed', () => {
    const plan = planOrderEdit([], [], {
      current: [{ id: 's1', amount: 70, stagedStatus: 'NONE' }],
      target: 90,
    });
    expect(plan.steps).toEqual([
      { kind: 'removeShipping', shippingLineId: 's1' },
      { kind: 'addShipping', amount: 90 },
    ]);
  });

  it('removes the shipping without adding a zero line when it becomes free', () => {
    const plan = planOrderEdit([], [], {
      current: [{ id: 's1', amount: 70, stagedStatus: 'NONE' }],
      target: 0,
    });
    expect(plan.steps).toEqual([{ kind: 'removeShipping', shippingLineId: 's1' }]);
  });
});

describe('planDiscount', () => {
  const line = (
    id: string,
    unitPrice: number,
    allocations: DiscountLine['allocations'] = [],
    quantity = 1,
  ): DiscountLine => ({ id, quantity, unitPrice, allocations });

  it('does nothing when Shopify already has the discount (a gift taken off in Shopify)', () => {
    // #1706: 700 WINTER OFFER spread over three lines in Shopify; the CRM has 700.
    const plan = planDiscount(
      [
        line('a', 1500, [{ applicationId: 'w', description: 'WINTER OFFER', amount: 372.35 }]),
        line('b', 620, [{ applicationId: 'w', description: 'WINTER OFFER', amount: 153.9 }]),
        line('c', 700, [{ applicationId: 'w', description: 'WINTER OFFER', amount: 173.75 }]),
      ],
      700,
    );
    expect(plan).toEqual({ steps: [], change: 0, problems: [] });
  });

  it('adds a discount typed in the CRM, on the biggest single piece first', () => {
    // #1733: a sweater added free, 695 off in the CRM.
    const plan = planDiscount([line('jacket', 1500), line('beige', 695), line('white', 695)], 695);
    expect(plan.problems).toEqual([]);
    expect(plan.steps).toEqual([{ kind: 'addDiscount', lineItemId: 'jacket', amount: 695 }]);
    expect(plan.change).toBe(695);
  });

  it('adds only what Shopify does not already take off', () => {
    const plan = planDiscount(
      [line('a', 1500), line('gift', 700, [{ applicationId: 'auto', description: 'WINTER OFFER', amount: 700 }])],
      800,
    );
    expect(plan.steps).toEqual([{ kind: 'addDiscount', lineItemId: 'a', amount: 100 }]);
    expect(plan.change).toBe(100);
  });

  it('replaces its own earlier discount with the new figure', () => {
    const plan = planDiscount(
      [line('a', 1500, [{ applicationId: 'ours-1', description: 'Duch CRM discount', amount: 300 }]), line('b', 500)],
      200,
    );
    expect(plan.steps).toEqual([
      { kind: 'removeDiscount', discountApplicationId: 'ours-1' },
      { kind: 'addDiscount', lineItemId: 'a', amount: 200 },
    ]);
    expect(plan.change).toBe(-100);
  });

  it('takes its own discount off when the CRM discount goes back to nothing', () => {
    const plan = planDiscount(
      [line('a', 1500, [{ applicationId: 'ours-1', description: 'Duch CRM discount', amount: 300 }])],
      0,
    );
    expect(plan.steps).toEqual([{ kind: 'removeDiscount', discountApplicationId: 'ours-1' }]);
    expect(plan.change).toBe(-300);
  });

  it('spreads a discount bigger than one piece, single pieces before a line of several', () => {
    const plan = planDiscount([line('pair', 400, [], 2), line('a', 500), line('b', 300)], 1000);
    expect(plan.steps).toEqual([
      { kind: 'addDiscount', lineItemId: 'a', amount: 500 },
      { kind: 'addDiscount', lineItemId: 'b', amount: 300 },
      { kind: 'addDiscount', lineItemId: 'pair', amount: 200 },
    ]);
  });

  it('never removes a discount made in Shopify, and says so when it is more than the CRM has', () => {
    const plan = planDiscount(
      [line('a', 1500, [{ applicationId: 'w', description: 'WINTER OFFER', amount: 700 }])],
      0,
    );
    expect(plan.steps).toEqual([]);
    expect(plan.problems[0]).toMatch(/remove it in Shopify/);
  });

  it('refuses a discount larger than the items', () => {
    const plan = planDiscount([line('a', 500)], 600);
    expect(plan.steps).toEqual([]);
    expect(plan.problems[0]).toMatch(/more than the items/);
  });

  it('ignores lines taken to nothing, but still removes its own discount on them', () => {
    const plan = planDiscount(
      [
        { ...line('gone', 500, [{ applicationId: 'ours-1', description: 'Duch CRM discount', amount: 100 }]), quantity: 0 },
        line('a', 800),
      ],
      100,
    );
    expect(plan.steps).toEqual([
      { kind: 'removeDiscount', discountApplicationId: 'ours-1' },
      { kind: 'addDiscount', lineItemId: 'a', amount: 100 },
    ]);
  });
});
