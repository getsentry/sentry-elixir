import { randomBytes } from "node:crypto";
import { test, expect, type APIRequestContext } from "@playwright/test";
import {
  clearLoggedEvents,
  waitForEvents,
  type SentryEvent,
  type TransactionWithSpans,
} from "./helpers";

const PHOENIX_URL = process.env.SENTRY_E2E_PHOENIX_APP_URL;
if (!PHOENIX_URL) {
  throw new Error(
    "Required environment variable SENTRY_E2E_PHOENIX_APP_URL is not set."
  );
}

const UPSTREAM_TRACE_ID = "1f2e3d4c5b6a79881f2e3d4c5b6a7988";
const UPSTREAM_SPAN_ID = "a1b2c3d4e5f60718";

function transactions(events: SentryEvent[]): TransactionWithSpans[] {
  return events.filter(
    (e) => e.type === "transaction"
  ) as TransactionWithSpans[];
}

function findByName(
  events: SentryEvent[],
  name: string
): TransactionWithSpans | undefined {
  return transactions(events).find((t) => t.transaction === name);
}

function findByRoute(
  events: SentryEvent[],
  route: string
): TransactionWithSpans | undefined {
  return transactions(events).find(
    (t) => t.contexts?.trace?.data?.["http.route"] === route
  );
}

test.describe("Trace continued from an upstream service", () => {
  test.beforeEach(() => {
    clearLoggedEvents();
  });

  test("background work is reported as a segment of the upstream trace", async ({
    page,
  }) => {
    await page.setExtraHTTPHeaders({
      traceparent: `00-${UPSTREAM_TRACE_ID}-${UPSTREAM_SPAN_ID}-01`,
    });

    await page.goto(`${PHOENIX_URL}/distributed-traces/handoff`);

    const logged = await waitForEvents((l) =>
      Boolean(
        findByRoute(l.events, "/distributed-traces/handoff") &&
          findByName(l.events, "sync.run")
      )
    );

    const requestTx = findByRoute(
      logged.events,
      "/distributed-traces/handoff"
    );
    const syncTx = findByName(logged.events, "sync.run");

    expect(requestTx).toBeDefined();
    expect(
      syncTx,
      "background sync continuing the upstream trace was not reported"
    ).toBeDefined();

    // The request span already worked before the fix: it is kind: :server with
    // an http.request.method attribute, so the old heuristic promoted it.
    expect(requestTx!.contexts?.trace?.trace_id).toBe(UPSTREAM_TRACE_ID);
    expect(requestTx!.contexts?.trace?.parent_span_id).toBe(UPSTREAM_SPAN_ID);

    // The background sync is a plain internal span whose parent belongs to the
    // upstream service, which is what used to be dropped.
    const syncTrace = syncTx!.contexts?.trace;
    expect(syncTrace?.trace_id).toBe(UPSTREAM_TRACE_ID);
    expect(syncTrace?.parent_span_id).toBe(UPSTREAM_SPAN_ID);
    expect(syncTrace?.op).toBe("sync.run");

    const dbSpan = (syncTx!.spans ?? []).find((s) => s.op === "db");
    expect(dbSpan, "instrumented db span missing from the sync").toBeDefined();
    expect(dbSpan!.parent_span_id).toBe(syncTrace?.span_id);
    expect(dbSpan!.trace_id).toBe(UPSTREAM_TRACE_ID);

    // The upstream context is inherited by every span of the local subtree, so
    // a promotion rule that keyed off it alone would report each span as its
    // own transaction instead of nesting them under the sync.
    const dbTransactions = transactions(logged.events).filter(
      (t) => t.contexts?.trace?.op === "db"
    );

    expect(
      dbTransactions,
      "instrumented child spans were promoted to their own transactions"
    ).toHaveLength(0);
  });

  test("the scenario page triggers the handoff on its own", async ({ page }) => {
    await page.goto(`${PHOENIX_URL}/distributed-traces`);

    await expect(page.locator("h1")).toContainText(
      "Distributed trace scenarios"
    );

    await page.click("a#handoff");
    await expect(page.locator("#result")).toContainText("upstream: 00-");

    const result = await page.locator("#result").textContent();
    const traceId = result!.match(/upstream: 00-([0-9a-f]{32})-/)![1];

    const logged = await waitForEvents((l) =>
      transactions(l.events).some(
        (t) =>
          t.transaction === "sync.run" &&
          t.contexts?.trace?.trace_id === traceId
      )
    );

    const syncTx = transactions(logged.events).find(
      (t) => t.transaction === "sync.run"
    );

    expect(
      syncTx,
      "clicking the scenario link did not produce a reported sync"
    ).toBeDefined();
    expect(syncTx!.contexts?.trace?.trace_id).toBe(traceId);
  });
});

test.describe("W3C traceparent sampling", () => {
  test.skip(process.env.SENTRY_E2E_REAL_DSN === "true", "requires the local envelope log");

  const route = "/api/data";

  async function configure(
    request: APIRequestContext,
    data: {
      traces_sample_rate: number;
      strict_trace_continuation?: boolean;
      traces_sampler?: "sample_without_parent_decision" | null;
    }
  ) {
    const response = await request.put(`${PHOENIX_URL}/sentry-test-config`, { data });
    expect(response.ok()).toBe(true);
  }

  async function sendRequest(
    request: APIRequestContext,
    flags: "00" | "01",
    headers: Record<string, string> = {}
  ) {
    const traceId = randomBytes(16).toString("hex");
    const response = await request.get(`${PHOENIX_URL}${route}`, {
      headers: {
        traceparent: `00-${traceId}-${UPSTREAM_SPAN_ID}-${flags}`,
        ...headers,
      },
    });

    expect(response.ok()).toBe(true);
    return traceId;
  }

  async function reportedRequest() {
    const logged = await waitForEvents(({ events }) => Boolean(findByRoute(events, route)));
    const transaction = findByRoute(logged.events, route);
    expect(transaction, "Phoenix did not report the request").toBeDefined();
    return transaction!;
  }

  test.beforeEach(() => {
    clearLoggedEvents();
  });

  test.afterEach(async ({ request }) => {
    await configure(request, {
      traces_sample_rate: 1.0,
      traces_sampler: null,
      strict_trace_continuation: false,
    });
  });

  test("honors a sampled upstream parent at a zero local sample rate", async ({ request }) => {
    await configure(request, { traces_sample_rate: 0.0 });

    const traceId = await sendRequest(request, "01");
    const transaction = await reportedRequest();

    expect(transaction.contexts?.trace).toMatchObject({
      trace_id: traceId,
      parent_span_id: UPSTREAM_SPAN_ID,
    });
    expect(transaction.spans).toEqual(
      expect.arrayContaining([expect.objectContaining({ description: "fetch_data", trace_id: traceId })])
    );
  });

  test("uses the local rate when the upstream sampled bit is clear", async ({ request }) => {
    await configure(request, { traces_sample_rate: 1.0 });

    const traceId = await sendRequest(request, "00");
    const transaction = await reportedRequest();

    expect(transaction.contexts?.trace).toMatchObject({
      trace_id: traceId,
      parent_span_id: UPSTREAM_SPAN_ID,
    });
  });

  test("starts a fresh trace when W3C baggage names another organization", async ({ request }) => {
    await configure(request, { traces_sample_rate: 1.0 });

    const traceId = await sendRequest(request, "01", { baggage: "sentry-org_id=456" });
    const trace = (await reportedRequest()).contexts?.trace;

    expect(trace?.trace_id).toMatch(/^[a-f0-9]{32}$/);
    expect(trace?.trace_id).not.toBe(traceId);
    expect(trace?.parent_span_id ?? null).toBeNull();
  });

  test("starts a fresh trace in strict mode when W3C baggage has no organization", async ({ request }) => {
    await configure(request, { traces_sample_rate: 1.0, strict_trace_continuation: true });

    const traceId = await sendRequest(request, "01");
    const trace = (await reportedRequest()).contexts?.trace;

    expect(trace?.trace_id).toMatch(/^[a-f0-9]{32}$/);
    expect(trace?.trace_id).not.toBe(traceId);
    expect(trace?.parent_span_id ?? null).toBeNull();
  });

  test("lets traces_sampler drop a sampled parent and keep an undecided parent", async ({ request }) => {
    await configure(request, {
      traces_sample_rate: 0.0,
      traces_sampler: "sample_without_parent_decision",
    });

    await sendRequest(request, "01");
    const traceId = await sendRequest(request, "00");

    const logged = await waitForEvents(({ events }) =>
      transactions(events).some((transaction) => transaction.contexts?.trace?.trace_id === traceId)
    );
    const requests = transactions(logged.events).filter(
      (transaction) => transaction.contexts?.trace?.data?.["http.route"] === route
    );

    expect(requests.map((transaction) => transaction.contexts?.trace?.trace_id)).toEqual([traceId]);
  });
});
