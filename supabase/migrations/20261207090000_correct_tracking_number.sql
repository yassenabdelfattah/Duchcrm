-- A shipment number can be corrected after the parcel has left (the owner,
-- 2026-12-07).
--
-- Until now a number could only be changed while the parcel was still here
-- waiting for Accurate (ship_order books it again). A number typed wrong and
-- noticed later - on Accurate's statement, a returned parcel that will not
-- scan, a customer quoting theirs - could not be put right, and a parcel
-- with the wrong number cannot be chased.
--
-- correct_tracking_number() changes the number on the order's parcel at any
-- stage, for whoever ships or edits orders. A number another parcel already
-- carries is refused, naming that order. The change is written into the
-- order's history, old number and new, with who made it. Our own drivers'
-- parcels carry no number and are left alone. Lines already on a statement
-- keep the number as Accurate wrote it - that is their paper - and stay tied
-- to the parcel itself, not to the number.

create or replace function public.correct_tracking_number(p_order_id uuid, p_tracking_number text)
returns public.shipments
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_order    public.orders;
  v_shipment public.shipments;
  v_tracking text := nullif(trim(p_tracking_number), '');
  v_other    text;
  v_before   text;
begin
  if not (public.has_permission('orders.ship') or public.has_permission('orders.edit') or public.is_service_request()) then
    raise exception 'You may not change shipment numbers' using errcode = 'insufficient_privilege';
  end if;

  if v_tracking is null then
    raise exception 'Enter the courier''s shipment number' using errcode = 'invalid_parameter_value';
  end if;

  select * into v_order from public.orders where id = p_order_id for update;
  if not found then
    raise exception 'Order % not found', p_order_id using errcode = 'no_data_found';
  end if;

  select * into v_shipment
    from public.shipments
   where order_id = p_order_id and direction = 'outbound' and status <> 'cancelled'
   order by created_at desc
   limit 1
   for update;

  if v_shipment.id is null then
    raise exception 'Order % has no shipment', v_order.order_number
      using errcode = 'no_data_found', hint = 'no_shipment';
  end if;

  if v_shipment.courier = 'own' then
    raise exception 'Our own driver''s deliveries carry no shipment number'
      using errcode = 'check_violation', hint = 'own_driver';
  end if;

  if v_shipment.tracking_number = v_tracking then
    return v_shipment;
  end if;

  select o.order_number into v_other
    from public.shipments s
    join public.orders o on o.id = s.order_id
   where s.tracking_number = v_tracking
     and s.courier is not distinct from v_shipment.courier
     and s.id <> v_shipment.id
   limit 1;

  if v_other is not null then
    raise exception 'Shipment number % is already on order %', v_tracking, v_other
      using errcode = 'unique_violation', hint = 'tracking_taken', detail = v_other;
  end if;

  v_before := v_shipment.tracking_number;

  update public.shipments
     set tracking_number = v_tracking
   where id = v_shipment.id
  returning * into v_shipment;

  insert into public.order_events (order_id, event_type, details, staff_id)
  values (p_order_id, 'tracking_corrected', jsonb_build_object('from', v_before, 'to', v_tracking), auth.uid());

  return v_shipment;
end;
$$;

comment on function public.correct_tracking_number(uuid, text) is
  'Changes the shipment number on an order''s parcel at any stage, refusing one '
  'another parcel carries, and writes the change into the order''s history.';

revoke execute on function public.correct_tracking_number(uuid, text) from public, anon;
grant execute on function public.correct_tracking_number(uuid, text) to authenticated, service_role;
