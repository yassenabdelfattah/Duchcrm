-- ---------------------------------------------------------------------------
-- An exchanged piece is counted once, and a second exchange keeps its credit.
--
-- The owner, 2026-12-27: some exchanges end up with more exchanges under
-- them, and the statements count exchanged products, which adds products
-- that were sold twice.
--
-- 1. A replacement exchanged again got no credit. Its total is already less
--    the first piece's credit, so the worth of its piece came out as nothing:
--    #1481's Grey XL became an L (W2610-00059, nothing to pay), and the L
--    for an M was charged the whole 1,500 (W2611-00064, cancelled and made
--    again by hand). A replacement's piece is worth what was paid for it
--    across the chain: its credit counts, as the reports already count it.
--
-- 2. A statement listed the replacement's pieces and never took off the
--    piece that came back for them: Mohamed Ward Shah holds three jackets,
--    and his two statements listed four. The piece sent back is now a row of
--    its own on the replacement's statement, with a minus, worth the credit
--    it gave (`exchanged_back`). The message for the accountant nets it into
--    the products, where it used to be a deduction of money only.
--
-- No order, return or statement is changed by this migration.
-- ---------------------------------------------------------------------------

-- One piece of a line at what was paid for it. As order_line_unit_value, but
-- on a replacement the credit of the piece it replaced is part of what was paid.
create or replace function public.order_line_unit_worth(p_line_id uuid)
returns numeric
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select case when li.quantity > 0
              then li.total_egp
                   * case when o.subtotal_egp > 0
                          then (o.total_egp
                                + case when o.exchange_for_order_id is not null then o.discount_egp else 0 end)
                               / o.subtotal_egp
                          else 1 end
                   / li.quantity
              else 0 end
    from public.order_line_items li
    join public.orders o on o.id = li.order_id
   where li.id = p_line_id;
$$;

revoke execute on function public.order_line_unit_worth(uuid) from public, anon;
grant execute on function public.order_line_unit_worth(uuid) to authenticated, service_role;

comment on function public.order_line_unit_worth(uuid) is
  'One piece of a line at what was paid for it, an exchange''s credit included.';

-- As in 20261021090000, with a replacement's piece at its worth.
create or replace function public.create_exchange(
  p_order_id          uuid,
  -- [{order_line_item_id, quantity, quantity_damaged?}] - what comes back.
  -- quantity_damaged only matters in the shop, where it is checked in now.
  p_return_lines      jsonb,
  -- [{variant_id, quantity}] - what goes out instead.
  p_replacement_items jsonb,
  p_reason            public.return_reason,
  p_in_store          boolean,
  p_shipping_egp      numeric               default 0,
  -- In the shop: how any difference is paid there and then.
  p_payment_method    public.payment_method default null,
  p_note              text                  default null,
  p_idempotency_key   text                  default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_order        public.orders;
  v_replacement  public.orders;
  v_return       public.returns;
  v_item         jsonb;
  v_line         public.order_line_items;
  v_variant      public.variants;
  v_quantity     integer;
  v_damaged      integer;
  v_remaining    integer;
  v_factor       numeric;
  v_credit       numeric(12, 2) := 0;
  v_goods        numeric(12, 2) := 0;
  v_applied      numeric(12, 2);
  v_refund       numeric(12, 2);
  v_shipping     numeric(12, 2);
  v_channel      public.sales_channel;
  v_method       public.payment_method;
  v_receive      jsonb := '[]'::jsonb;
  v_rl           public.return_lines;
begin
  if not ((public.has_permission('orders.edit') and public.has_permission('returns.manage'))
          or public.is_service_request()) then
    raise exception 'You may not create an exchange' using errcode = 'insufficient_privilege';
  end if;

  if p_idempotency_key is null or length(p_idempotency_key) < 8 then
    raise exception 'An idempotency key of at least 8 characters is required'
      using errcode = 'invalid_parameter_value';
  end if;

  -- A double tap: the exchange already made, not a second one.
  select * into v_replacement from public.orders where idempotency_key = p_idempotency_key;
  if found then
    select * into v_return from public.returns where replacement_order_id = v_replacement.id;
    return jsonb_build_object(
      'return_id', v_return.id,
      'replacement_order_id', v_replacement.id,
      'replacement_order_number', v_replacement.order_number,
      'amount_due_egp', v_replacement.total_egp + v_replacement.shipping_egp,
      'refund_due_egp', v_replacement.exchange_refund_egp
    );
  end if;

  if p_reason not in ('wrong_size', 'not_as_expected', 'faulty', 'wrong_item_sent') then
    raise exception 'An exchange is for a size, a change of mind, a fault or a wrong item'
      using errcode = 'invalid_parameter_value';
  end if;

  select * into v_order from public.orders where id = p_order_id for update;
  if not found then
    raise exception 'Order % not found', p_order_id using errcode = 'no_data_found';
  end if;

  if v_order.cancelled_at is not null or v_order.fulfillment_status <> 'delivered' then
    raise exception 'Order % has not been delivered, so there is nothing to exchange yet',
      v_order.order_number
      using errcode = 'check_violation', hint = 'exchange_needs_delivered';
  end if;

  if jsonb_typeof(p_return_lines) <> 'array' or jsonb_array_length(p_return_lines) = 0 then
    raise exception 'Choose the piece coming back' using errcode = 'invalid_parameter_value';
  end if;
  if jsonb_typeof(p_replacement_items) <> 'array' or jsonb_array_length(p_replacement_items) = 0 then
    raise exception 'Choose the piece going out instead' using errcode = 'invalid_parameter_value';
  end if;

  -- What the customer actually paid per unit: the line after its own
  -- discount, then the order's discount spread across the goods. On a
  -- replacement the discount is the credit of the piece it replaced, which
  -- the customer did pay for: it counts.
  v_factor := case when v_order.subtotal_egp > 0
                   then (v_order.total_egp
                         + case when v_order.exchange_for_order_id is not null then v_order.discount_egp else 0 end)
                        / v_order.subtotal_egp
                   else 1 end;

  insert into public.returns (order_id, type, reason, status, note)
  values (p_order_id, 'exchange', p_reason, 'expected', p_note)
  returning * into v_return;

  for v_item in select * from jsonb_array_elements(p_return_lines)
  loop
    select * into v_line
      from public.order_line_items
     where id = (v_item ->> 'order_line_item_id')::uuid
       and order_id = p_order_id;
    if not found then
      raise exception 'Line % does not belong to order %', v_item ->> 'order_line_item_id', v_order.order_number
        using errcode = 'foreign_key_violation';
    end if;

    v_quantity := coalesce((v_item ->> 'quantity')::integer, 0);
    continue when v_quantity = 0;

    -- Pieces already on their way back, or back, cannot come back again.
    select v_line.quantity - coalesce(sum(
             case when r.status in ('expected', 'in_transit') then rl.quantity_expected
                  else rl.quantity_received end), 0)
      into v_remaining
      from public.return_lines rl
      join public.returns r on r.id = rl.return_id
     where rl.order_line_item_id = v_line.id
       and r.id <> v_return.id
       and r.type in ('post_delivery', 'exchange');

    if v_quantity < 0 or v_quantity > v_remaining then
      raise exception 'Only % of % can still come back', v_remaining, v_line.sku
        using errcode = 'check_violation';
    end if;

    v_damaged := least(greatest(coalesce((v_item ->> 'quantity_damaged')::integer, 0), 0), v_quantity);

    insert into public.return_lines (return_id, order_line_item_id, variant_id, sku, quantity_expected)
    values (v_return.id, v_line.id, v_line.variant_id, v_line.sku, v_quantity)
    returning * into v_rl;

    v_receive := v_receive || jsonb_build_object(
      'return_line_id', v_rl.id,
      'quantity_resellable', v_quantity - v_damaged,
      'quantity_damaged', v_damaged
    );

    v_credit := v_credit + round(v_line.total_egp / v_line.quantity * v_factor * v_quantity, 2);
  end loop;

  if jsonb_array_length(v_receive) = 0 then
    raise exception 'Choose the piece coming back' using errcode = 'invalid_parameter_value';
  end if;

  -- What the new pieces cost, the same price the sale will charge.
  for v_item in select * from jsonb_array_elements(p_replacement_items)
  loop
    select * into v_variant from public.variants where id = (v_item ->> 'variant_id')::uuid;
    if not found then
      raise exception 'Unknown variant %', v_item ->> 'variant_id' using errcode = 'foreign_key_violation';
    end if;
    v_goods := v_goods + round(v_variant.price_egp * coalesce((v_item ->> 'quantity')::integer, 0), 2);
  end loop;

  v_applied := least(v_credit, v_goods);
  v_refund  := v_credit - v_applied;
  v_shipping := case when p_in_store then 0 else round(greatest(coalesce(p_shipping_egp, 0), 0), 2) end;

  -- In the shop it is a counter sale. By courier it ships like the original,
  -- except a shop sale's replacement, which cannot be "store" and travel.
  v_channel := case
    when p_in_store then 'store'
    when v_order.channel = 'store' then 'dm'
    else v_order.channel
  end::public.sales_channel;

  v_method := case
    when p_in_store then coalesce(p_payment_method, 'cash')
    else 'cod'
  end::public.payment_method;

  v_replacement := public.create_store_sale(
    p_location_id     => v_order.location_id,
    p_payment_method  => v_method,
    p_items           => p_replacement_items,
    p_idempotency_key => p_idempotency_key,
    p_customer_id     => v_order.customer_id,
    p_discount_egp    => v_applied,
    -- The link is exchange_for_order_id, shown on the order in Arabic; a
    -- note in English would only repeat it.
    p_note            => p_note,
    p_channel         => v_channel,
    p_shipping_egp    => v_shipping
  );

  update public.orders
     set exchange_for_order_id = v_order.id,
         exchange_refund_egp   = v_refund,
         -- In the shop the difference is handed back over the counter.
         exchange_refunded_at  = case when p_in_store and v_refund > 0 then now() end,
         exchange_refunded_by  = case when p_in_store and v_refund > 0 then auth.uid() end,
         -- The call already happened: this was arranged with the customer.
         fulfillment_status    = case when p_in_store then 'delivered'
                                      else 'ready_to_pack' end::public.fulfillment_status,
         confirmed_at          = case when p_in_store then confirmed_at else now() end,
         confirmed_by          = case when p_in_store then confirmed_by else auth.uid() end,
         confirmation_outcome  = case when p_in_store then confirmation_outcome
                                      else 'confirmed' end::public.confirmation_outcome,
         -- Nothing to collect is nothing owed.
         payment_status        = case when total_egp + shipping_egp = 0 then 'paid'
                                      else payment_status end::public.payment_status
   where id = v_replacement.id
  returning * into v_replacement;

  update public.returns
     set replacement_order_id = v_replacement.id
   where id = v_return.id
  returning * into v_return;

  insert into public.order_events (order_id, event_type, note, details, staff_id)
  values (
    v_order.id, 'exchange', p_note,
    jsonb_build_object(
      'replacement_order_id', v_replacement.id,
      'replacement_order_number', v_replacement.order_number,
      'in_store', p_in_store,
      'credit_egp', v_credit
    ),
    auth.uid()
  );

  -- In the shop the old piece is on the counter: counted in now, which is
  -- what puts it back on the shelf.
  if p_in_store then
    v_return := public.receive_return(v_return.id, v_receive, null);
  end if;

  return jsonb_build_object(
    'return_id', v_return.id,
    'replacement_order_id', v_replacement.id,
    'replacement_order_number', v_replacement.order_number,
    'credit_egp', v_credit,
    'amount_due_egp', v_replacement.total_egp + v_replacement.shipping_egp,
    'refund_due_egp', v_refund
  );
end;
$$;

-- As in 20261222100000, with the pieces an exchange brought back taken off
-- on the statement their replacement is on. Appended: exchanged_back.
create or replace view public.v_settlement_products
with (security_invoker = on) as
select
  sl.settlement_id,
  li.title,
  li.unit_price_egp,
  sum(li.quantity - r.refused)::integer as quantity,
  sum(case when g.offer_name is not null
           then round(li.unit_price_egp * (li.quantity - r.refused), 2)
           else round(li.total_egp * (li.quantity - r.refused) / li.quantity, 2) end) as total_egp,
  b.batch,
  g.offer_name as gift_offer,
  false as exchanged_back
from public.settlement_lines sl
join public.orders o on o.id = sl.order_id
join public.order_line_items li on li.order_id = sl.order_id
cross join lateral (
  select case when o.fulfillment_status = 'delivered' then public.order_line_refused(li.id) else 0 end
           as refused
) r
cross join lateral (
  select case when li.variant_id is null then 1
              else greatest(public.piece_batch(li.variant_id, public.line_left_on(li.id)), 1) end
           as batch
) b
left join lateral (
  select f.name as offer_name
    from public.order_offer_gifts og
    join public.offers f on f.id = og.offer_id
   where og.order_line_item_id = li.id
   limit 1
) g on true
-- Only the deliveries. A refused parcel brought no money in; it appears among
-- the deductions instead. Nor did one paid online.
where sl.outcome = 'delivered'
  and sl.collected_egp > 0
  and li.quantity > r.refused
group by sl.settlement_id, li.title, li.unit_price_egp, b.batch, g.offer_name
union all
select
  sl.settlement_id,
  li.title,
  li.unit_price_egp,
  -sum(rl.quantity_expected)::integer as quantity,
  -sum(round(o.discount_egp * w.worth / t.worth, 2)) as total_egp,
  b.batch,
  null::text as gift_offer,
  true as exchanged_back
from public.settlement_lines sl
join public.orders o on o.id = sl.order_id
join public.returns r on r.replacement_order_id = o.id and r.type = 'exchange'
join public.return_lines rl on rl.return_id = r.id
join public.order_line_items li on li.id = rl.order_line_item_id
cross join lateral (
  select public.order_line_unit_worth(li.id) * rl.quantity_expected as worth
) w
cross join lateral (
  select sum(public.order_line_unit_worth(rl2.order_line_item_id) * rl2.quantity_expected) as worth
    from public.return_lines rl2
   where rl2.return_id = r.id
) t
cross join lateral (
  select case when li.variant_id is null then 1
              else greatest(public.piece_batch(li.variant_id, public.line_left_on(li.id)), 1) end
           as batch
) b
-- On the same lines the replacement's own pieces are listed on.
where sl.outcome = 'delivered'
  and sl.collected_egp > 0
  and o.exchange_for_order_id is not null
  and o.discount_egp > 0
  and rl.quantity_expected > 0
  and t.worth > 0
group by sl.settlement_id, li.title, li.unit_price_egp, b.batch;

comment on column public.v_settlement_products.exchanged_back is
  'True for the pieces an exchange brought back: a minus row, worth the credit they gave the replacement.';
