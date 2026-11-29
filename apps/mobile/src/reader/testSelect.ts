import { isTestSelectEnabled } from "../ui/devFlags";

export interface TestSelectRequest {
  readonly quote: string;
  readonly occurrence: number;
  readonly prefix: string;
  readonly suffix: string;
}

const POSITIVE_INT = /^[1-9]\d*$/;

function parseReadersyncUrl(raw: string): URL | null {
  let parsed: URL;
  try {
    parsed = new URL(raw);
  } catch {
    return null;
  }
  if (parsed.protocol !== "readersync:") return null;
  return parsed;
}

/**
 * Returns true only for `readersync://pair...` deep links so debug test links
 * (`readersync://test/...`) are never routed into the pairing flow.
 */
export function isPairingDeepLink(url: string): boolean {
  const parsed = parseReadersyncUrl(url);
  if (!parsed) return false;
  const host = (parsed.hostname || parsed.host).toLowerCase();
  return host === "pair";
}

/**
 * Parse a debug-only `readersync://test/select?quote=...&occurrence=...` deep link.
 * Returns `null` unconditionally in Release builds (`!__DEV__`) or on any invalid input.
 */
export function parseTestSelectUrl(
  url: string,
  options?: { isDev?: boolean },
): TestSelectRequest | null {
  if (!isTestSelectEnabled(options?.isDev)) return null;
  const parsed = parseReadersyncUrl(url);
  if (!parsed) return null;

  const host = (parsed.hostname || parsed.host).toLowerCase();
  const pathname = parsed.pathname.replace(/\/+$/, "");
  if (host !== "test" || pathname !== "/select") return null;

  const quote = parsed.searchParams.get("quote");
  if (quote === null || quote.trim().length === 0) return null;

  const rawOccurrence = parsed.searchParams.get("occurrence");
  let occurrence = 1;
  if (rawOccurrence !== null && rawOccurrence.length > 0) {
    if (!POSITIVE_INT.test(rawOccurrence)) return null;
    const parsedOccurrence = Number(rawOccurrence);
    if (!Number.isSafeInteger(parsedOccurrence) || parsedOccurrence < 1) return null;
    occurrence = parsedOccurrence;
  }

  const prefix = parsed.searchParams.get("prefix") ?? "";
  const suffix = parsed.searchParams.get("suffix") ?? "";
  return { quote, occurrence, prefix, suffix };
}

/** Build a percent-encoded `readersync://test/select?...` deep link for E2E flows and tests. */
export function buildTestSelectUrl(request: {
  quote: string;
  occurrence?: number;
  prefix?: string;
  suffix?: string;
}): string {
  const params = new URLSearchParams();
  params.set("quote", request.quote);
  if (request.occurrence !== undefined && request.occurrence > 1) {
    params.set("occurrence", String(request.occurrence));
  }
  if (request.prefix) params.set("prefix", request.prefix);
  if (request.suffix) params.set("suffix", request.suffix);
  return `readersync://test/select?${params.toString()}`;
}
