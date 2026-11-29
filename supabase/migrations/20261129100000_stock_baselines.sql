-- A starting balance for each size, to know if anything went missing (the
-- owner, 2026-11-29).
--
-- "On this date we had 12 of the black M hoodie." Saved beside the stock,
-- never in it: it moves nothing, and the ledger stays the only thing that
-- says what is on the shelf. From it, for every size:
--
--   expected = starting balance
--            + made (received from production)
--            - sold (online, the shop, wholesale)
--            + came back (returns, cancelled orders)
--            - taken out without an order, less what came back of it
--
-- and the gap is what the shelf has now less what it should have. A count
-- that found pieces missing, or a starting balance lower than the system
-- held, shows up there: those are the pieces nobody can account for. Counts
-- (adjustments) are deliberately not in "expected" - they are the system
-- being told it was wrong, which is exactly the gap.
--
-- The newest balance of a size is the one that counts; older ones are kept.

create table public.stock_baselines (
  id          uuid primary key default gen_random_uuid(),
  variant_id  uuid not null references public.variants (id) on delete cascade,
  quantity    integer not null check (quantity >= 0),
  -- From this moment on movements count against it: the moment it was
  -- saved for a count made now, or the start of a day in Cairo.
  as_of       timestamptz not null,
  note        text,
  created_by  uuid references public.staff (id) on delete set null default auth.uid(),
  created_at  timestamptz not null default now()
);

create index stock_baselines_variant_idx on public.stock_baselines (variant_id, as_of desc, created_at desc);

comment on table public.stock_baselines is
  'A starting balance per size, kept beside the stock and never in it: '
  'v_stock_balance measures the movements since against it. Written through '
  'set_stock_baselines().';

alter table public.stock_baselines enable row level security;

create policy stock_baselines_select on public.stock_baselines
  for select to authenticated
  using ((select public.has_permission('stock.read') or public.has_permission('stock.adjust')));

grant select on public.stock_baselines to authenticated;
revoke insert, update, delete on public.stock_baselines from authenticated, anon;

-- --- Saving starting balances -----------------------------------------------------------

create or replace function public.set_stock_baselines(
  p_counts jsonb,
  p_as_of  timestamptz default null,
  p_note   text default null
)
returns integer
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_item     jsonb;
  v_quantity integer;
  v_saved    integer := 0;
begin
  if not (public.has_permission('stock.adjust') or public.is_service_request()) then
    raise exception 'You may not set starting balances' using errcode = 'insufficient_privilege';
  end if;

  if jsonb_typeof(p_counts) <> 'array' or jsonb_array_length(p_counts) = 0 then
    raise exception 'Enter at least one starting balance' using errcode = 'invalid_parameter_value';
  end if;

  if p_as_of is not null and p_as_of > now() then
    raise exception 'A starting balance cannot be in the future' using errcode = 'invalid_parameter_value';
  end if;

  for v_item in select * from jsonb_array_elements(p_counts) loop
    v_quantity := (v_item ->> 'quantity')::integer;
    if v_quantity is null or v_quantity < 0 then
      raise exception 'A starting balance is a whole number, zero or more' using errcode = 'invalid_parameter_value';
    end if;

    insert into public.stock_baselines (variant_id, quantity, as_of, note)
    values ((v_item ->> 'variant_id')::uuid, v_quantity, coalesce(p_as_of, now()), nullif(trim(p_note), ''));
    v_saved := v_saved + 1;
  end loop;

  return v_saved;
end;
$$;

comment on function public.set_stock_baselines(jsonb, timestamptz, text) is
  'Saves a starting balance per size: [{variant_id, quantity}], as of a moment '
  '(now when left out). Moves no stock.';

revoke execute on function public.set_stock_baselines(jsonb, timestamptz, text) from public, anon;
grant execute on function public.set_stock_baselines(jsonb, timestamptz, text) to authenticated, service_role;

-- --- Measuring against them -------------------------------------------------------------

create or replace view public.v_stock_balance
with (security_invoker = on) as
select
  b.variant_id,
  v.sku,
  p.title                                   as product_title,
  v.size,
  v.color,
  b.quantity                                as starting,
  b.as_of,
  b.note,
  coalesce(m.made, 0)::integer              as made,
  coalesce(m.sold, 0)::integer              as sold,
  coalesce(m.came_back, 0)::integer         as came_back,
  coalesce(m.taken_out, 0)::integer         as taken_out,
  coalesce(m.counted, 0)::integer           as counted,
  (b.quantity + coalesce(m.made, 0) + coalesce(m.sold, 0) + coalesce(m.came_back, 0) + coalesce(m.taken_out, 0))::integer
                                            as expected,
  coalesce(s.on_hand, 0)::integer           as on_hand,
  (coalesce(s.on_hand, 0)
    - (b.quantity + coalesce(m.made, 0) + coalesce(m.sold, 0) + coalesce(m.came_back, 0) + coalesce(m.taken_out, 0)))::integer
                                            as gap
from (
  select distinct on (variant_id) variant_id, quantity, as_of, note
    from public.stock_baselines
   order by variant_id, as_of desc, created_at desc
) b
join public.variants v on v.id = b.variant_id
join public.products p on p.id = v.product_id
left join lateral (
  -- Signed as the ledger has them: sold and taken out are negative.
  select
    sum(sm.quantity_delta) filter (where sm.reason = 'production_in')                                  as made,
    sum(sm.quantity_delta) filter (where sm.reason in ('online_order', 'store_sale', 'wholesale'))     as sold,
    sum(sm.quantity_delta) filter (where sm.reason in ('return', 'cancellation'))                      as came_back,
    sum(sm.quantity_delta) filter (where sm.reason in ('stock_out', 'stock_out_return'))               as taken_out,
    sum(sm.quantity_delta) filter (where sm.reason in ('adjustment', 'initial_import'))                as counted
    from public.stock_movements sm
   where sm.variant_id = b.variant_id
     and sm.created_at >= b.as_of
) m on true
left join lateral (
  select sum(sl.quantity) as on_hand
    from public.stock_levels sl
   where sl.variant_id = b.variant_id
) s on true;

comment on view public.v_stock_balance is
  'Each size with a starting balance: what has moved since, by kind, what the '
  'shelf should hold, what it does hold, and the gap - pieces unaccounted for '
  'when negative.';

grant select on public.v_stock_balance to authenticated;

select public.assert_views_respect_rls();
