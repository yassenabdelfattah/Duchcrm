-- An order that was shipped can be taken back to "to ship" (the owner,
-- 2026-12-07): booked with Accurate by mistake, the wrong parcel labelled,
-- picked up by mistake, or handed to our driver and brought back.
--
-- unfulfill_order() cancels the order's parcel - the row stays, cancelled,
-- for the record, its number moved into the order's history so the same
-- number can be booked again - and puts the order back where it was before it was
-- shipped (ready to pack or packed, as its history says), so it is in the
-- packing queue again and can be shipped afresh with a new number.
--
-- From booked (awaiting pickup), picked up (in transit), or out for
-- delivery. Not once delivered (that is undo_delivered), nor once it failed
-- or is coming back (that is a return). Refused when Accurate already put
-- the parcel on a statement, or a return was opened for it: money or goods
-- are already moving against that parcel. Shipping moved no stock and told
-- Shopify nothing, so neither changes here. Accurate's own booking is not
-- cancelled by this - that is done in their system.

create or replace function public.unfulfill_order(p_order_id uuid, p_reason text default null)
returns public.orders
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_order    public.orders;
  v_shipment public.shipments;
  v_back_to  public.fulfillment_status;
begin
  if not (public.has_permission('orders.ship') or public.is_service_request()) then
    raise exception 'You may not unship orders' using errcode = 'insufficient_privilege';
  end if;

  select * into v_order from public.orders where id = p_order_id for update;
  if not found then
    raise exception 'Order % not found', p_order_id using errcode = 'no_data_found';
  end if;

  if v_order.fulfillment_status not in ('awaiting_pickup', 'in_transit', 'out_for_delivery') then
    raise exception 'Order % is not out (it is %)', v_order.order_number, v_order.fulfillment_status
      using errcode = 'check_violation', hint = 'not_shipped';
  end if;

  select * into v_shipment
    from public.shipments
   where order_id = p_order_id and direction = 'outbound' and status <> 'cancelled'
   order by created_at desc
   limit 1
   for update;

  if exists (select 1 from public.settlement_lines where order_id = p_order_id) then
    raise exception 'Order % is on a courier statement', v_order.order_number
      using errcode = 'check_violation', hint = 'on_statement';
  end if;

  if exists (select 1 from public.returns where order_id = p_order_id) then
    raise exception 'Order % has a return opened', v_order.order_number
      using errcode = 'check_violation', hint = 'has_return';
  end if;

  -- Where it was before it was shipped, as its history says; packed if the
  -- history does not say.
  select e.from_fulfillment into v_back_to
    from public.order_events e
   where e.order_id = p_order_id
     and e.from_fulfillment in ('awaiting_confirmation', 'confirmed', 'ready_to_pack', 'packed')
     and e.to_fulfillment in ('awaiting_pickup', 'in_transit', 'out_for_delivery')
   order by e.created_at desc
   limit 1;
  v_back_to := coalesce(v_back_to, 'packed');

  if v_shipment.id is not null then
    update public.shipments set status = 'cancelled', tracking_number = null where id = v_shipment.id;
  end if;

  insert into public.order_events (order_id, event_type, note, details, staff_id)
  values (p_order_id, 'unfulfilled', nullif(trim(p_reason), ''),
          jsonb_build_object('tracking_number', v_shipment.tracking_number, 'courier', v_shipment.courier,
                             'was', v_order.fulfillment_status),
          auth.uid());

  -- The status trigger writes the status change itself, with who did it.
  update public.orders
     set fulfillment_status = v_back_to
   where id = p_order_id
  returning * into v_order;

  return v_order;
end;
$$;

comment on function public.unfulfill_order(uuid, text) is
  'Takes a shipped order back to to-ship: cancels its parcel and restores the '
  'status it had before shipping. Refused once delivered, on a statement, or '
  'with a return. Moves no stock.';

revoke execute on function public.unfulfill_order(uuid, text) from public, anon;
grant execute on function public.unfulfill_order(uuid, text) to authenticated, service_role;
