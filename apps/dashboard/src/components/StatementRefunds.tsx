import { useCallback, useEffect, useState } from 'react';
import { formatDate, formatEGP } from '@duch/shared';
import { supabase } from '../lib/supabase';
import { arabicError } from '../lib/errors';
import { useLocale } from '../i18n';
import { Button, Card, ErrorNote, Modal, toast } from './ui';

interface RefundRow {
  return_id: string;
  settlement_id: string | null;
  order_number: string;
  customer_name: string | null;
  items: string | null;
  refund_egp: number;
  refunded_at: string | null;
  returned_on: string | null;
}

/**
 * Refunds paid to customers out of this statement's money (the owner,
 * 2026-12-27). Nothing is taken out of the vault for a refund: it is paid
 * from what a statement brings in, so this is where it is said. The
 * courier's lines and the transfer are not touched; the statement's products
 * take the returned pieces off.
 */
export function StatementRefunds({ settlementId, onChanged }: { settlementId: string; onChanged: () => void }) {
  const { t, locale } = useLocale();
  const [placed, setPlaced] = useState<RefundRow[]>([]);
  const [open, setOpen] = useState<RefundRow[]>([]);
  const [picking, setPicking] = useState(false);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);

  const load = useCallback(async () => {
    const [here, elsewhere] = await Promise.all([
      supabase.from('v_return_refunds').select('*').eq('settlement_id', settlementId).order('returned_on'),
      // Not on any statement yet: owed, or paid without saying from what.
      supabase
        .from('v_return_refunds')
        .select('*')
        .is('settlement_id', null)
        .order('returned_on', { ascending: false })
        .limit(100),
    ]);
    setPlaced((here.data ?? []) as RefundRow[]);
    setOpen((elsewhere.data ?? []) as RefundRow[]);
  }, [settlementId]);

  useEffect(() => {
    void load();
  }, [load]);

  async function run(rpc: 'pay_refund_from_statement' | 'remove_refund_from_statement', row: RefundRow) {
    setBusy(true);
    setError(null);
    const { error: rpcError } =
      rpc === 'pay_refund_from_statement'
        ? await supabase.rpc(rpc, { p_settlement_id: settlementId, p_return_id: row.return_id })
        : await supabase.rpc(rpc, { p_return_id: row.return_id });
    setBusy(false);
    if (rpcError) {
      setError(arabicError(rpcError));
      return;
    }
    toast(rpc === 'pay_refund_from_statement' ? t('refunds.placed') : t('refunds.takenOff'));
    setPicking(false);
    await load();
    onChanged();
  }

  if (placed.length === 0 && open.length === 0) return null;

  const describe = (row: RefundRow) =>
    [row.customer_name, row.items, row.returned_on ? formatDate(row.returned_on, locale) : null].filter(Boolean).join(' · ');

  return (
    <Card className="no-print space-y-3">
      <div className="flex flex-wrap items-center gap-2">
        <h3 className="flex-1 text-xs font-bold text-stone-500">{t('refunds.title')}</h3>
        {open.length > 0 ? (
          <Button variant="secondary" className="min-h-9 px-3 text-xs" onClick={() => setPicking(true)}>
            {t('refunds.add')}
          </Button>
        ) : null}
      </div>

      {placed.length === 0 ? (
        <p className="text-xs text-stone-500">{t('refunds.none')}</p>
      ) : (
        <ul className="divide-y divide-duch-line">
          {placed.map((row) => (
            <li key={row.return_id} className="flex flex-wrap items-center gap-3 py-2 text-sm">
              <span className="min-w-0 flex-1">
                <span className="tabular block font-semibold">{row.order_number}</span>
                <span className="block text-xs text-stone-500">
                  <bdi>{describe(row)}</bdi>
                </span>
              </span>
              <span className="tabular font-bold">−{formatEGP(Number(row.refund_egp), locale)}</span>
              <Button
                variant="secondary"
                className="min-h-9 px-3 text-xs"
                disabled={busy}
                onClick={() => void run('remove_refund_from_statement', row)}
              >
                {t('refunds.takeOff')}
              </Button>
            </li>
          ))}
        </ul>
      )}

      {error && !picking ? <ErrorNote>{error}</ErrorNote> : null}

      <Modal open={picking} title={t('refunds.pickTitle')} onClose={() => setPicking(false)}>
        <div className="space-y-3">
          <p className="rounded-lg bg-stone-50 px-3 py-2 text-xs text-stone-600">{t('refunds.pickHelp')}</p>
          <ul className="divide-y divide-duch-line">
            {open.map((row) => (
              <li key={row.return_id} className="flex flex-wrap items-center gap-3 py-2 text-sm">
                <span className="min-w-0 flex-1">
                  <span className="tabular block font-semibold">{row.order_number}</span>
                  <span className="block text-xs text-stone-500">
                    <bdi>{describe(row)}</bdi>
                  </span>
                  <span className="block text-xs text-stone-500">
                    {row.refunded_at ? t('refunds.alreadyPaid') : t('refunds.notPaidYet')}
                  </span>
                </span>
                <span className="tabular font-bold">{formatEGP(Number(row.refund_egp), locale)}</span>
                <Button
                  className="min-h-9 px-3 text-xs"
                  disabled={busy}
                  onClick={() => void run('pay_refund_from_statement', row)}
                >
                  {t('refunds.choose')}
                </Button>
              </li>
            ))}
          </ul>
          {error ? <ErrorNote>{error}</ErrorNote> : null}
        </div>
      </Modal>
    </Card>
  );
}
