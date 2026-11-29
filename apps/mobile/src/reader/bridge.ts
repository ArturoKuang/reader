import type { TextSlice } from "../highlight/locate";

export interface ViewerHighlight {
  id: string;
  color: number;
  hex: string;
  opacity: number;
  quote: string;
  prefix: string;
  suffix: string;
  page?: number;
  cfi?: string;
  section?: string;
  rects: number[][];
}

export type HostToViewer =
  | { type: "open-pdf"; base64: string; workerSource?: string; page?: number }
  | { type: "open-epub"; base64: string; cfi?: string }
  | { type: "restore"; highlights: ViewerHighlight[] }
  | { type: "paint"; highlight: ViewerHighlight }
  | { type: "remove"; id: string }
  | { type: "locate"; id: string; quote: string; prefix: string; suffix: string }
  | {
      type: "select-quote";
      quote: string;
      occurrence?: number;
      prefix?: string;
      suffix?: string;
    }
  | { type: "goto"; page: number }
  | { type: "goto"; cfi: string };

export type ViewerLocatedMessage =
  | {
      type: "located";
      id: string;
      found: true;
      page?: number;
      cfi?: string;
      section?: string;
      prefix: string;
      suffix: string;
      rects: number[][];
      reason?: "restore" | "request";
    }
  | {
      type: "located";
      id: string;
      found: false;
      prefix: string;
      suffix: string;
      rects: number[][];
      reason?: "restore" | "request";
    };

export type ViewerLocationMessage =
  | {
      type: "location";
      format: "pdf";
      page: number;
      pageCount?: number;
    }
  | {
      type: "location";
      format: "epub";
      cfi?: string;
      section?: string;
      progression?: number;
    };

export type ViewerPerfMessage = {
  type: "perf";
  mark: "open-to-first-render";
  format: "pdf" | "epub";
  durationMs: number;
  pageCount?: number;
  sectionCount?: number;
};

export type ViewerToHost =
  | { type: "ready"; format: "pdf" | "epub" }
  | {
      type: "selection";
      quote: string;
      before: string;
      after: string;
      page?: number;
      cfi?: string;
      section?: string;
      rects: number[][];
    }
  | { type: "corpus"; slices: TextSlice[] }
  | ViewerLocatedMessage
  | { type: "open-highlight"; id: string }
  | { type: "error"; message: string }
  | ViewerLocationMessage
  | ViewerPerfMessage;

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

function isOptionalString(value: unknown): value is string | undefined {
  return value === undefined || typeof value === "string";
}

function isOptionalNumber(value: unknown): value is number | undefined {
  return value === undefined || (typeof value === "number" && Number.isFinite(value));
}

function isOptionalPositiveInt(value: unknown): value is number | undefined {
  return value === undefined || (typeof value === "number" && Number.isSafeInteger(value) && value >= 1);
}

function isRects(value: unknown): value is number[][] {
  return (
    Array.isArray(value) &&
    value.every((row) => Array.isArray(row) && row.every((item) => typeof item === "number" && Number.isFinite(item)))
  );
}

function isReason(value: unknown): value is "restore" | "request" | undefined {
  return value === undefined || value === "restore" || value === "request";
}

export function parseHostMessage(raw: string): HostToViewer | null {
  let value: unknown;
  try {
    value = JSON.parse(raw);
  } catch {
    return null;
  }
  if (!isRecord(value) || typeof value.type !== "string") return null;
  switch (value.type) {
    case "open-pdf":
      if (typeof value.base64 !== "string" || !isOptionalString(value.workerSource) || !isOptionalNumber(value.page)) {
        return null;
      }
      return value as HostToViewer;
    case "open-epub":
      if (typeof value.base64 !== "string" || !isOptionalString(value.cfi)) return null;
      return value as HostToViewer;
    case "restore":
      if (!Array.isArray(value.highlights)) return null;
      return value as HostToViewer;
    case "paint":
      if (!isRecord(value.highlight) || typeof value.highlight.id !== "string") return null;
      return value as HostToViewer;
    case "remove":
      if (typeof value.id !== "string") return null;
      return value as HostToViewer;
    case "locate":
      if (
        typeof value.id !== "string" ||
        typeof value.quote !== "string" ||
        typeof value.prefix !== "string" ||
        typeof value.suffix !== "string"
      ) {
        return null;
      }
      return value as HostToViewer;
    case "select-quote":
      if (
        typeof value.quote !== "string" ||
        value.quote.trim().length === 0 ||
        !isOptionalPositiveInt(value.occurrence) ||
        !isOptionalString(value.prefix) ||
        !isOptionalString(value.suffix)
      ) {
        return null;
      }
      return {
        type: "select-quote",
        quote: value.quote,
        occurrence: value.occurrence,
        prefix: value.prefix,
        suffix: value.suffix,
      };
    case "goto": {
      const hasPage = typeof value.page === "number" && Number.isFinite(value.page);
      const hasCfi = typeof value.cfi === "string" && value.cfi.length > 0;
      if (hasPage === hasCfi) return null;
      return hasPage ? { type: "goto", page: value.page as number } : { type: "goto", cfi: value.cfi as string };
    }
    default:
      return null;
  }
}

export function parseViewerMessage(raw: string): ViewerToHost | null {
  let value: unknown;
  try {
    value = JSON.parse(raw);
  } catch {
    return null;
  }
  if (!isRecord(value) || typeof value.type !== "string") return null;
  switch (value.type) {
    case "ready":
      if (value.format !== "pdf" && value.format !== "epub") return null;
      return { type: "ready", format: value.format };
    case "selection":
      if (
        typeof value.quote !== "string" ||
        typeof value.before !== "string" ||
        typeof value.after !== "string" ||
        !isOptionalNumber(value.page) ||
        !isOptionalString(value.cfi) ||
        !isOptionalString(value.section) ||
        !isRects(value.rects)
      ) {
        return null;
      }
      return value as ViewerToHost;
    case "corpus":
      if (!Array.isArray(value.slices)) return null;
      return value as ViewerToHost;
    case "located":
      if (
        typeof value.id !== "string" ||
        typeof value.found !== "boolean" ||
        typeof value.prefix !== "string" ||
        typeof value.suffix !== "string" ||
        !isRects(value.rects) ||
        !isReason(value.reason)
      ) {
        return null;
      }
      if (value.found) {
        if (!isOptionalNumber(value.page) || !isOptionalString(value.cfi) || !isOptionalString(value.section)) {
          return null;
        }
        return {
          type: "located",
          id: value.id,
          found: true,
          page: value.page,
          cfi: value.cfi,
          section: value.section,
          prefix: value.prefix,
          suffix: value.suffix,
          rects: value.rects,
          reason: value.reason,
        };
      }
      if (value.page !== undefined || value.cfi !== undefined || value.section !== undefined) {
        return null;
      }
      return {
        type: "located",
        id: value.id,
        found: false,
        prefix: value.prefix,
        suffix: value.suffix,
        rects: value.rects,
        reason: value.reason,
      };
    case "open-highlight":
      if (typeof value.id !== "string") return null;
      return { type: "open-highlight", id: value.id };
    case "error":
      if (typeof value.message !== "string") return null;
      return { type: "error", message: value.message };
    case "location":
      if (value.format === "pdf") {
        if (typeof value.page !== "number" || !Number.isFinite(value.page) || !isOptionalNumber(value.pageCount)) {
          return null;
        }
        return {
          type: "location",
          format: "pdf",
          page: value.page,
          pageCount: value.pageCount,
        };
      }
      if (value.format === "epub") {
        if (!isOptionalString(value.cfi) || !isOptionalString(value.section) || !isOptionalNumber(value.progression)) {
          return null;
        }
        return {
          type: "location",
          format: "epub",
          cfi: value.cfi,
          section: value.section,
          progression: value.progression,
        };
      }
      return null;
    case "perf":
      if (
        value.mark !== "open-to-first-render" ||
        (value.format !== "pdf" && value.format !== "epub") ||
        typeof value.durationMs !== "number" ||
        !Number.isFinite(value.durationMs) ||
        value.durationMs < 0 ||
        !isOptionalNumber(value.pageCount) ||
        !isOptionalNumber(value.sectionCount)
      ) {
        return null;
      }
      return {
        type: "perf",
        mark: value.mark,
        format: value.format,
        durationMs: value.durationMs,
        pageCount: value.pageCount,
        sectionCount: value.sectionCount,
      };
    default:
      return null;
  }
}
