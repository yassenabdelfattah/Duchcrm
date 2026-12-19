-- Pausing an offer. Off used to stop only the warnings: every order kept
-- being counted. Now an offer can be paused and switched back on at any time,
-- and an order placed while it was paused is not counted. Orders from while it
-- was on stay counted. When it was paused and resumed is kept, so turning it
-- back on does not pull in the orders from the pause.

create table public.offer_pauses (
  id          uuid primary key default gen_random_uuid(),
  offer_id    uuid not null references public.offers (id) on delete cascade,
  paused_at   timestamptz not null default now(),
  resumed_at  timestamptz,
  paused_by   uuid default auth.uid(),
  resumed_by  uuid,
  check (resumed_at is null or resumed_at >= paused_at)
);

create index offer_pauses_offer_idx on public.offer_pauses (offer_id, paused_at);
-- One pause open at a time.
create unique index offer_pauses_open_idx on public.offer_pauses (offer_id) where resumed_at is null;

alter table public.offer_pauses enable row level security;

create policy offer_pauses_select on public.offer_pauses
  for select to authenticated
  using ((select public.has_permission('orders.read') or public.has_permission('reports.read')));

grant select on public.offer_pauses to authenticated;

-- Was the offer paused at that moment?
create or replace function public.offer_paused(p_offer_id uuid, p_at timestamptz)
returns boolean
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select exists (
    select 1 from public.offer_pauses p
     where p.offer_id = p_offer_id
       and p_at >= p.paused_at
       and (p.resumed_at is null or p_at < p.resumed_at)
  );
$$;

revoke all on function public.offer_paused(uuid, timestamptz) from public, anon;
grant execute on function public.offer_paused(uuid, timestamptz) to authenticated, service_role;

-- Switching an offer off opens a pause; switching it on closes it. However
-- it is switched (the card's button or the offer's form).
create or replace function public.offers_track_pause()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  if not new.is_active and (tg_op = 'INSERT' or old.is_active) then
    insert into public.offer_pauses (offer_id) values (new.id)
    on conflict do nothing;
  elsif new.is_active and tg_op = 'UPDATE' and not old.is_active then
    update public.offer_pauses
       set resumed_at = greatest(now(), paused_at), resumed_by = auth.uid()
     where offer_id = new.id and resumed_at is null;
  end if;
  return new;
end;
$$;

revoke all on function public.offers_track_pause() from public, anon, authenticated;

create trigger offers_track_pause
  after insert or update of is_active on public.offers
  for each row execute function public.offers_track_pause();

-- An offer already off is paused from when it was last changed.
insert into public.offer_pauses (offer_id, paused_at, paused_by)
select id, updated_at, null from public.offers where not is_active;

-- Pause or resume from the offer's card.
create or replace function public.set_offer_active(p_id uuid, p_on boolean)
returns public.offers
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_offer public.offers;
begin
  if not (public.has_permission('products.manage') or public.is_service_request()) then
    raise exception 'You may not manage offers' using errcode = 'insufficient_privilege';
  end if;

  update public.offers set is_active = p_on, updated_at = now()
   where id = p_id
  returning * into v_offer;
  if not found then
    raise exception 'Offer % not found', p_id using errcode = 'no_data_found';
  end if;
  return v_offer;
end;
$$;

revoke all on function public.set_offer_active(uuid, boolean) from public, anon;
grant execute on function public.set_offer_active(uuid, boolean) to authenticated, service_role;

-- A gift on an order placed during a pause is not the offer's.
CREATE OR REPLACE FUNCTION public.sync_offer_gifts_for_shopify_order(p_shopify_order_id bigint)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare
  v_payload  jsonb;
  v_order    public.orders;
  v_day      date;
  v_offer    public.offers;
  v_indexes  int[];
  v_value    numeric(12, 2);
  v_line_sku text;
  v_line_ttl text;
  v_line_id  uuid;
  v_matched  uuid[] := '{}';
begin
  select * into v_order from public.orders where shopify_order_id = p_shopify_order_id;
  if not found then
    return;
  end if;

  -- Newest by Shopify's own clock: webhooks can arrive out of order.
  select payload into v_payload
    from public.webhook_events
   where topic like 'orders/%'
     and payload ->> 'id' = p_shopify_order_id::text
     and payload ? 'line_items'
   order by (payload ->> 'updated_at')::timestamptz desc nulls last, received_at desc
   limit 1;
  if v_payload is null then
    return;
  end if;

  v_day := (v_order.created_at at time zone 'Africa/Cairo')::date;

  for v_offer in
    select * from public.offers
     where shopify_discount_title is not null
       and kind = 'gift'
       and v_day >= starts_on
       and (ends_on is null or v_day <= ends_on)
       -- An order placed while the offer was paused is not its.
       and not public.offer_paused(id, v_order.created_at)
  loop
    select array_agg(d.ordinality - 1)
      into v_indexes
      from jsonb_array_elements(coalesce(v_payload -> 'discount_applications', '[]'::jsonb)) with ordinality d
     where lower(btrim(d.value ->> 'title')) = lower(btrim(v_offer.shopify_discount_title));

    continue when v_indexes is null;

    select coalesce(sum((a ->> 'amount')::numeric), 0)
      into v_value
      from jsonb_array_elements(v_payload -> 'line_items') li,
           jsonb_array_elements(coalesce(li -> 'discount_allocations', '[]'::jsonb)) a
     where (a ->> 'discount_application_index')::int = any (v_indexes);

    continue when v_value <= 0;

    v_matched := v_matched || v_offer.id;

    -- The gift piece: the one line that carries (almost) all of it. A
    -- discount spread over every line names none.
    v_line_sku := null;
    v_line_ttl := null;
    v_line_id  := null;
    select li ->> 'sku', li ->> 'title'
      into v_line_sku, v_line_ttl
      from jsonb_array_elements(v_payload -> 'line_items') li
     where (select coalesce(sum((a ->> 'amount')::numeric), 0)
              from jsonb_array_elements(coalesce(li -> 'discount_allocations', '[]'::jsonb)) a
             where (a ->> 'discount_application_index')::int = any (v_indexes)) >= v_value * 0.99
     limit 1;

    if v_line_sku is not null then
      select id into v_line_id
        from public.order_line_items
       where order_id = v_order.id and sku = v_line_sku
       order by created_at
       limit 1;
    end if;

    -- In place: the value follows Shopify; the piece too, unless one was
    -- named by hand. A gift added by hand for this offer stays as it is.
    update public.order_offer_gifts
       set value_egp          = v_value,
           order_line_item_id = case when piece_by_hand then order_line_item_id else v_line_id end,
           gift_title         = case when piece_by_hand then gift_title else v_line_ttl end
     where order_id = v_order.id and offer_id = v_offer.id and source = 'shopify';

    if not found then
      insert into public.order_offer_gifts (offer_id, order_id, order_line_item_id, gift_title, value_egp, source, created_by)
      values (v_offer.id, v_order.id, v_line_id, v_line_ttl, v_value, 'shopify', null)
      on conflict (offer_id, order_id) do nothing;
    end if;
  end loop;

  -- Shopify no longer carries the discount: the gift was taken away.
  delete from public.order_offer_gifts
   where order_id = v_order.id and source = 'shopify' and not (offer_id = any (v_matched));
end;
$function$;

-- Free-shipping orders placed during a pause are not the offer's.
create or replace view public.v_offer_shipping
with (security_invoker = true) as
 SELECT f.id AS offer_id,
    f.name AS offer_name,
    o.id AS order_id,
    o.order_number,
    (o.created_at AT TIME ZONE 'Africa/Cairo'::text)::date AS ordered_on,
    COALESCE(o.ship_name, c.full_name) AS customer_name,
    o.subtotal_egp - o.discount_egp AS goods_egp,
    o.shipping_discount_egp AS waived_egp,
    o.shipping_discount_title AS discount_title,
    fee.fee_egp AS courier_fee_egp,
    o.fulfillment_status::text AS fulfillment_status,
    o.payment_status::text AS payment_status,
        CASE
            WHEN o.cancelled_at IS NOT NULL OR o.fulfillment_status = 'cancelled'::fulfillment_status THEN 'cancelled'::text
            WHEN o.fulfillment_status = ANY (ARRAY['return_in_transit'::fulfillment_status, 'returned'::fulfillment_status]) THEN 'returned'::text
            WHEN o.payment_status = 'paid'::payment_status THEN 'paid'::text
            ELSE 'pending'::text
        END AS state
   FROM offers f
     JOIN orders o ON o.shipping_discount_egp > 0::numeric AND (o.created_at AT TIME ZONE 'Africa/Cairo'::text)::date >= f.starts_on AND (f.ends_on IS NULL OR (o.created_at AT TIME ZONE 'Africa/Cairo'::text)::date <= f.ends_on) AND (f.shopify_discount_title IS NULL OR (EXISTS ( SELECT 1
           FROM unnest(string_to_array(o.shipping_discount_title, ' | '::text)) t(t)
          WHERE lower(btrim(t.t)) = lower(btrim(f.shopify_discount_title)))))
     LEFT JOIN customers c ON c.id = o.customer_id
     LEFT JOIN LATERAL ( SELECT sum(sl.fee_egp) AS fee_egp
           FROM settlement_lines sl
          WHERE sl.order_id = o.id) fee ON true
  WHERE f.kind = 'free_shipping'::text AND NOT public.offer_paused(f.id, o.created_at);

grant select on public.v_offer_shipping to authenticated;
