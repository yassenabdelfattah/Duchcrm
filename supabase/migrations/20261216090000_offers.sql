-- Offers: what each one has given away, against its budget (the owner,
-- 2026-12-16).
--
-- The winter offer gives a free gift with winter orders of 2,000 or more, on
-- a budget of 10,000. Until now the only record of a gift was a discount in
-- Shopify, with no total anywhere, nothing in the statements, and nothing to
-- say the budget was running out.
--
-- An offer is a name, the title of its discount in Shopify, a budget, its
-- dates and a switch. Each order that got its gift has one row in
-- order_offer_gifts, worth what the gift was taken off for:
--   shopify  read from the order Shopify sent: a discount whose title is the
--            offer's - automatic or typed by hand - and what it took off. Read
--            again every time Shopify sends the order, so a gift added or
--            taken away there follows here.
--   manual   added on the order in the CRM, for a gift given any other way: a
--            discount with another title, a shop sale, an order by message.
--
-- A gift counts against the budget from the moment it is ordered. It stops
-- counting when the order is cancelled, refused or sent back, or the gift
-- piece itself comes back: then it was not given. Of what counts, "pending"
-- is still to be paid for and "paid" is in. The CRM warns when the budget is
-- running out; the offer is switched off in Shopify by hand (the owner's
-- choice, 2026-12-16) - the CRM is not allowed to touch Shopify's discounts.
--
-- Valued at what the gift sells for, as the budget was set.

create table public.offers (
  id                     uuid primary key default gen_random_uuid(),
  name                   text not null check (length(btrim(name)) between 1 and 80),
  -- The title of its discount in Shopify, matched without regard to case.
  shopify_discount_title text,
  budget_egp             numeric(12, 2) not null check (budget_egp >= 0),
  starts_on              date not null,
  ends_on                date,
  is_active              boolean not null default true,
  -- The share of the budget used at which the CRM starts warning.
  warn_at_pct            integer not null default 80 check (warn_at_pct between 1 and 100),
  created_at             timestamptz not null default now(),
  updated_at             timestamptz not null default now(),
  check (ends_on is null or ends_on >= starts_on)
);

create trigger offers_touch_updated_at
  before update on public.offers
  for each row execute function public.touch_updated_at();

create table public.order_offer_gifts (
  id                  uuid primary key default gen_random_uuid(),
  offer_id            uuid not null references public.offers (id) on delete cascade,
  order_id            uuid not null references public.orders (id) on delete cascade,
  -- The gift piece, when it is known; a discount spread over the whole order
  -- does not say which piece it was.
  order_line_item_id  uuid references public.order_line_items (id) on delete set null,
  gift_title          text,
  value_egp           numeric(12, 2) not null check (value_egp > 0),
  source              text not null check (source in ('shopify', 'manual')),
  note                text,
  created_by          uuid references public.staff (id) on delete set null default auth.uid(),
  created_at          timestamptz not null default now(),
  unique (offer_id, order_id)
);

create index order_offer_gifts_order_idx on public.order_offer_gifts (order_id);

comment on table public.order_offer_gifts is
  'One row per order that got an offer''s gift, worth what the gift was taken '
  'off for. source shopify is read from the order''s discounts; manual was '
  'added in the CRM.';

alter table public.offers enable row level security;
alter table public.order_offer_gifts enable row level security;

create policy offers_select on public.offers
  for select to authenticated
  using ((select public.has_permission('orders.read') or public.has_permission('reports.read')));

create policy order_offer_gifts_select on public.order_offer_gifts
  for select to authenticated
  using ((select public.has_permission('orders.read') or public.has_permission('reports.read')));

grant select on public.offers, public.order_offer_gifts to authenticated;
revoke insert, update, delete on public.offers, public.order_offer_gifts from authenticated, anon;

-- --- Reading the gift off what Shopify sent ------------------------------------------------

-- The newest copy of the order Shopify sent decides - newest by Shopify's
-- updated_at, since webhooks can arrive out of order: its discounts whose
-- title is an offer's, and what they took off. An order placed outside an
-- offer's dates is not its gift.
create or replace function public.sync_offer_gifts_for_shopify_order(p_shopify_order_id bigint)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_payload  jsonb;
  v_order    public.orders;
  v_day      date;
  v_offer    public.offers;
  v_indexes  int[];
  v_value    numeric(12, 2);
  v_line     jsonb;
  v_line_sku text;
  v_line_ttl text;
  v_line_id  uuid;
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

  delete from public.order_offer_gifts where order_id = v_order.id and source = 'shopify';

  for v_offer in
    select * from public.offers
     where shopify_discount_title is not null
       and v_day >= starts_on
       and (ends_on is null or v_day <= ends_on)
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

    -- A gift already added by hand for this order and offer stays as it is.
    insert into public.order_offer_gifts (offer_id, order_id, order_line_item_id, gift_title, value_egp, source, created_by)
    values (v_offer.id, v_order.id, v_line_id, v_line_ttl, v_value, 'shopify', null)
    on conflict (offer_id, order_id) do nothing;
  end loop;
end;
$$;

revoke execute on function public.sync_offer_gifts_for_shopify_order(bigint) from public, anon, authenticated;
grant execute on function public.sync_offer_gifts_for_shopify_order(bigint) to service_role;

-- Every time an order from Shopify has been taken in. Never in the way of
-- taking it in: a failure here is a warning in the log, not a lost order.
create or replace function public.webhook_events_offer_gifts()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  if new.topic like 'orders/%' and new.payload ? 'line_items' and (new.payload ->> 'id') ~ '^\d+$' then
    begin
      perform public.sync_offer_gifts_for_shopify_order((new.payload ->> 'id')::bigint);
    exception when others then
      raise warning 'offer gifts for Shopify order %: %', new.payload ->> 'id', sqlerrm;
    end;
  end if;
  return null;
end;
$$;

create trigger webhook_events_offer_gifts
  after insert or update of status on public.webhook_events
  for each row
  when (new.status in ('processed', 'ignored'))
  execute function public.webhook_events_offer_gifts();

-- Every Shopify order sent since an offer started, read again: on saving an
-- offer, so the gifts given before it was entered are counted too.
create or replace function public.sync_offer_gifts(p_offer_id uuid)
returns integer
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_offer public.offers;
  v_id    bigint;
  v_count integer := 0;
begin
  select * into v_offer from public.offers where id = p_offer_id;
  if not found then
    return 0;
  end if;

  for v_id in
    select distinct (payload ->> 'id')::bigint
      from public.webhook_events
     where topic like 'orders/%'
       and payload ? 'line_items'
       and (payload ->> 'id') ~ '^\d+$'
       and received_at >= (v_offer.starts_on - 1)::timestamp at time zone 'Africa/Cairo'
  loop
    perform public.sync_offer_gifts_for_shopify_order(v_id);
    v_count := v_count + 1;
  end loop;

  return v_count;
end;
$$;

revoke execute on function public.sync_offer_gifts(uuid) from public, anon, authenticated;
grant execute on function public.sync_offer_gifts(uuid) to service_role;

-- --- Writing offers and gifts ------------------------------------------------------------------

create or replace function public.save_offer(
  p_id                     uuid,
  p_name                   text,
  p_shopify_discount_title text,
  p_budget_egp             numeric,
  p_starts_on              date,
  p_ends_on                date default null,
  p_is_active              boolean default true,
  p_warn_at_pct            integer default 80
)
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

  if p_id is null then
    insert into public.offers (name, shopify_discount_title, budget_egp, starts_on, ends_on, is_active, warn_at_pct)
    values (btrim(p_name), nullif(btrim(p_shopify_discount_title), ''), p_budget_egp, p_starts_on, p_ends_on,
            coalesce(p_is_active, true), coalesce(p_warn_at_pct, 80))
    returning * into v_offer;
  else
    update public.offers
       set name                   = btrim(p_name),
           shopify_discount_title = nullif(btrim(p_shopify_discount_title), ''),
           budget_egp             = p_budget_egp,
           starts_on              = p_starts_on,
           ends_on                = p_ends_on,
           is_active              = coalesce(p_is_active, is_active),
           warn_at_pct            = coalesce(p_warn_at_pct, warn_at_pct)
     where id = p_id
    returning * into v_offer;
    if not found then
      raise exception 'Offer % not found', p_id using errcode = 'no_data_found';
    end if;
  end if;

  -- What Shopify already sent under its title, counted now.
  perform public.sync_offer_gifts(v_offer.id);
  return v_offer;
end;
$$;

revoke execute on function public.save_offer(uuid, text, text, numeric, date, date, boolean, integer) from public, anon;
grant execute on function public.save_offer(uuid, text, text, numeric, date, date, boolean, integer) to authenticated, service_role;

-- A gift given some way Shopify did not name: added on the order by hand.
create or replace function public.add_offer_gift(
  p_order_id   uuid,
  p_offer_id   uuid,
  p_value_egp  numeric,
  p_gift_title text default null,
  p_note       text default null
)
returns public.order_offer_gifts
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_gift public.order_offer_gifts;
  v_line uuid;
begin
  if not (public.has_permission('orders.edit') or public.is_service_request()) then
    raise exception 'You may not add offer gifts' using errcode = 'insufficient_privilege';
  end if;

  if p_value_egp is null or p_value_egp <= 0 then
    raise exception 'A gift is worth more than nothing' using errcode = 'invalid_parameter_value';
  end if;

  if exists (select 1 from public.order_offer_gifts where order_id = p_order_id and offer_id = p_offer_id) then
    raise exception 'This order already has this offer''s gift'
      using errcode = 'unique_violation', hint = 'already_gift';
  end if;

  -- The gift piece, when one line of the order is called what was typed.
  if nullif(btrim(p_gift_title), '') is not null then
    select id into v_line
      from public.order_line_items
     where order_id = p_order_id and lower(title) = lower(btrim(p_gift_title))
     order by created_at
     limit 1;
  end if;

  insert into public.order_offer_gifts (offer_id, order_id, order_line_item_id, gift_title, value_egp, source, note)
  values (p_offer_id, p_order_id, v_line, nullif(btrim(p_gift_title), ''), p_value_egp, 'manual', nullif(btrim(p_note), ''))
  returning * into v_gift;

  return v_gift;
end;
$$;

revoke execute on function public.add_offer_gift(uuid, uuid, numeric, text, text) from public, anon;
grant execute on function public.add_offer_gift(uuid, uuid, numeric, text, text) to authenticated, service_role;

-- Only a gift added by hand is taken off by hand; one read from Shopify
-- follows Shopify.
create or replace function public.remove_offer_gift(p_gift_id uuid)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_source text;
begin
  if not (public.has_permission('orders.edit') or public.is_service_request()) then
    raise exception 'You may not remove offer gifts' using errcode = 'insufficient_privilege';
  end if;

  select source into v_source from public.order_offer_gifts where id = p_gift_id;
  if not found then
    raise exception 'Gift % not found', p_gift_id using errcode = 'no_data_found';
  end if;
  if v_source = 'shopify' then
    raise exception 'This gift comes from the order''s discount in Shopify'
      using errcode = 'check_violation', hint = 'from_shopify';
  end if;

  delete from public.order_offer_gifts where id = p_gift_id;
end;
$$;

revoke execute on function public.remove_offer_gift(uuid) from public, anon;
grant execute on function public.remove_offer_gift(uuid) to authenticated, service_role;

-- --- What each gift is now, and each offer's budget ---------------------------------------------

create or replace view public.v_offer_gifts
with (security_invoker = on) as
select
  g.id,
  g.offer_id,
  f.name                                          as offer_name,
  g.order_id,
  o.order_number,
  (o.created_at at time zone 'Africa/Cairo')::date as ordered_on,
  coalesce(o.ship_name, c.full_name)              as customer_name,
  g.order_line_item_id,
  coalesce(g.gift_title, li.title)                as gift_title,
  g.value_egp,
  g.source,
  g.note,
  o.fulfillment_status::text                      as fulfillment_status,
  o.payment_status::text                          as payment_status,
  case
    when o.cancelled_at is not null or o.fulfillment_status = 'cancelled' then 'cancelled'
    when o.fulfillment_status in ('return_in_transit', 'returned') then 'returned'
    when g.order_line_item_id is not null and exists (
      select 1 from public.return_lines rl
       where rl.order_line_item_id = g.order_line_item_id and rl.quantity_expected > 0) then 'returned'
    when o.payment_status = 'paid' then 'paid'
    else 'pending'
  end                                             as state
from public.order_offer_gifts g
join public.offers f on f.id = g.offer_id
join public.orders o on o.id = g.order_id
left join public.customers c on c.id = o.customer_id
left join public.order_line_items li on li.id = g.order_line_item_id;

comment on view public.v_offer_gifts is
  'Each offer gift and where it stands: pending or paid count against the '
  'budget; cancelled or returned do not - the gift was not given.';

create or replace view public.v_offer_budget
with (security_invoker = on) as
select
  f.id                                                                      as offer_id,
  f.name,
  f.shopify_discount_title,
  f.budget_egp,
  f.starts_on,
  f.ends_on,
  f.is_active,
  f.warn_at_pct,
  coalesce(sum(g.value_egp) filter (where g.state in ('pending', 'paid')), 0) as used_egp,
  coalesce(sum(g.value_egp) filter (where g.state = 'pending'), 0)           as pending_egp,
  coalesce(sum(g.value_egp) filter (where g.state = 'paid'), 0)              as paid_egp,
  f.budget_egp - coalesce(sum(g.value_egp) filter (where g.state in ('pending', 'paid')), 0)
                                                                            as left_egp,
  count(g.id) filter (where g.state in ('pending', 'paid'))::integer         as gifts,
  count(g.id) filter (where g.state in ('cancelled', 'returned'))::integer   as gifts_back,
  -- The dearest gift given so far: when less than that is left, the budget
  -- cannot take another.
  coalesce(max(g.value_egp), 0)                                             as top_gift_egp
from public.offers f
left join public.v_offer_gifts g on g.offer_id = f.id
group by f.id;

comment on view public.v_offer_budget is
  'Each offer against its budget: used (pending + paid), left, and how many '
  'gifts. Cancelled and returned gifts give their value back.';

grant select on public.v_offer_gifts, public.v_offer_budget to authenticated;

select public.assert_views_respect_rls();
