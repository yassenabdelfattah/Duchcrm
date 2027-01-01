import { useEffect, useMemo, useRef, useState } from 'react';
import { RefreshCw } from 'lucide-react';
import { cairoDate, formatDate, formatEGP } from '@duch/shared';
import { invokeFunction, supabase } from '../../lib/supabase';
import { arabicError } from '../../lib/errors';
import { addDays, daysOf } from '../../lib/reportMath';
import { marketing } from '../../lib/marketingMath';
import { useLocale } from '../../i18n';
import { Button, ErrorNote, Field, Input, toast } from '../../components/ui';
import { Panel, StatTile, wholeEGP } from './parts';
import { useSiteTraffic } from './data';
import type { ProfitModel } from './model';

type SyncAnswer =
  | { ok: true; days: number; sessions: number; counted: string }
  | { error: string; detail?: string; granted?: string[] };

const whole = (value: number) => new Intl.NumberFormat('en-EG').format(value);

/**
 * Marketing for a period: what the ads brought back for what they cost, and
 * how many of the website's visitors ordered. The visitors come from Shopify
 * by themselves when the tab opens; the button asks again, and a total can be
 * typed for days Shopify cannot give.
 */
export function MarketingTab({ model, onOpenAds }: { model: ProfitModel; onOpenAds: () => void }) {
  const { t, locale } = useLocale();
  const { range } = model;
  const traffic = useSiteTraffic(range);
  const [syncing, setSyncing] = useState(false);
  const [problem, setProblem] = useState<string | null>(null);

  const today = cairoDate();
  const until = range.to < today ? range.to : today;

  async function sync(quiet: boolean) {
    if (range.from > until) return;
    setSyncing(true);
    try {
      const answer = await invokeFunction<SyncAnswer>('shopify-visits', { from: range.from, to: until });
      if ('ok' in answer) {
        setProblem(null);
        if (!quiet) toast(t('marketing.synced', { days: answer.days }));
        traffic.reload();
      } else if (answer.error === 'missing_scope') {
        setProblem(t('marketing.missingScope'));
      } else {
        setProblem(t('marketing.syncFailed', { detail: answer.detail ?? answer.error }));
      }
    } catch (caught) {
      setProblem(t('marketing.syncFailed', { detail: (caught as { message?: string }).message ?? '' }));
    } finally {
      setSyncing(false);
    }
  }

  // Once for each period opened: Shopify's count for recent days keeps moving.
  const asked = useRef('');
  useEffect(() => {
    const key = `${range.from}:${range.to}`;
    if (asked.current === key) return;
    asked.current = key;
    void sync(true);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [range.from, range.to]);

  const figures = useMemo(
    () =>
      marketing({
        range,
        lines: model.rows.lines,
        returns: model.rows.returns,
        orders: model.rows.orders,
        ads: model.books.ads,
        visits: traffic.data?.visits ?? [],
        siteOrderDays: traffic.data?.siteOrderDays ?? [],
      }),
    [range, model.rows, model.books.ads, traffic.data],
  );

  const daysSoFar = daysOf({ from: range.from, to: until }).length;
  const rate = figures.conversion === null ? '—' : `${(figures.conversion * 100).toFixed(2)}%`;

  return (
    <div className="space-y-4">
      <div className="grid grid-cols-2 gap-3 lg:grid-cols-4">
        <StatTile
          label={t('marketing.roas')}
          value={figures.roas === null ? '—' : `${figures.roas.toFixed(2)}×`}
          hint={figures.roas === null ? t('marketing.noSpend') : t('marketing.roasHint')}
        />
        <StatTile
          label={t('marketing.collected')}
          value={wholeEGP(figures.collected, locale)}
          hint={t('marketing.collectedHint', { orders: figures.paidOrders })}
        />
        <StatTile label={t('marketing.spend')} value={wholeEGP(figures.spend, locale)} hint={t('marketing.spendHint')} />
        <StatTile
          label={t('marketing.conversion')}
          value={rate}
          hint={t('marketing.conversionHint', { orders: whole(figures.siteOrdersCounted), sessions: whole(figures.sessions) })}
        />
      </div>

      {figures.waitingOrders > 0 ? (
        <p className="text-xs text-stone-500">
          {t('marketing.waiting', { orders: figures.waitingOrders, amount: formatEGP(figures.waiting, locale) })}
        </p>
      ) : null}

      {figures.spend === 0 ? (
        <Panel title={t('marketing.needSpendTitle')} help={t('marketing.needSpendHelp')}>
          <Button variant="secondary" onClick={onOpenAds}>
            {t('marketing.openAds')}
          </Button>
        </Panel>
      ) : null}

      <Panel
        title={t('marketing.visitorsTitle')}
        help={
          figures.visitDays >= daysSoFar
            ? t('marketing.visitorsAll', { sessions: whole(figures.sessions) })
            : t('marketing.visitorsSome', { known: figures.visitDays, days: daysSoFar, sessions: whole(figures.sessions) })
        }
        action={
          <Button variant="secondary" disabled={syncing} onClick={() => void sync(false)}>
            <RefreshCw className="h-4 w-4" aria-hidden />
            {syncing ? t('marketing.syncing') : t('marketing.sync')}
          </Button>
        }
      >
        {problem ? <ErrorNote>{problem}</ErrorNote> : null}
        {traffic.error ? <ErrorNote>{traffic.error}</ErrorNote> : null}
        <TypeVisitors key={`${range.from}:${range.to}`} from={range.from} to={until < range.from ? range.from : until} onSaved={traffic.reload} />
      </Panel>

      <p className="text-xs text-stone-500">{t('marketing.rule', { from: formatDate(range.from, locale), to: formatDate(range.to, locale) })}</p>
    </div>
  );
}

/** A total for some days, spread evenly over them - as the ad spend is. */
function TypeVisitors({ from: firstDay, to: lastDay, onSaved }: { from: string; to: string; onSaved: () => void }) {
  const { t } = useLocale();
  const [total, setTotal] = useState('');
  const [from, setFrom] = useState(firstDay);
  const [to, setTo] = useState(lastDay);
  const [saving, setSaving] = useState(false);
  const [error, setError] = useState<string | null>(null);

  async function save() {
    const value = Number(total.replace(/[^\d]/g, ''));
    if (!total.trim() || !Number.isFinite(value) || value < 0) {
      setError(t('marketing.needTotal'));
      return;
    }
    if (to < from || addDays(from, 400) < to) {
      setError(t('profit.ads.badDates'));
      return;
    }
    const days = daysOf({ from, to });
    const each = Math.floor(value / days.length);
    const extra = value - each * days.length;
    setSaving(true);
    setError(null);
    const { error: failed } = await supabase.from('site_visits').upsert(
      days.map((day, index) => ({ day, sessions: each + (index < extra ? 1 : 0), source: 'manual', updated_at: new Date().toISOString() })),
      { onConflict: 'day' },
    );
    setSaving(false);
    if (failed) {
      setError(arabicError(failed));
      return;
    }
    setTotal('');
    toast(t('profit.saved'));
    onSaved();
  }

  return (
    <details className="text-sm">
      <summary className="cursor-pointer font-semibold text-stone-600">{t('marketing.typeTitle')}</summary>
      <div className="mt-3 space-y-3">
        <p className="text-xs text-stone-500">{t('marketing.typeHelp')}</p>
        <div className="grid gap-3 sm:grid-cols-3">
          <Field label={t('marketing.sessions')}>
            <Input value={total} onChange={(event) => setTotal(event.target.value)} inputMode="numeric" placeholder="0" className="tabular" dir="ltr" />
          </Field>
          <Field label={t('analytics.from')}>
            <Input type="date" value={from} onChange={(event) => event.target.value && setFrom(event.target.value)} className="tabular" />
          </Field>
          <Field label={t('analytics.to')}>
            <Input type="date" value={to} min={from} onChange={(event) => event.target.value && setTo(event.target.value)} className="tabular" />
          </Field>
        </div>
        {error ? <ErrorNote>{error}</ErrorNote> : null}
        <Button disabled={saving} onClick={() => void save()}>
          {t('marketing.typeSave')}
        </Button>
      </div>
    </details>
  );
}
