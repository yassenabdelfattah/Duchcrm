-- ---------------------------------------------------------------------------
-- An offer's budget starts again each month.
--
-- The owner, 2027-01-02: the offers' budgets restart every month, and each
-- month that has passed stays to look back at, with the orders behind it.
--
-- Nothing is stored for this. A gift or a free delivery belongs to the Cairo
-- month its order was placed in, so a month is a way of reading what is
-- already there: v_offer_months gives every offer's months, and
-- v_offer_budget_month gives what v_offer_budget gives, for the month we are
-- in - used, left and the warning all start from zero on the 1st. The budget
-- is the offer's own, the same every month. v_offer_budget still counts the
-- offer's whole life.
-- ---------------------------------------------------------------------------

create view public.v_offer_months
with (security_invoker = true) as
with given as (
  select g.offer_id, g.id::text as id, g.ordered_on, g.value_egp, g.state, null::numeric as fee_egp
    from public.v_offer_gifts g
  union all
  select s.offer_id, s.order_id::text, s.ordered_on, s.waived_egp, s.state, s.courier_fee_egp
    from public.v_offer_shipping s
)
select
  g.offer_id,
  date_trunc('month', g.ordered_on)::date                                                as month,
  coalesce(sum(g.value_egp) filter (where g.state in ('pending', 'paid')), 0)            as used_egp,
  coalesce(sum(g.value_egp) filter (where g.state = 'pending'), 0)                       as pending_egp,
  coalesce(sum(g.value_egp) filter (where g.state = 'paid'), 0)                          as paid_egp,
  (count(g.id) filter (where g.state in ('pending', 'paid')))::integer                   as gifts,
  (count(g.id) filter (where g.state in ('cancelled', 'returned')))::integer             as gifts_back,
  coalesce(max(g.value_egp), 0)                                                          as top_gift_egp,
  coalesce(sum(g.fee_egp), 0)                                                            as courier_fees_egp
from given g
group by g.offer_id, date_trunc('month', g.ordered_on);

comment on view public.v_offer_months is
  'Each offer''s months: what the orders placed in a Cairo month used of it.';

create view public.v_offer_budget_month
with (security_invoker = true) as
select
  f.id as offer_id,
  f.name,
  f.shopify_discount_title,
  f.budget_egp,
  f.starts_on,
  f.ends_on,
  f.is_active,
  f.warn_at_pct,
  coalesce(m.used_egp, 0)                as used_egp,
  coalesce(m.pending_egp, 0)             as pending_egp,
  coalesce(m.paid_egp, 0)                as paid_egp,
  f.budget_egp - coalesce(m.used_egp, 0) as left_egp,
  coalesce(m.gifts, 0)                   as gifts,
  coalesce(m.gifts_back, 0)              as gifts_back,
  -- The dearest gift it ever gave: on the 1st, with nothing given yet, it
  -- still knows what another gift may cost.
  coalesce((select max(a.top_gift_egp) from public.v_offer_months a where a.offer_id = f.id), 0) as top_gift_egp,
  f.kind,
  coalesce(m.courier_fees_egp, 0)        as courier_fees_egp,
  this.month
from public.offers f
cross join (select date_trunc('month', (now() at time zone 'Africa/Cairo'))::date as month) this
left join public.v_offer_months m on m.offer_id = f.id and m.month = this.month;

comment on view public.v_offer_budget_month is
  'v_offer_budget for the Cairo month we are in: the budget starts again on the 1st.';

grant select on public.v_offer_months, public.v_offer_budget_month to authenticated;
