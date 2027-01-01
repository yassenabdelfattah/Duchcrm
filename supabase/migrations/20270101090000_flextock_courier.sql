-- ---------------------------------------------------------------------------
-- A second courier: Flextock.
--
-- The owner, 2027-01-01: Flextock delivers for us now, beside the courier we
-- had (Accurate, shown as Qemma from today). Everything that follows the
-- money already tells our own driver from an outside courier and nothing
-- more, so a parcel marked as Flextock's is collected for, returned, settled
-- and handed over as any other. What was missing was saying so: every
-- booking was Accurate's, and so was every statement.
--
-- A booking now says which courier took it, and can be moved to the other
-- while the parcel is still here. A statement is one courier's: it takes only
-- that courier's parcels, and says so when handed another's.
--
-- No shipment, statement or order is changed by this migration: what is
-- booked stays with the courier it was booked with.
-- ---------------------------------------------------------------------------

-- The couriers that collect from us. Our own driver is not one of them.
create or replace function public.is_outside_courier(p_courier text)
returns boolean
language sql
immutable
as $$
  select p_courier in ('accurate', 'flextock');
$$;

-- --- Booking ------------------------------------------------------------------

drop function public.ship_order(uuid, text);

-- As it stood, with the courier the parcel is booked with.
CREATE FUNCTION public.ship_order(p_order_id uuid, p_tracking_number text, p_courier text DEFAULT 'accurate'::text)
 RETURNS shipments
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_order    public.orders;
  v_existing public.shipments;
  v_shipment public.shipments;
  v_tracking text := nullif(trim(p_tracking_number), '');
  v_courier  text := coalesce(nullif(trim(p_courier), ''), 'accurate');
begin
  if not (public.has_permission('orders.ship') or public.is_service_request()) then
    raise exception 'You may not ship orders' using errcode = 'insufficient_privilege';
  end if;

  if not public.is_outside_courier(v_courier) then
    raise exception 'Unknown courier %', v_courier
      using errcode = 'invalid_parameter_value', hint = 'unknown_courier';
  end if;

  -- A parcel with no number cannot be chased if it goes missing.
  if v_tracking is null then
    raise exception 'Enter the courier''s shipment number'
      using errcode = 'invalid_parameter_value';
  end if;

  select * into v_order from public.orders where id = p_order_id for update;
  if not found then
    raise exception 'Order % not found', p_order_id using errcode = 'no_data_found';
  end if;

  if v_order.cancelled_at is not null or v_order.fulfillment_status = 'cancelled' then
    raise exception 'Order % is cancelled', v_order.order_number
      using errcode = 'check_violation';
  end if;

  if v_order.fulfillment_status in ('awaiting_confirmation', 'confirmed', 'ready_to_pack', 'packed') then
    -- Booked, not handed over: the parcel is still here. Same amount the
    -- courier collects as before - the goods plus the shipping the customer
    -- agreed to pay; a prepaid order collects nothing.
    insert into public.shipments (
      order_id, courier, tracking_number, direction, status, cod_amount_egp
    )
    values (
      p_order_id, v_courier, v_tracking, 'outbound', 'awaiting_pickup',
      case when v_order.payment_method = 'cod'
           then v_order.total_egp + v_order.shipping_egp - least(v_order.shipping_prepaid_egp, v_order.shipping_egp)
           else 0 end
    )
    returning * into v_shipment;

  elsif v_order.fulfillment_status = 'awaiting_pickup' then
    -- Already booked and still here: a corrected number replaces the old one.
    select * into v_existing
      from public.shipments
     where order_id = p_order_id and direction = 'outbound' and status <> 'cancelled'
     order by created_at desc
     limit 1
     for update;

    if v_existing.id is null or v_existing.courier = 'own' or v_existing.handed_over_at is not null then
      raise exception 'Order % is already out', v_order.order_number
        using errcode = 'check_violation';
    end if;

    -- Still here, so the courier can be changed with the number.
    update public.shipments
       set tracking_number = v_tracking,
           courier         = v_courier,
           status          = 'awaiting_pickup'
     where id = v_existing.id
    returning * into v_shipment;

  else
    raise exception 'Order % is already out (it is %)', v_order.order_number, v_order.fulfillment_status
      using errcode = 'check_violation';
  end if;

  -- The status trigger writes the order_events row, with who did it.
  update public.orders
     set fulfillment_status = 'awaiting_pickup'
   where id = p_order_id
     and fulfillment_status <> 'awaiting_pickup';

  return v_shipment;
end;
$function$;

revoke execute on function public.ship_order(uuid, text, text) from public, anon;
grant execute on function public.ship_order(uuid, text, text) to authenticated, service_role;

-- --- Statements ---------------------------------------------------------------

drop function public.lookup_shipment_for_settlement(text);

-- As it stood, looking among the statement's courier's parcels first.
CREATE FUNCTION public.lookup_shipment_for_settlement(p_tracking text, p_courier text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_shipment public.shipments;
  v_order    public.orders;
  v_customer public.customers;
  v_settled  record;
begin
  if not (public.is_admin() or public.has_permission('settlements.manage') or public.is_service_request()) then
    raise exception 'Only an admin or stock manager may read settlements'
      using errcode = 'insufficient_privilege';
  end if;

  -- Two couriers can hand out the same number: the statement's own first.
  select * into v_shipment
    from public.shipments
   where tracking_number = trim(p_tracking)
   order by (courier is not distinct from p_courier) desc, created_at desc
   limit 1;

  if v_shipment.id is null then
    return jsonb_build_object('found', false, 'tracking_number', trim(p_tracking));
  end if;

  select * into v_order from public.orders where id = v_shipment.order_id;
  select * into v_customer from public.customers where id = v_order.customer_id;

  -- Already on a statement. Worth knowing before it is keyed a second time.
  select s.reference, s.id into v_settled
    from public.settlement_lines sl
    join public.courier_settlements s on s.id = sl.settlement_id
   where sl.order_id = v_order.id
   limit 1;

  return jsonb_build_object(
    'found', true,
    'tracking_number', v_shipment.tracking_number,
    'order_number', v_order.order_number,
    'fulfillment_status', v_order.fulfillment_status,
    'payment_status', v_order.payment_status,
    'payment_method', v_order.payment_method,
    'prepaid', v_shipment.cod_amount_egp = 0,
    'customer_name', coalesce(v_order.ship_name, v_customer.full_name),
    'governorate', coalesce(v_order.ship_governorate, v_customer.governorate),
    'goods_egp', v_order.total_egp
                 - case when v_order.fulfillment_status = 'delivered'
                        then public.order_returned_off_egp(v_order.id) else 0 end,
    'shipping_egp', v_order.shipping_egp,
    -- What their statement should say for it, delivered: collected at the
    -- door, and charged to carry it - the shipping the customer was charged.
    'expected_egp', public.settlement_goods(v_shipment.id) + public.settlement_door_shipping(v_shipment.id),
    'door_shipping_egp', public.settlement_door_shipping(v_shipment.id),
    'fee_egp', v_order.shipping_egp,
    'already_on', v_settled.reference,
    -- What the customer took: a piece refused at the door is not on it.
    'items', (
      select coalesce(jsonb_agg(jsonb_build_object(
               'sku', li.sku,
               'title', li.title,
               'variant_title', li.variant_title,
               'quantity', li.quantity - r.refused,
               'unit_price_egp', li.unit_price_egp,
               'total_egp', round(li.total_egp * (li.quantity - r.refused) / li.quantity, 2)
             ) order by li.created_at), '[]'::jsonb)
        from public.order_line_items li
       cross join lateral (
         select case when v_order.fulfillment_status = 'delivered'
                     then public.order_line_refused(li.id) else 0 end as refused
       ) r
       where li.order_id = v_order.id
         and li.quantity > r.refused
    )
  );
end;
$function$;

revoke execute on function public.lookup_shipment_for_settlement(text, text) from public, anon;
grant execute on function public.lookup_shipment_for_settlement(text, text) to authenticated, service_role;

-- As it stood, taking only the statement's courier's parcels.
CREATE OR REPLACE FUNCTION public.add_settlement_line(p_settlement_id uuid, p_tracking_number text, p_outcome settlement_outcome, p_collected_egp numeric DEFAULT NULL::numeric, p_fee_egp numeric DEFAULT NULL::numeric, p_note text DEFAULT NULL::text)
 RETURNS settlement_lines
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_shipment  public.shipments;
  v_order     public.orders;
  v_line      public.settlement_lines;
  v_expected  numeric(12, 2);
  v_shipping  numeric(12, 2);
  v_collected numeric(12, 2);
  v_fee       numeric(12, 2);
  v_courier   text;
begin
  if not (public.is_admin() or public.has_permission('settlements.manage') or public.is_service_request()) then
    raise exception 'Only an admin or stock manager may enter a settlement'
      using errcode = 'insufficient_privilege';
  end if;

  if not exists (
    select 1 from public.courier_settlements
     where id = p_settlement_id and status = 'draft'
  ) then
    raise exception 'Settlement % is not open for editing', p_settlement_id
      using errcode = 'check_violation';
  end if;

  select courier into v_courier from public.courier_settlements where id = p_settlement_id;

  -- Two couriers can hand out the same number: this statement's own first.
  select * into v_shipment
    from public.shipments
   where tracking_number = trim(p_tracking_number)
   order by (courier = v_courier) desc, created_at desc
   limit 1;

  -- A statement is one courier's: another's parcel is on another's statement.
  if v_shipment.id is not null and v_shipment.courier is distinct from v_courier then
    raise exception 'Parcel % is with another courier (%), not this statement''s', trim(p_tracking_number), v_shipment.courier
      using errcode = 'check_violation', hint = 'other_courier', detail = v_shipment.courier;
  end if;

  -- Run unconditionally rather than inside an "if found", so v_order is always
  -- assigned - to a row, or to nulls. A line whose code matches nothing is
  -- still recorded, and shows up as unmatched on the settlement total.
  select * into v_order from public.orders where id = v_shipment.order_id;

  v_expected := public.settlement_goods(v_shipment.id);
  v_shipping := public.settlement_door_shipping(v_shipment.id);

  if v_order.id is not null and exists (
    select 1 from public.settlement_lines
     where settlement_id = p_settlement_id and order_id = v_order.id
  ) then
    raise exception '% is already on this statement', v_order.order_number
      using errcode = 'unique_violation', hint = 'duplicate_settlement_line';
  end if;

  -- Filled in as Accurate's statement should read, so a normal delivery needs
  -- nothing typed: they collected the goods and the shipping, and charged the
  -- shipping. A return collected nothing; its fee is theirs to say.
  v_collected := coalesce(
    p_collected_egp,
    case when p_outcome = 'delivered' then coalesce(v_expected, 0) + coalesce(v_shipping, 0) else 0 end
  );
  v_fee := coalesce(
    p_fee_egp,
    case when p_outcome = 'delivered' then coalesce(v_order.shipping_egp, 0) else 0 end
  );

  insert into public.settlement_lines (
    settlement_id, order_id, shipment_id, tracking_number,
    outcome, collected_egp, fee_egp, expected_egp, customer_shipping_egp, note
  )
  values (
    p_settlement_id, v_order.id, v_shipment.id, trim(p_tracking_number),
    p_outcome, v_collected, v_fee, v_expected, v_shipping, p_note
  )
  returning * into v_line;

  return v_line;
end;
$function$;

-- As it stood. Appended: courier, so a statement lists its own courier's parcels.
create or replace view public.v_awaiting_settlement with (security_invoker = on) as
 SELECT o.id AS order_id,
    o.order_number,
    o.fulfillment_status,
    o.total_egp,
    o.shipping_egp,
    s.tracking_number,
    s.cod_amount_egp,
    s.delivered_at,
    s.returned_at,
    COALESCE(s.delivered_at, s.returned_at, s.handed_over_at) AS settled_from,
    EXTRACT(epoch FROM now() - COALESCE(s.delivered_at, s.returned_at, s.handed_over_at)) / 86400::numeric AS days_waiting,
    COALESCE(o.ship_name, c.full_name) AS customer_name,
    COALESCE(o.ship_governorate, c.governorate) AS governorate,
    s.courier
   FROM orders o
     JOIN shipments s ON s.order_id = o.id AND s.direction = 'outbound'::shipment_direction
     LEFT JOIN customers c ON c.id = o.customer_id
  WHERE (o.fulfillment_status = ANY (ARRAY['delivered'::fulfillment_status, 'returned'::fulfillment_status])) AND o.payment_status = 'pending'::payment_status AND s.courier <> 'own'::text AND s.status <> 'cancelled'::shipment_status AND NOT (EXISTS ( SELECT 1
           FROM settlement_lines sl
          WHERE sl.order_id = o.id));
