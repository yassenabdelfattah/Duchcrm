import { useCallback, useEffect, useState } from 'react';
import { Link } from 'react-router';
import { useGetIdentity } from '@refinedev/core';
import { can, cairoDate, formatDate, formatEGP } from '@duch/shared';
import { supabase } from '../lib/supabase';
import { arabicError } from '../lib/errors';
import { offerWarning, type GiftState, type OfferBudget, type OfferGift, type OfferMonth, type OfferShippingOrder } from '../lib/offers';
import type { StaffIdentity } from '../providers/authProvider';
import { useLocale } from '../i18n';
import {
  Badge,
  Button,
  Card,
  Code,
  EmptyState,
  ErrorNote,
  Field,
  Input,
  ListSkeleton,
  Modal,
  Select,
  StatusPill,
  cx,
  toast,
  type StatusTone,
} from '../components/ui';

/**
 * Offers and what they have given away, against their budgets (the owner,
 * 2026-12-16). A website order's gift is read from its discount in Shopify;
 * any other is added on the order. A free-shipping offer (2026-12-19) counts
 * the delivery fees it waived, order by order, and what the courier charged
 * us for those parcels. An offer can be paused and switched back on at
 * any time (2026-12-19): an order placed while it is paused is not counted.
 */

const GIFT_TONE: Record<GiftState, StatusTone> = { pending: 'wait', paid: 'done', cancelled: 'closed', returned: 'back' };

export function Offers() {
  const { t, locale } = useLocale();
  const { data: identity } = useGetIdentity<StaffIdentity>();
  const mayManage = can(identity?.permissions, 'products.manage');

  const [offers, setOffers] = useState<OfferBudget[] | null>(null);
  const [gifts, setGifts] = useState<OfferGift[]>([]);
  const [shipped, setShipped] = useState<OfferShippingOrder[]>([]);
  const [months, setMonths] = useState<OfferMonth[]>([]);
  const [open, setOpen] = useState<string | null>(null);
  const [editing, setEditing] = useState<OfferBudget | 'new' | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [switching, setSwitching] = useState<string | null>(null);

  const load = useCallback(async () => {
    const [budgets, given, free, past] = await Promise.all([
      supabase.from('v_offer_budget_month').select('*').order('starts_on', { ascending: false }),
      supabase.from('v_offer_gifts').select('*').order('ordered_on', { ascending: false }).limit(1000),
      supabase.from('v_offer_shipping').select('*').order('ordered_on', { ascending: false }).limit(2000),
      supabase.from('v_offer_months').select('*').order('month', { ascending: false }),
    ]);
    if (budgets.error || given.error || free.error || past.error) {
      setError(arabicError((budgets.error ?? given.error ?? free.error ?? past.error)!));
      setOffers([]);
      return;
    }
    const list = (budgets.data ?? []) as OfferBudget[];
    setOffers(list);
    setGifts((given.data ?? []) as OfferGift[]);
    setShipped((free.data ?? []) as OfferShippingOrder[]);
    setMonths((past.data ?? []) as OfferMonth[]);
    setOpen((current) => current ?? list.find((offer) => offer.is_active)?.offer_id ?? list[0]?.offer_id ?? null);
  }, []);

  useEffect(() => {
    void load();
  }, [load]);

  const money = (value: number) => formatEGP(Number(value), locale);

  // Pause or switch back on, straight from the card.
  async function switchOffer(offer: OfferBudget) {
    setSwitching(offer.offer_id);
    const { error: rpcError } = await supabase.rpc('set_offer_active', { p_id: offer.offer_id, p_on: !offer.is_active });
    setSwitching(null);
    if (rpcError) {
      setError(arabicError(rpcError));
      return;
    }
    toast(t(offer.is_active ? 'offers.pausedToast' : 'offers.resumedToast', { name: offer.name }));
    void load();
  }

  if (!offers) return <ListSkeleton label={t('app.loading')} />;

  return (
    <div className="space-y-4">
      <div className="flex flex-wrap items-center gap-3">
        <h1 className="text-lg font-extrabold">{t('offers.title')}</h1>
        {mayManage ? (
          <Button className="ms-auto" onClick={() => setEditing('new')}>
            {t('offers.new')}
          </Button>
        ) : null}
      </div>
      <p className="text-xs text-stone-500">{t('offers.help')}</p>

      {error ? <ErrorNote>{error}</ErrorNote> : null}

      {offers.length === 0 ? (
        <EmptyState title={t('offers.empty')} />
      ) : (
        offers.map((offer) => {
          const level = offerWarning(offer);
          const share = Number(offer.budget_egp) > 0 ? Math.min(1, Number(offer.used_egp) / Number(offer.budget_egp)) : 0;
          // The card is this month's; the months before are listed under it.
          const all = gifts.filter((gift) => gift.offer_id === offer.offer_id);
          const own = all.filter((gift) => gift.ordered_on >= offer.month);
          const isOpen = open === offer.offer_id;
          const isShipping = offer.kind === 'free_shipping';
          const allOrders = shipped.filter((order) => order.offer_id === offer.offer_id);
          const orders = allOrders.filter((order) => order.ordered_on >= offer.month);
          const earlier = months.filter((row) => row.offer_id === offer.offer_id && row.month < offer.month);
          const hasBudget = Number(offer.budget_egp) > 0;
          return (
            <Card key={offer.offer_id} className="space-y-3">
              <div className="flex flex-wrap items-center gap-2">
                <h2 className="text-base font-extrabold">
                  <bdi>{offer.name}</bdi>
                </h2>
                <Badge tone={offer.is_active ? 'good' : 'neutral'}>{t(offer.is_active ? 'offers.on' : 'offers.off')}</Badge>
                <Badge tone="neutral">{t(isShipping ? 'offers.kindShipping' : 'offers.kindGift')}</Badge>
                {level ? (
                  <Badge tone={level === 'full' ? 'bad' : 'warn'}>{t(level === 'full' ? 'offers.full' : 'offers.near')}</Badge>
                ) : null}
                {mayManage ? (
                  <div className="ms-auto flex gap-2">
                    <Button
                      variant={offer.is_active ? 'secondary' : 'primary'}
                      className="min-h-9 px-3 text-xs"
                      disabled={switching === offer.offer_id}
                      onClick={() => void switchOffer(offer)}
                    >
                      {switching === offer.offer_id ? t('app.loading') : t(offer.is_active ? 'offers.pause' : 'offers.resume')}
                    </Button>
                    <Button variant="secondary" className="min-h-9 px-3 text-xs" onClick={() => setEditing(offer)}>
                      {t('offers.edit')}
                    </Button>
                  </div>
                ) : null}
              </div>

              <p className="text-xs text-stone-500">
                {offer.shopify_discount_title ? (
                  <>
                    <bdi>{t('offers.matches')}</bdi> <bdi className="font-semibold text-stone-700">{offer.shopify_discount_title}</bdi>
                  </>
                ) : (
                  t('offers.noTitle')
                )}
                {' · '}
                <bdi>
                  {formatDate(offer.starts_on, locale)}
                  {offer.ends_on ? ` – ${formatDate(offer.ends_on, locale)}` : ''}
                </bdi>
              </p>

              <p className="text-sm font-bold">
                {monthName(offer.month, locale)} <span className="text-xs font-normal text-stone-500">{t('offers.monthRestarts')}</span>
              </p>

              {/* How much of the budget is gone. */}
              {!hasBudget ? (
                <p className="tabular text-sm">
                  <span className="font-extrabold">{money(offer.used_egp)}</span>{' '}
                  <span className="text-stone-500">{t(isShipping ? 'offers.waivedNoBudget' : 'offers.usedNoBudget')}</span>
                </p>
              ) : (
              <div className="space-y-1">
                <div className="h-3 overflow-hidden rounded-full bg-stone-100">
                  <div
                    className={cx('h-full rounded-full', level === 'full' ? 'bg-red-600' : level === 'near' ? 'bg-amber-500' : 'bg-duch-ink')}
                    style={{ width: `${Math.round(share * 100)}%` }}
                  />
                </div>
                <p className="tabular flex flex-wrap justify-between gap-2 text-sm">
                  <span>
                    <span className="font-extrabold">{money(offer.used_egp)}</span>{' '}
                    <span className="text-stone-500">{t('offers.ofBudget', { budget: money(offer.budget_egp) })}</span>
                  </span>
                  <span className={cx('font-bold', Number(offer.left_egp) < 0 ? 'text-red-700' : 'text-emerald-700')}>
                    {t('offers.left', { amount: money(offer.left_egp) })}
                  </span>
                </p>
              </div>
              )}

              {isShipping ? (
                <dl className="grid grid-cols-2 gap-2 text-sm sm:grid-cols-4">
                  <Figure label={t('offers.ordersFree')} value={String(offer.gifts)} />
                  <Figure label={t('offers.feesWaived')} value={money(offer.used_egp)} />
                  <Figure label={t('offers.courierFees')} value={money(offer.courier_fees_egp)} />
                  <Figure label={t('offers.ordersBack')} value={String(offer.gifts_back)} />
                </dl>
              ) : (
                <dl className="grid grid-cols-2 gap-2 text-sm sm:grid-cols-4">
                  <Figure label={t('offers.gifts')} value={String(offer.gifts)} />
                  <Figure label={t('offers.pending')} value={money(offer.pending_egp)} />
                  <Figure label={t('offers.paid')} value={money(offer.paid_egp)} />
                  <Figure label={t('offers.cameBack')} value={String(offer.gifts_back)} />
                </dl>
              )}
              {isShipping ? <p className="text-xs text-stone-500">{t('offers.courierFeesHelp')}</p> : null}

              {level ? <p className="rounded-lg bg-amber-50 px-3 py-2 text-xs font-semibold text-amber-900">{t('offers.turnOffInShopify')}</p> : null}

              <button
                type="button"
                onClick={() => setOpen(isOpen ? null : offer.offer_id)}
                className="text-xs font-semibold text-duch-accent hover:underline"
              >
                {isOpen
                  ? t(isShipping ? 'offers.hideOrders' : 'offers.hideGifts')
                  : t(isShipping ? 'offers.showOrders' : 'offers.showGifts', { count: isShipping ? orders.length : own.length })}
              </button>

              {isOpen && isShipping ? (
                orders.length === 0 ? (
                  <p className="text-sm text-stone-500">{t('offers.noOrders')}</p>
                ) : (
                  <OrderRows orders={orders} />
                )
              ) : isOpen ? (
                own.length === 0 ? (
                  <p className="text-sm text-stone-500">{t('offers.noGifts')}</p>
                ) : (
                  <GiftRows gifts={own} />
                )
              ) : null}

              <PastMonths offer={offer} months={earlier} gifts={all} orders={allOrders} />
            </Card>
          );
        })
      )}

      {editing ? (
        <OfferDialog
          offer={editing === 'new' ? null : editing}
          onClose={() => setEditing(null)}
          onSaved={() => {
            setEditing(null);
            toast(t('offers.saved'));
            void load();
          }}
        />
      ) : null}
    </div>
  );
}

/** The orders a free-shipping offer covered, one to a row. */
function OrderRows({ orders }: { orders: OfferShippingOrder[] }) {
  const { t, locale } = useLocale();
  const money = (value: number) => formatEGP(Number(value), locale);
  return (
    <ul className="divide-y divide-duch-line rounded-lg ring-1 ring-duch-line">
      {orders.map((order) => (
        <li key={order.order_id} className="flex flex-wrap items-center gap-x-3 gap-y-1 px-3 py-2 text-sm">
          <Link
            to={`/orders?q=${encodeURIComponent(order.order_number)}`}
            className="font-semibold underline decoration-stone-300 underline-offset-2"
          >
            <Code>{order.order_number}</Code>
          </Link>
          <span className="min-w-[12rem] flex-1">
            <bdi className="block">{order.customer_name ?? '—'}</bdi>
            <span className="block text-xs text-stone-500">
              {[
                formatDate(order.ordered_on, locale),
                t('offers.goods', { amount: money(order.goods_egp) }),
                order.courier_fee_egp !== null
                  ? t('offers.courierCharged', { amount: money(order.courier_fee_egp) })
                  : t('offers.noStatementYet'),
              ].join(' · ')}
            </span>
          </span>
          <StatusPill tone={GIFT_TONE[order.state]}>{t(`offers.state.${order.state}`)}</StatusPill>
          <span
            className={cx(
              'tabular w-24 text-end font-bold',
              (order.state === 'cancelled' || order.state === 'returned') && 'text-stone-400 line-through',
            )}
          >
            {money(order.waived_egp)}
          </span>
        </li>
      ))}
    </ul>
  );
}

/** The gifts an offer gave, one to a row. */
function GiftRows({ gifts }: { gifts: OfferGift[] }) {
  const { t, locale } = useLocale();
  const money = (value: number) => formatEGP(Number(value), locale);
  return (
    <ul className="divide-y divide-duch-line rounded-lg ring-1 ring-duch-line">
      {gifts.map((gift) => (
        <li key={gift.id} className="flex flex-wrap items-center gap-x-3 gap-y-1 px-3 py-2 text-sm">
          <Link
            to={`/orders?q=${encodeURIComponent(gift.order_number)}`}
            className="font-semibold underline decoration-stone-300 underline-offset-2"
          >
            <Code>{gift.order_number}</Code>
          </Link>
          <span className="min-w-[12rem] flex-1">
            <bdi className="block">{gift.gift_title ?? t('offers.giftUnnamed')}</bdi>
            <span className="block text-xs text-stone-500">
              {[formatDate(gift.ordered_on, locale), gift.customer_name, t(gift.source === 'shopify' ? 'offers.fromShopify' : 'offers.byHand')]
                .filter(Boolean)
                .join(' · ')}
            </span>
          </span>
          <StatusPill tone={GIFT_TONE[gift.state]}>{t(`offers.state.${gift.state}`)}</StatusPill>
          <span
            className={cx(
              'tabular w-24 text-end font-bold',
              (gift.state === 'cancelled' || gift.state === 'returned') && 'text-stone-400 line-through',
            )}
          >
            {money(gift.value_egp)}
          </span>
        </li>
      ))}
    </ul>
  );
}

/** "ديسمبر 2026", in Latin digits like every other number here. */
function monthName(month: string, locale: 'ar' | 'en'): string {
  return new Intl.DateTimeFormat(`${locale === 'ar' ? 'ar-EG' : 'en-GB'}-u-nu-latn`, { month: 'long', year: 'numeric', timeZone: 'UTC' })
    .format(new Date(`${month.slice(0, 7)}-01T00:00:00Z`))
    .replace(/[\u200e\u200f]/g, '');
}

/**
 * The months before this one (the owner, 2027-01-02): what each used of the
 * budget, opening to the orders behind it. The budget shown is the offer's
 * own, as it is set now.
 */
function PastMonths({
  offer,
  months,
  gifts,
  orders,
}: {
  offer: OfferBudget;
  months: OfferMonth[];
  gifts: OfferGift[];
  orders: OfferShippingOrder[];
}) {
  const { t, locale } = useLocale();
  const [open, setOpen] = useState<string | null>(null);
  const money = (value: number) => formatEGP(Number(value), locale);
  if (months.length === 0) return null;
  const isShipping = offer.kind === 'free_shipping';
  const hasBudget = Number(offer.budget_egp) > 0;

  return (
    <div className="space-y-2 border-t border-duch-line pt-3">
      <h3 className="text-xs font-bold text-stone-500">{t('offers.pastMonths')}</h3>
      <ul className="space-y-2">
        {months.map((row) => {
          const key = row.month.slice(0, 7);
          const isOpen = open === key;
          const monthGifts = gifts.filter((gift) => gift.ordered_on.slice(0, 7) === key);
          const monthOrders = orders.filter((order) => order.ordered_on.slice(0, 7) === key);
          return (
            <li key={key} className="rounded-lg bg-stone-50">
              <button
                type="button"
                onClick={() => setOpen(isOpen ? null : key)}
                aria-expanded={isOpen}
                className="flex w-full flex-wrap items-center gap-x-3 gap-y-1 px-3 py-2 text-start text-sm"
              >
                <span className="min-w-[8rem] flex-1 font-bold">{monthName(row.month, locale)}</span>
                <span className="text-xs text-stone-500">
                  {t(isShipping ? 'offers.monthOrders' : 'offers.monthGifts', { count: row.gifts, back: row.gifts_back })}
                </span>
                <span className="tabular font-bold">
                  {money(row.used_egp)}
                  {hasBudget ? <span className="font-normal text-stone-500"> {t('offers.ofBudget', { budget: money(offer.budget_egp) })}</span> : null}
                </span>
              </button>
              {isOpen ? (
                <div className="bg-white px-1 pb-1">
                  {isShipping ? <OrderRows orders={monthOrders} /> : <GiftRows gifts={monthGifts} />}
                </div>
              ) : null}
            </li>
          );
        })}
      </ul>
    </div>
  );
}

function Figure({ label, value }: { label: string; value: string }) {
  return (
    <div className="rounded-lg bg-stone-50 px-3 py-2">
      <dt className="text-xs text-stone-500">{label}</dt>
      <dd className="tabular font-bold">{value}</dd>
    </div>
  );
}

/** An offer set up or changed. Saving reads back every gift Shopify already sent under its title. */
function OfferDialog({ offer, onClose, onSaved }: { offer: OfferBudget | null; onClose: () => void; onSaved: () => void }) {
  const { t } = useLocale();
  const [name, setName] = useState(offer?.name ?? '');
  const [kind, setKind] = useState<OfferBudget['kind']>(offer?.kind ?? 'gift');
  const [title, setTitle] = useState(offer?.shopify_discount_title ?? '');
  const [budget, setBudget] = useState(offer ? String(Number(offer.budget_egp)) : '');
  const [startsOn, setStartsOn] = useState(offer?.starts_on ?? cairoDate());
  const [endsOn, setEndsOn] = useState(offer?.ends_on ?? '');
  const [warnAt, setWarnAt] = useState(String(offer?.warn_at_pct ?? 80));
  const [active, setActive] = useState(offer?.is_active ?? true);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);

  async function save() {
    const amount = Number(budget);
    const pct = Number(warnAt);
    if (!name.trim() || !Number.isFinite(amount) || amount < 0 || !startsOn) {
      setError(t('offers.incomplete'));
      return;
    }
    if (!Number.isInteger(pct) || pct < 1 || pct > 100) {
      setError(t('offers.badPct'));
      return;
    }
    setBusy(true);
    setError(null);
    const { error: rpcError } = await supabase.rpc('save_offer', {
      p_id: offer?.offer_id ?? null,
      p_name: name.trim(),
      p_shopify_discount_title: title.trim() || null,
      p_budget_egp: amount,
      p_starts_on: startsOn,
      p_ends_on: endsOn || null,
      p_is_active: active,
      p_warn_at_pct: pct,
      p_kind: kind,
    });
    setBusy(false);
    if (rpcError) {
      setError(arabicError(rpcError));
      return;
    }
    onSaved();
  }

  return (
    <Modal open title={offer ? t('offers.editTitle', { name: offer.name }) : t('offers.new')} onClose={onClose}>
      <div className="space-y-3">
        <Field label={t('offers.name')}>
          <Input value={name} onChange={(event) => setName(event.target.value)} autoFocus placeholder={t('offers.namePlaceholder')} />
        </Field>
        <Field label={t('offers.kind')} hint={t(kind === 'free_shipping' ? 'offers.kindShippingHint' : 'offers.kindGiftHint')}>
          <Select value={kind} onChange={(event) => setKind(event.target.value as OfferBudget['kind'])}>
            <option value="gift">{t('offers.kindGift')}</option>
            <option value="free_shipping">{t('offers.kindShipping')}</option>
          </Select>
        </Field>
        <Field label={t('offers.shopifyTitle')} hint={t('offers.shopifyTitleHint')}>
          <Input
            value={title}
            onChange={(event) => setTitle(event.target.value)}
            dir="ltr"
            placeholder={kind === 'free_shipping' ? 'FREE SHIPPING' : 'WINTER OFFER'}
          />
        </Field>
        <div className="grid grid-cols-2 gap-3">
          <Field label={t('offers.budget')} hint={t('offers.budgetHint')}>
            <Input value={budget} onChange={(event) => setBudget(event.target.value)} inputMode="decimal" dir="ltr" className="tabular" />
          </Field>
          <Field label={t('offers.warnAt')}>
            <Input value={warnAt} onChange={(event) => setWarnAt(event.target.value)} inputMode="numeric" dir="ltr" className="tabular" />
          </Field>
          <Field label={t('offers.startsOn')}>
            <Input type="date" value={startsOn} onChange={(event) => setStartsOn(event.target.value)} />
          </Field>
          <Field label={t('offers.endsOn')}>
            <Input type="date" value={endsOn} onChange={(event) => setEndsOn(event.target.value)} />
          </Field>
        </div>
        <label className="flex min-h-11 items-center gap-3 rounded-lg border border-duch-line px-3 text-sm font-semibold">
          <input type="checkbox" className="size-5 accent-duch-ink" checked={active} onChange={(event) => setActive(event.target.checked)} />
          {t('offers.activeLabel')}
        </label>
        <p className="text-xs text-stone-500">{t('offers.activeHelp')}</p>
        {error ? <ErrorNote>{error}</ErrorNote> : null}
        <div className="flex gap-2 pt-1">
          <Button className="flex-1" onClick={() => void save()} disabled={busy}>
            {busy ? t('app.loading') : t('offers.save')}
          </Button>
          <Button variant="secondary" onClick={onClose}>
            {t('app.cancel')}
          </Button>
        </div>
      </div>
    </Modal>
  );
}
