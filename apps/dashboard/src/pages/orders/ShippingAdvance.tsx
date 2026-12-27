import { useState } from 'react';
import { formatEGP } from '@duch/shared';
import { supabase } from '../../lib/supabase';
import { arabicError } from '../../lib/errors';
import { useLocale } from '../../i18n';
import { Button, ErrorNote, Field, Input, Modal, toast } from '../../components/ui';
import type { OrderRow } from './model';

/**
 * Shipping the customer paid in advance, by Instapay (the owner, 2026-12-27).
 * The courier collects the rest, so it is said before the parcel leaves:
 * once it has, the amount on its label is no longer ours to change.
 */
export function ShippingAdvance({ row, mayEdit, onChanged }: { row: OrderRow; mayEdit: boolean; onChanged: () => void }) {
  const { t, locale } = useLocale();
  const shipping = Number(row.shipping_egp);
  const prepaid = Math.min(Number(row.shipping_prepaid_egp ?? 0), shipping);
  const [open, setOpen] = useState(false);
  const [amount, setAmount] = useState('');
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);

  // Before it leaves, on an order the courier collects for.
  const stillHere = row.stage === 'to_ship' && (row.shipment_status == null || row.shipment_status === 'awaiting_pickup');
  const mayChange = mayEdit && stillHere && row.payment_method === 'cod' && shipping > 0;
  if (prepaid === 0 && !mayChange) return null;

  async function save(value: number) {
    setBusy(true);
    setError(null);
    const { error: rpcError } = await supabase.rpc('set_order_shipping_prepaid', {
      p_order_id: row.id,
      p_amount_egp: value,
    });
    setBusy(false);
    if (rpcError) {
      const known: Record<string, string> = {
        advance_over_shipping: t('advance.overShipping', { amount: formatEGP(shipping, locale) }),
        already_shipped: t('advance.alreadyShipped'),
        not_cash_on_delivery: t('advance.notCashOnDelivery'),
      };
      setError(known[rpcError.hint ?? ''] ?? arabicError(rpcError));
      return;
    }
    toast(value > 0 ? t('advance.saved') : t('advance.removed'));
    setOpen(false);
    onChanged();
  }

  return (
    <div className="flex flex-wrap items-center gap-2 text-sm">
      {prepaid > 0 ? (
        <span className="rounded-lg bg-emerald-50 px-3 py-1.5 font-bold text-emerald-900">
          {t('advance.paid', { amount: formatEGP(prepaid, locale) })}
        </span>
      ) : null}
      {mayChange ? (
        <Button
          variant="secondary"
          className="min-h-9 px-3 text-xs"
          onClick={() => {
            setAmount(String(prepaid > 0 ? prepaid : shipping));
            setError(null);
            setOpen(true);
          }}
        >
          {prepaid > 0 ? t('advance.change') : t('advance.add')}
        </Button>
      ) : null}

      <Modal open={open} title={t('advance.title', { order: row.order_number })} onClose={() => setOpen(false)}>
        <div className="space-y-3">
          <p className="rounded-lg bg-stone-50 px-3 py-2 text-xs text-stone-600">
            {t('advance.help', { amount: formatEGP(shipping, locale) })}
          </p>
          <Field label={t('advance.amount')}>
            <Input
              inputMode="decimal"
              value={amount}
              onChange={(event) => setAmount(event.target.value)}
              autoFocus
            />
          </Field>
          {error ? <ErrorNote>{error}</ErrorNote> : null}
          <div className="flex flex-wrap gap-2">
            <Button
              disabled={busy || !(Number(amount) > 0)}
              onClick={() => void save(Number(amount))}
            >
              {busy ? t('app.loading') : t('app.save')}
            </Button>
            {prepaid > 0 ? (
              <Button variant="secondary" disabled={busy} onClick={() => void save(0)}>
                {t('advance.remove')}
              </Button>
            ) : null}
            <Button variant="secondary" disabled={busy} onClick={() => setOpen(false)}>
              {t('app.cancel')}
            </Button>
          </div>
        </div>
      </Modal>
    </div>
  );
}
