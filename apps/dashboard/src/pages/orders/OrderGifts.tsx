import { useCallback, useEffect, useState } from 'react';
import { Gift, X } from 'lucide-react';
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
  const [error, setError] = useState<string | null>(null);

  const load = useCallback(async () => {
    const { data } = await supabase.from('v_offer_gifts').select('*').eq('order_id', row.id);
    setGifts((data ?? []) as OfferGift[]);
  }, [row.id]);

  useEffect(() => {
    void load();
  }, [load]);

  async function remove(gift: OfferGift) {
    setError(null);
    const { error: rpcError } = await supabase.rpc('remove_offer_gift', { p_gift_id: gift.id });
    if (rpcError) {
      setError(rpcError.hint === 'from_shopify' ? t('offers.removeFromShopify') : arabicError(rpcError));
      return;
    }
    toast(t('offers.giftRemoved'));
    void load();
  }

  if (!gifts) return null;
  if (gifts.length === 0 && !mayEdit) return null;

  return (
    <div className="flex flex-wrap items-center gap-2">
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
              {gift.gift_title ? ` · ${gift.gift_title}` : ''}
            </bdi>
            <span className="tabular">{formatEGP(Number(gift.value_egp), locale)}</span>
            {mayEdit && gift.source === 'manual' ? (
              <button type="button" onClick={() => void remove(gift)} aria-label={t('offers.removeGift')} className="rounded-full p-0.5 hover:bg-fuchsia-100">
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
