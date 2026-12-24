-- ---------------------------------------------------------------------------
-- Free shipping on an order taken by hand.
--
-- The owner, 2026-12-24: D2612-00132, taken by message, ships free under the
-- "Free shipping 2000+" offer, but only a Shopify order's discount could say
-- so. Now an order taken in the CRM can be marked as shipping free: the
-- usual fee for its governorate is kept as waived, under the running
-- free-shipping offer, so the offer counts it like a Shopify one. What the
-- customer pays and what the courier collects do not change - the order
-- already charges no shipping, or it is not free.
--
-- No order is changed by this migration.
-- ---------------------------------------------------------------------------

create or replace function public.set_order_free_shipping(p_order_id uuid, p_free boolean)
returns public.orders
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_order public.orders;
  v_offer public.offers;
  v_fee   numeric(12, 2);
begin
  if not (public.has_permission('orders.edit') or public.is_service_request()) then
    raise exception 'You may not change an order''s shipping' using errcode = 'insufficient_privilege';
  end if;

  select * into v_order from public.orders where id = p_order_id for update;
  if not found then
    raise exception 'Order % not found', p_order_id using errcode = 'no_data_found';
  end if;

  -- A Shopify order says it itself, in its discounts.
  if v_order.shopify_order_id is not null then
    raise exception 'A Shopify order''s free shipping comes from its discount in Shopify'
      using errcode = 'check_violation', hint = 'from_shopify';
  end if;

  if not coalesce(p_free, false) then
    if v_order.shipping_discount_egp = 0 then
      return v_order;
    end if;
    update public.orders
       set shipping_discount_egp = 0, shipping_discount_title = null, updated_at = now()
     where id = p_order_id
     returning * into v_order;
    insert into public.order_events (order_id, event_type, note, details, staff_id)
    values (p_order_id, 'free_shipping_removed', 'Free shipping taken off', '{}'::jsonb, auth.uid());
    return v_order;
  end if;

  if v_order.shipping_egp > 0 then
    raise exception 'The customer pays shipping on this order; it is not free'
      using errcode = 'check_violation', hint = 'pays_shipping';
  end if;

  if v_order.shipping_discount_egp > 0 then
    return v_order;
  end if;

  -- The free-shipping offer running on the day of the order.
  select f.* into v_offer
    from public.offers f
   where f.kind = 'free_shipping'
     and f.is_active
     and f.starts_on <= (v_order.created_at at time zone 'Africa/Cairo')::date
     and (f.ends_on is null or f.ends_on >= (v_order.created_at at time zone 'Africa/Cairo')::date)
     and not public.offer_paused(f.id, v_order.created_at)
   order by f.starts_on desc
   limit 1;
  if not found then
    raise exception 'No free-shipping offer was running on the day of this order'
      using errcode = 'check_violation', hint = 'no_offer';
  end if;

  v_fee := public.usual_shipping_fee(v_order.ship_governorate);

  update public.orders
     -- Matched by the offer's discount title when it has one.
     set shipping_discount_egp = v_fee,
         shipping_discount_title = coalesce(v_offer.shopify_discount_title, v_offer.name),
         updated_at = now()
   where id = p_order_id
   returning * into v_order;

  insert into public.order_events (order_id, event_type, note, details, staff_id)
  values (p_order_id, 'free_shipping_added', 'Free shipping: ' || v_offer.name,
          jsonb_build_object('offer_id', v_offer.id, 'waived_egp', v_fee), auth.uid());

  return v_order;
end;
$$;

revoke execute on function public.set_order_free_shipping(uuid, boolean) from public, anon;
grant execute on function public.set_order_free_shipping(uuid, boolean) to authenticated, service_role;

comment on function public.set_order_free_shipping(uuid, boolean) is
  'Marks an order taken in the CRM as shipping free under the running free-shipping offer, or takes that off.';
