import { useCallback, useEffect, useState } from 'react';
import { Gift, Pencil, Truck, X } from 'lucide-react';
import { formatEGP } from '@duch/shared';
import { supabase } from '../../lib/supabase';
import { arabicError } from '../../lib/errors';
import type { OfferGift } from '../../lib/offers';
import { useLocale } from '../../i18n';
import { Button, ErrorNote, Field, Input, Modal, Select, cx, toast } from '../../components/ui';
import type { OrderRow } from './model';

/**
 * An order's offer gifts: read from its discount in Shopify, or added here
 * for one given another way - a discount under another title, a shop sale,
 * an order by message. Read for the order that is open, not for every row.
 */
export function OrderGifts({ row, mayEdit }: { row: OrderRow; mayEdit: boolean }) {
  const { t, locale } = useLocale();
  const [gifts, setGifts] = useState<OfferGift[] | null>(null);
  const [adding, setAdding] = useState(false);
  // The gift whose piece is being named, and the one being taken off.
  const [naming, setNaming] = useState<OfferGift | null>(null);
  const [removing, setRemoving] = useState<OfferGift | null>(null);
  const [error, setError] = useState<string | null>(null);
  // The delivery fee a free-shipping discount waived, and the discount's title.
  const [freeShipping, setFreeShipping] = useState<{ amount: number; title: string | null } | null>(null);

  const load = useCallback(async () => {
    const [{ data }, { data: order }] = await Promise.all([
      supabase.from('v_offer_gifts').select('*').eq('order_id', row.id),
      supabase.from('orders').select('shipping_discount_egp, shipping_discount_title').eq('id', row.id).maybeSingle(),
    ]);
    setGifts((data ?? []) as OfferGift[]);
    const waived = Number(order?.shipping_discount_egp ?? 0);
    setFreeShipping(waived > 0 ? { amount: waived, title: (order?.shipping_discount_title as string | null) ?? null } : null);
  }, [row.id]);

  useEffect(() => {
    void load();
  }, [load]);

  async function remove(gift: OfferGift) {
    setError(null);
    const { error: rpcError } = await supabase.rpc('remove_offer_gift', { p_gift_id: gift.id });
    setRemoving(null);
    if (rpcError) {
      setError(rpcError.hint === 'from_shopify' ? t('offers.removeFromShopify') : arabicError(rpcError));
      return;
    }
    toast(t('offers.giftRemoved'));
    void load();
  }

  // Free shipping on an order taken in the CRM; a Shopify order's comes from its discount.
  const byHand = row.shopify_order_id == null;
  async function setShipsFree(free: boolean) {
    setError(null);
    const { error: rpcError } = await supabase.rpc('set_order_free_shipping', { p_order_id: row.id, p_free: free });
    if (rpcError) {
      const known: Record<string, string> = {
        pays_shipping: t('offers.paysShipping'),
        no_offer: t('offers.noFreeShippingOffer'),
      };
      setError(known[rpcError.hint ?? ''] ?? arabicError(rpcError));
      return;
    }
    toast(free ? t('offers.freeShippingAdded') : t('offers.freeShippingRemoved'));
    void load();
  }

  if (!gifts) return null;
  if (gifts.length === 0 && !freeShipping && !mayEdit) return null;

  return (
    <div className="flex flex-wrap items-center gap-2">
      {freeShipping ? (
        <span className="inline-flex items-center gap-1.5 rounded-full bg-sky-50 px-3 py-1 text-xs font-bold text-sky-800">
          <Truck className="size-3.5" aria-hidden="true" />
          <bdi>
            {t('offers.freeShippingTag')}
            {freeShipping.title ? ` · ${freeShipping.title}` : ''}
          </bdi>
          <span className="tabular">{t('offers.waived', { amount: formatEGP(freeShipping.amount, locale) })}</span>
          {mayEdit && byHand ? (
            <button
              type="button"
              onClick={() => void setShipsFree(false)}
              aria-label={t('offers.removeFreeShipping')}
              className="rounded-full p-0.5 hover:bg-sky-100"
            >
              <X className="size-3" aria-hidden="true" />
            </button>
          ) : null}
        </span>
      ) : mayEdit && byHand && Number(row.shipping_egp) === 0 ? (
        <button
          type="button"
          onClick={() => void setShipsFree(true)}
          className="inline-flex items-center gap-1 rounded-full border border-dashed border-duch-line px-3 py-1 text-xs font-semibold text-stone-600 hover:border-stone-400"
        >
          <Truck className="size-3.5" aria-hidden="true" />
          {t('offers.addFreeShipping')}
        </button>
      ) : null}
      {gifts.map((gift) => {
        const back = gift.state === 'cancelled' || gift.state === 'returned';
        return (
          <span
            key={gift.id}
            className={cx(
              'inline-flex items-center gap-1.5 rounded-full px-3 py-1 text-xs font-bold',
              back ? 'bg-stone-100 text-stone-500 line-through' : 'bg-fuchsia-50 text-fuchsia-800',
            )}
          >
            <Gift className="size-3.5" aria-hidden="true" />
            <bdi>
              {t('offers.giftTag', { offer: gift.offer_name })}
              {' · '}
              {gift.gift_title ?? t('offers.pieceUnknown')}
            </bdi>
            <span className="tabular">{formatEGP(Number(gift.value_egp), locale)}</span>
            {/* Which piece was the gift: needed when a discount spread over the order did not say. */}
            {mayEdit && !back ? (
              <button type="button" onClick={() => setNaming(gift)} aria-label={t('offers.namePiece')} className="rounded-full p-0.5 hover:bg-fuchsia-100">
                <Pencil className="size-3" aria-hidden="true" />
              </button>
            ) : null}
            {mayEdit && gift.source === 'manual' ? (
              <button type="button" onClick={() => setRemoving(gift)} aria-label={t('offers.removeGift')} className="rounded-full p-0.5 hover:bg-fuchsia-100">
                <X className="size-3" aria-hidden="true" />
              </button>
            ) : null}
          </span>
        );
      })}
      {mayEdit ? (
        <button
          type="button"
          onClick={() => setAdding(true)}
          className="inline-flex items-center gap-1 rounded-full border border-dashed border-duch-line px-3 py-1 text-xs font-semibold text-stone-600 hover:border-stone-400"
        >
          <Gift className="size-3.5" aria-hidden="true" />
          {t('offers.addGift')}
        </button>
      ) : null}
      {error ? <ErrorNote>{error}</ErrorNote> : null}

      {naming ? (
        <NamePieceDialog
          gift={naming}
          orderId={row.id}
          onClose={() => setNaming(null)}
          onDone={() => {
            setNaming(null);
            toast(t('offers.pieceNamed'));
            void load();
          }}
        />
      ) : null}

      {removing ? (
        <Modal open title={t('offers.removeTitle', { orderNumber: row.order_number })} onClose={() => setRemoving(null)}>
          <div className="space-y-3">
            <p className="text-sm">{t('offers.removeHelp')}</p>
            <div className="flex justify-end gap-2">
              <Button variant="secondary" onClick={() => setRemoving(null)}>
                {t('orders.keepOrder')}
              </Button>
              <Button variant="danger" onClick={() => void remove(removing)}>
                {t('offers.removeConfirm')}
              </Button>
            </div>
          </div>
        </Modal>
      ) : null}

      {adding ? (
        <AddGiftDialog
          row={row}
          taken={gifts.map((gift) => gift.offer_id)}
          onClose={() => setAdding(false)}
          onDone={() => {
            setAdding(false);
            toast(t('offers.giftAdded'));
            void load();
          }}
        />
      ) : null}
    </div>
  );
}

function AddGiftDialog({
  row,
  taken,
  onClose,
  onDone,
}: {
  row: OrderRow;
  taken: string[];
  onClose: () => void;
  onDone: () => void;
}) {
  const { t } = useLocale();
  const [offers, setOffers] = useState<Array<{ id: string; name: string }> | null>(null);
  const [offerId, setOfferId] = useState('');
  const [item, setItem] = useState(row.items[0]?.title ?? '');
  const [value, setValue] = useState(row.items[0] ? String(Number(row.items[0].unit_price_egp)) : '');
  const [note, setNote] = useState('');
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);

  useEffect(() => {
    let cancelled = false;
    supabase
      .from('offers')
      .select('id, name')
      .eq('is_active', true)
      .eq('kind', 'gift')
      .order('starts_on', { ascending: false })
      .then(({ data }) => {
        if (cancelled) return;
        const list = ((data ?? []) as Array<{ id: string; name: string }>).filter((offer) => !taken.includes(offer.id));
        setOffers(list);
        setOfferId(list[0]?.id ?? '');
      });
    return () => {
      cancelled = true;
    };
  }, [taken]);

  function chooseItem(title: string) {
    setItem(title);
    // What the piece sells for: what the gift is worth.
    const line = row.items.find((candidate) => candidate.title === title);
    if (line) setValue(String(Number(line.unit_price_egp)));
  }

  async function submit() {
    const amount = Number(value);
    if (!offerId || !Number.isFinite(amount) || amount <= 0) {
      setError(t('offers.giftIncomplete'));
      return;
    }
    setBusy(true);
    setError(null);
    const { error: rpcError } = await supabase.rpc('add_offer_gift', {
      p_order_id: row.id,
      p_offer_id: offerId,
      p_value_egp: amount,
      p_gift_title: item || null,
      p_note: note.trim() || null,
    });
    setBusy(false);
    if (rpcError) {
      setError(rpcError.hint === 'already_gift' ? t('offers.alreadyGift') : arabicError(rpcError));
      return;
    }
    onDone();
  }

  return (
    <Modal open title={t('offers.addGiftTitle', { orderNumber: row.order_number })} onClose={onClose}>
      <div className="space-y-3">
        {offers && offers.length === 0 ? (
          <p className="text-sm text-stone-500">{t('offers.noActiveOffer')}</p>
        ) : (
          <>
            <Field label={t('offers.offer')}>
              <Select value={offerId} onChange={(event) => setOfferId(event.target.value)}>
                {(offers ?? []).map((offer) => (
                  <option key={offer.id} value={offer.id}>
                    {offer.name}
                  </option>
                ))}
              </Select>
            </Field>
            <Field label={t('offers.giftItem')}>
              <Select value={item} onChange={(event) => chooseItem(event.target.value)}>
                {[...new Set(row.items.map((line) => line.title))].map((title) => (
                  <option key={title} value={title}>
                    {title}
                  </option>
                ))}
              </Select>
            </Field>
            <Field label={t('offers.giftValue')} hint={t('offers.giftValueHint')}>
              <Input value={value} onChange={(event) => setValue(event.target.value)} inputMode="decimal" dir="ltr" className="tabular" />
            </Field>
            <Field label={t('offers.note')}>
              <Input value={note} onChange={(event) => setNote(event.target.value)} placeholder={t('offers.notePlaceholder')} />
            </Field>
          </>
        )}
        {error ? <ErrorNote>{error}</ErrorNote> : null}
        <div className="flex gap-2 pt-1">
          <Button className="flex-1" onClick={() => void submit()} disabled={busy || !offers || offers.length === 0}>
            {busy ? t('app.loading') : t('offers.addGift')}
          </Button>
          <Button variant="secondary" onClick={onClose}>
            {t('app.cancel')}
          </Button>
        </div>
      </div>
    </Modal>
  );
}

/** Which piece of the order was the gift. Kept when Shopify sends the order again. */
function NamePieceDialog({
  gift,
  orderId,
  onClose,
  onDone,
}: {
  gift: OfferGift;
  orderId: string;
  onClose: () => void;
  onDone: () => void;
}) {
  const { t } = useLocale();
  const [lines, setLines] = useState<Array<{ id: string; title: string; variant_title: string | null; sku: string }> | null>(null);
  const [lineId, setLineId] = useState(gift.order_line_item_id ?? '');
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);

  useEffect(() => {
    let cancelled = false;
    supabase
      .from('order_line_items')
      .select('id, title, variant_title, sku')
      .eq('order_id', orderId)
      .order('created_at')
      .then(({ data }) => {
        if (cancelled) return;
        const list = (data ?? []) as Array<{ id: string; title: string; variant_title: string | null; sku: string }>;
        setLines(list);
        setLineId((current) => current || list[0]?.id || '');
      });
    return () => {
      cancelled = true;
    };
  }, [orderId]);

  async function submit() {
    if (!lineId) return;
    setBusy(true);
    setError(null);
    const { error: rpcError } = await supabase.rpc('set_offer_gift_piece', { p_gift_id: gift.id, p_order_line_item_id: lineId });
    setBusy(false);
    if (rpcError) {
      setError(arabicError(rpcError));
      return;
    }
    onDone();
  }

  return (
    <Modal open title={t('offers.namePieceTitle', { offer: gift.offer_name })} onClose={onClose}>
      <div className="space-y-3">
        <Field label={t('offers.giftItem')}>
          <Select value={lineId} onChange={(event) => setLineId(event.target.value)} disabled={!lines}>
            {(lines ?? []).map((line) => (
              <option key={line.id} value={line.id}>
                {[line.title, line.variant_title].filter(Boolean).join(' · ')}
              </option>
            ))}
          </Select>
        </Field>
        <p className="text-xs text-stone-500">{t('offers.namePieceHelp')}</p>
        {error ? <ErrorNote>{error}</ErrorNote> : null}
        <div className="flex gap-2 pt-1">
          <Button className="flex-1" onClick={() => void submit()} disabled={busy || !lineId}>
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
