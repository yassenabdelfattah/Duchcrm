import { useEffect, useState } from 'react';
import { Link } from 'react-router';
import { Gift } from 'lucide-react';
import { formatEGP } from '@duch/shared';
import { supabase } from '../lib/supabase';
import { offerWarning, type OfferBudget } from '../lib/offers';
import { useLocale } from '../i18n';
import { cx } from './ui';

/**
 * An offer whose budget is running out, said where everyone looks first. The
 * CRM cannot switch Shopify's discount off (the owner's choice, 2026-12-16),
 * so this says to do it there. Nothing shows while every offer is fine.
 */
export function OfferAlert() {
  const { t, locale } = useLocale();
  const [offers, setOffers] = useState<OfferBudget[]>([]);

  useEffect(() => {
    let cancelled = false;
    supabase
      .from('v_offer_budget_month')
      .select('*')
      .eq('is_active', true)
      .then(({ data }) => {
        if (!cancelled) setOffers((data ?? []) as OfferBudget[]);
      });
    return () => {
      cancelled = true;
    };
  }, []);

  const warned = offers.map((offer) => ({ offer, level: offerWarning(offer) })).filter((row) => row.level);
  if (warned.length === 0) return null;

  return (
    <div className="space-y-2">
      {warned.map(({ offer, level }) => (
        <Link
          key={offer.offer_id}
          to="/offers"
          className={cx(
            'flex items-start gap-3 rounded-xl border p-4',
            level === 'full' ? 'border-red-200 bg-red-50 text-red-900' : 'border-amber-200 bg-amber-50 text-amber-900',
          )}
        >
          <Gift className="mt-0.5 size-5 shrink-0" aria-hidden="true" />
          <span className="min-w-0 flex-1">
            <span className="block text-sm font-bold">
              {t(level === 'full' ? 'offers.alertFull' : 'offers.alertNear', { name: offer.name })}
            </span>
            <span className="tabular block text-xs">
              {t('offers.alertFigures', {
                used: formatEGP(Number(offer.used_egp), locale),
                budget: formatEGP(Number(offer.budget_egp), locale),
                left: formatEGP(Number(offer.left_egp), locale),
              })}
            </span>
            <span className="mt-1 block text-xs font-semibold">{t('offers.turnOffInShopify')}</span>
          </span>
        </Link>
      ))}
    </div>
  );
}
