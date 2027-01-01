/**
 * Reads the website's sessions from Shopify, a day at a time, into
 * public.site_visits - the other half of the conversion rate on the
 * marketing report.
 *
 * Shopify answers this through ShopifyQL, which needs the `read_reports`
 * scope. The app did not ask for it at setup, so the first call is expected
 * to be refused: the answer then names the scopes the app does hold, and the
 * report shows how to approve the missing one, instead of an empty number
 * that looks like nobody visited.
 *
 * It only ever writes days it was given. Days typed in by hand are replaced
 * when Shopify has a figure for them - Shopify's count is the one the store
 * admin shows - and left alone when it has none.
 */

import { authorize } from '../_shared/auth.ts';
import { adminClient, corsHeaders, json, withErrorReporting } from '../_shared/db.ts';
import { shopifyGraphQL } from '../_shared/shopify.ts';

const DAY = /^\d{4}-\d{2}-\d{2}$/;
const MAX_DAYS = 400;

const QUERY = /* GraphQL */ `
  query DuchSessions($query: String!) {
    shopifyqlQuery(query: $query) {
      tableData {
        columns {
          name
        }
        rows
      }
      parseErrors
    }
  }
`;

const SCOPES = /* GraphQL */ `
  query DuchAppScopes {
    currentAppInstallation {
      accessScopes {
        handle
      }
    }
  }
`;

interface SessionsAnswer {
  shopifyqlQuery: {
    tableData: { columns: Array<{ name: string }>; rows: unknown } | null;
    parseErrors: string[];
  } | null;
}

const cairoToday = () => new Intl.DateTimeFormat('en-CA', { timeZone: 'Africa/Cairo' }).format(new Date());

function addDays(day: string, days: number): string {
  const date = new Date(`${day}T00:00:00Z`);
  date.setUTCDate(date.getUTCDate() + days);
  return date.toISOString().slice(0, 10);
}

/**
 * People, not crawlers, where the store's API version can tell them apart;
 * every session where it cannot. The answer says which was counted.
 */
const statements = (from: string, to: string) => [
  {
    counted: 'human',
    text:
      `FROM sessions SHOW sessions WHERE human_or_bot_session = 'human' AND session_browser_activity = 'detected' ` +
      `TIMESERIES day SINCE ${from} UNTIL ${to} ORDER BY day`,
  },
  { counted: 'all', text: `FROM sessions SHOW sessions TIMESERIES day SINCE ${from} UNTIL ${to} ORDER BY day` },
];

async function grantedScopes(): Promise<string[]> {
  try {
    const body = await shopifyGraphQL<{ currentAppInstallation: { accessScopes: Array<{ handle: string }> } | null }>(
      SCOPES,
      {},
      { maxAttempts: 1 },
    );
    return body.data?.currentAppInstallation?.accessScopes.map((scope) => scope.handle).sort() ?? [];
  } catch {
    return [];
  }
}

Deno.serve(withErrorReporting(async (req: Request): Promise<Response> => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: corsHeaders });

  const refused = await authorize(req, 'profit.view');
  if (refused) return refused;

  const body = (await req.json().catch(() => ({}))) as { from?: string; to?: string };
  const today = cairoToday();
  const to = body.to && DAY.test(body.to) && body.to < today ? body.to : today;
  const from = body.from && DAY.test(body.from) ? body.from : addDays(to, -34);
  if (from > to) return json({ error: 'bad_dates' }, 400);
  if (addDays(from, MAX_DAYS) < to) return json({ error: 'too_many_days' }, 400);

  let rows: Array<Record<string, unknown>> | null = null;
  let counted = '';
  let problem = '';

  for (const statement of statements(from, to)) {
    const answer = await shopifyGraphQL<SessionsAnswer>(QUERY, { query: statement.text });

    if (answer.errors?.length) {
      const message = answer.errors.map((error) => error.message).join('; ');
      const denied = answer.errors.some(
        (error) =>
          (error.extensions as { code?: string } | undefined)?.code === 'ACCESS_DENIED' ||
          /access denied|required access|read_reports/i.test(error.message),
      );
      if (denied) {
        const granted = await grantedScopes();
        return json({ error: 'missing_scope', scope: 'read_reports', granted, detail: message });
      }
      return json({ error: 'shopify_refused', detail: message }, 502);
    }

    const result = answer.data?.shopifyqlQuery;
    if (result?.tableData && Array.isArray(result.tableData.rows)) {
      rows = result.tableData.rows as Array<Record<string, unknown>>;
      counted = statement.counted;
      break;
    }
    problem = result?.parseErrors?.join('; ') || 'Shopify gave no table';
  }

  if (!rows) return json({ error: 'query_refused', detail: problem }, 502);

  const days = rows.flatMap((row) => {
    const day = String(row.day ?? '').slice(0, 10);
    const sessions = Number(row.sessions);
    if (!DAY.test(day) || !Number.isFinite(sessions) || day < from || day > to) return [];
    return [{ day, sessions: Math.max(0, Math.round(sessions)), source: 'shopify', updated_at: new Date().toISOString() }];
  });

  if (days.length > 0) {
    const { error } = await adminClient().from('site_visits').upsert(days, { onConflict: 'day' });
    if (error) return json({ error: 'save_failed', detail: error.message }, 500);
  }

  return json({
    ok: true,
    from,
    to,
    days: days.length,
    sessions: days.reduce((total, row) => total + row.sessions, 0),
    counted,
  });
}));
