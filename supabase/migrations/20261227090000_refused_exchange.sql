-- ---------------------------------------------------------------------------
-- An exchange's replacement refused at the door.
--
-- The owner, 2026-12-27: #1658's Black jacket was exchanged for a Beige one
-- (W2612-00116). Accurate brought the Black back, and then the Beige too:
-- the customer refused it and is getting the 700 back. The Black was checked
-- in; the Beige could not be, because the Returns screen took the parcel for
-- the exchange's old piece, already received.
--
-- 1. Looked up while the old piece is in and the replacement is still out
--    with the courier, the replacement is a parcel of its own coming back:
--    record it refused and check it in, as any other.
-- 2. refund_refused_exchange: once the replacement has come back (or was
--    cancelled), the exchange becomes a return for money - the old piece's
--    price owed back to the customer when they had paid for it, and
--    recorded as paid back on the order as usual.
--
-- No order or return is changed by this migration.
-- ---------------------------------------------------------------------------

-- As in 20261102090000, with the replacement coming back.
create or replace function public.lookup_return_by_order_number(p_order_number text)
returns jsonb
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
  v_order    public.orders;
  v_customer public.customers;
  v_shipment public.shipments;
  v_return   public.returns;
  v_state    text;
  v_type     public.return_type;
begin
  if not public.is_staff() and not public.is_service_request() then
    raise exception 'Not an active staff member' using errcode = 'insufficient_privilege';
  end if;

  select * into v_order
    from public.orders
   where upper(trim(order_number)) in (
           upper(trim(p_order_number)),
           '#' || upper(trim(p_order_number))
         );

  if v_order.id is null then
    return jsonb_build_object('state', 'not_found', 'order_number', trim(p_order_number));
  end if;

  select * into v_customer from public.customers where id = v_order.customer_id;

  -- Carried through for the receipt line and for a courier-shipped order
  -- that also happens to have a code, so the screen is not blank for it.
  select * into v_shipment
    from public.shipments
   where order_id = v_order.id and direction = 'outbound'
   order by created_at desc
   limit 1;

  -- Typed as the replacement's number, it is that exchange's old piece -
  -- not a fresh return of the replacement.
  select * into v_return
    from public.returns
   where order_id = v_order.id
      or (type = 'exchange' and replacement_order_id = v_order.id)
   -- The order's own return first: a refused replacement's, once recorded.
   order by (order_id = v_order.id) desc, created_at desc
   limit 1;

  v_state := case
    -- The replacement of an exchange whose old piece is already in, coming
    -- back itself: refused at the door. It is its own return (2026-12-27).
    when v_return.type = 'exchange' and v_return.replacement_order_id = v_order.id
         and v_return.status in ('received', 'closed')
         and v_order.fulfillment_status in ('in_transit', 'out_for_delivery',
                                            'delivery_failed', 'return_in_transit')
      then 'needs_failure_record'
    -- Back, but the customer still has pieces of a delivered order: those can
    -- come back too.
    when v_return.id is not null and v_return.status in ('received', 'closed')
         and v_order.fulfillment_status = 'delivered'
         and exists (select 1 from public.order_line_items li
                      where li.order_id = v_order.id and public.order_line_remaining(li.id) > 0)
      then 'needs_post_delivery_record'
    when v_return.id is not null and v_return.status in ('received', 'closed')
      then 'already_received'
    when v_return.id is not null then 'ready_to_receive'
    -- Handed to the customer already - whether that was over the counter
    -- or, someday, a courier delivery this system can recognise as such.
    when v_order.fulfillment_status = 'delivered'
      then 'needs_post_delivery_record'
    when v_order.fulfillment_status in ('in_transit', 'out_for_delivery',
                                        'delivery_failed', 'return_in_transit')
      then 'needs_failure_record'
    else 'not_returnable'
  end;

  -- The exchange is done with: what this parcel is, is the replacement.
  if v_state = 'needs_failure_record' then
    v_return := null;
  end if;

  -- The return this will be, for whether its value is owed back.
  v_type := case v_state
    when 'ready_to_receive' then v_return.type
    when 'needs_post_delivery_record' then 'post_delivery'
    else 'failed_delivery'
  end;

  return jsonb_build_object(
    'state', v_state,
    'tracking_number', v_shipment.tracking_number,
    'order', jsonb_build_object(
      'id', v_order.id,
      'order_number', v_order.order_number,
      'fulfillment_status', v_order.fulfillment_status,
      'payment_method', v_order.payment_method,
      'total_egp', v_order.total_egp,
      'customer_name', v_customer.full_name,
      'customer_phone', v_customer.phone,
      'governorate', v_customer.governorate
    ),
    'return', case
      when v_return.id is null or v_state = 'needs_post_delivery_record' then null
      else jsonb_build_object(
        'id', v_return.id,
        'type', v_return.type,
        'reason', v_return.reason,
        'status', v_return.status
      )
    end,
    'exchange', case when v_return.type = 'exchange' and v_state <> 'needs_post_delivery_record'
      then jsonb_build_object(
        'original_order_number', (select x.order_number from public.orders x where x.id = v_return.order_id),
        'replacement_order_number', (select x.order_number from public.orders x where x.id = v_return.replacement_order_id)
      ) end,
    'refunded', public.return_is_refunded(coalesce(v_return.order_id, v_order.id), v_type),
    'lines', case when v_state = 'ready_to_receive' then public.return_lines_json(v_return.id)
                  else '[]'::jsonb end,
    'order_lines', public.order_lines_json(v_order.id)
  );
end;
$$;


create or replace function public.lookup_return_by_tracking(p_tracking text)
returns jsonb
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
  v_shipment public.shipments;
  v_order    public.orders;
  v_return   public.returns;
  v_customer public.customers;
  v_state    text;
begin
  if not public.is_staff() and not public.is_service_request() then
    raise exception 'Not an active staff member' using errcode = 'insufficient_privilege';
  end if;

  select * into v_shipment
    from public.shipments
   where tracking_number = trim(p_tracking)
   order by created_at desc
   limit 1;

  if v_shipment.id is null then
    return jsonb_build_object('state', 'not_found', 'tracking_number', trim(p_tracking));
  end if;

  select * into v_order from public.orders where id = v_shipment.order_id;
  select * into v_customer from public.customers where id = v_order.customer_id;

  -- Or the exchange whose replacement went out in this parcel: the courier
  -- collected the old piece on the same visit.
  select * into v_return
    from public.returns
   where outbound_shipment_id = v_shipment.id
      or (type = 'exchange' and replacement_order_id = v_shipment.order_id)
   -- The parcel's own return first: a refused replacement's, once recorded.
   order by (outbound_shipment_id = v_shipment.id) desc nulls last, created_at desc
   limit 1;

  v_state := case
    -- The replacement of an exchange whose old piece is already in, coming
    -- back itself: refused at the door. It is its own return (2026-12-27).
    when v_return.type = 'exchange' and v_return.replacement_order_id = v_order.id
         and v_return.status in ('received', 'closed')
         and v_order.fulfillment_status in ('in_transit', 'out_for_delivery',
                                            'delivery_failed', 'return_in_transit')
      then 'needs_failure_record'
    -- Fully accounted for. Scanning it again says so rather than inviting a
    -- second count of the same parcel.
    when v_return.id is not null and v_return.status in ('received', 'closed')
      then 'already_received'
    -- A return still marked short stays open on purpose: the missing piece
    -- may turn up next week, and it should be recordable when it does.
    -- receive_return only ever moves the difference, so scanning a short
    -- parcel again cannot add the same garments to stock twice.
    when v_return.id is not null then 'ready_to_receive'
    -- The parcel is on the table but nobody recorded the failure when the
    -- courier rang. Rather than making someone go and do that first, the
    -- screen offers to record it and check it in as one action.
    when v_order.fulfillment_status in ('in_transit', 'out_for_delivery',
                                        'delivery_failed', 'return_in_transit')
      then 'needs_failure_record'
    else 'not_returnable'
  end;

  -- The exchange is done with: what this parcel is, is the replacement.
  if v_state = 'needs_failure_record' then
    v_return := null;
  end if;

  return jsonb_build_object(
    'state', v_state,
    'tracking_number', v_shipment.tracking_number,
    'order', jsonb_build_object(
      'id', v_order.id,
      'order_number', v_order.order_number,
      'fulfillment_status', v_order.fulfillment_status,
      'payment_method', v_order.payment_method,
      'total_egp', v_order.total_egp,
      'customer_name', v_customer.full_name,
      'customer_phone', v_customer.phone,
      'governorate', v_customer.governorate
    ),
    'return', case
      when v_return.id is null then null
      else jsonb_build_object(
        'id', v_return.id,
        'type', v_return.type,
        'reason', v_return.reason,
        'status', v_return.status
      )
    end,
    'exchange', case when v_return.type = 'exchange' then jsonb_build_object(
      'original_order_number', (select x.order_number from public.orders x where x.id = v_return.order_id),
      'replacement_order_number', (select x.order_number from public.orders x where x.id = v_return.replacement_order_id)
    ) end,
    -- What comes back is owed to the customer rather than taken off the bill.
    'refunded', public.return_is_refunded(
      coalesce(v_return.order_id, v_order.id),
      coalesce(v_return.type, 'failed_delivery'::public.return_type)
    ),
    'lines', public.return_lines_json(v_return.id),
    -- What went out, for the case where no return exists yet and the screen
    -- has to show the packer what to expect in the parcel.
    'order_lines', public.order_lines_json(v_order.id)
  );
end;
$$;


-- --- The exchange refused: the money back instead ---------------------------

create or replace function public.refund_refused_exchange(p_order_id uuid)
returns public.returns
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_order       public.orders;
  v_return      public.returns;
  v_replacement public.orders;
  v_value       numeric(12, 2);
begin
  if not (public.has_permission('orders.settle') or public.is_service_request()) then
    raise exception 'You may not record money owed back' using errcode = 'insufficient_privilege';
  end if;

  select * into v_order from public.orders where id = p_order_id for update;
  if not found then
    raise exception 'Order % not found', p_order_id using errcode = 'no_data_found';
  end if;

  select * into v_return
    from public.returns
   where order_id = p_order_id and type = 'exchange' and replacement_order_id is not null
     and status in ('received', 'closed')
   order by created_at desc
   limit 1
   for update;
  if not found then
    raise exception 'Order % has no exchange whose old piece came back', v_order.order_number
      using errcode = 'check_violation', hint = 'no_exchange';
  end if;

  select * into v_replacement from public.orders where id = v_return.replacement_order_id;
  if v_replacement.fulfillment_status not in ('return_in_transit', 'returned', 'delivery_failed', 'cancelled') then
    raise exception 'The replacement % is with the customer', v_replacement.order_number
      using errcode = 'check_violation', hint = 'replacement_kept';
  end if;

  -- What came back, at what it sold for.
  select coalesce(round(sum(public.order_line_unit_value(rl.order_line_item_id) * rl.quantity_received), 2), 0)
    into v_value
    from public.return_lines rl
   where rl.return_id = v_return.id;

  update public.returns
     set type       = 'post_delivery',
         value_egp  = v_value,
         refund_egp = case when public.return_is_refunded(p_order_id, 'post_delivery') then v_value else 0 end,
         note       = concat_ws(E'\n', note, 'Exchange refused: ' || v_replacement.order_number || ' came back'),
         updated_at = now()
   where id = v_return.id
  returning * into v_return;

  insert into public.order_events (order_id, event_type, note, details, staff_id)
  values (p_order_id, 'exchange_refused', 'Replacement ' || v_replacement.order_number || ' came back',
          jsonb_build_object('return_id', v_return.id, 'refund_egp', v_return.refund_egp), auth.uid());

  return v_return;
end;
$$;

revoke execute on function public.refund_refused_exchange(uuid) from public, anon;
grant execute on function public.refund_refused_exchange(uuid) to authenticated, service_role;

comment on function public.refund_refused_exchange(uuid) is
  'An exchange whose replacement came back: the old piece becomes a return, its price owed back if it was paid for.';
