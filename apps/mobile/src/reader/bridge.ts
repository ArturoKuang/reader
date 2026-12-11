import type { TocItem } from "../contract/types";
import type { TextSlice } from "../highlight/locate";
import type { ReadingAppearance } from "../shared/settings";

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
  | { type: "open-markdown"; html: string; title: string; anchor?: string; progression?: number }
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
  | { type: "goto"; cfi: string }
  | { type: "goto"; href: string }
  | { type: "goto"; anchorId: string }
  | { type: "goto"; scrollFraction: number }
  | { type: "goto"; anchor: string; progression?: number }
  | { type: "set-appearance"; appearance: ReadingAppearance }
  | { type: "set-rotations"; rotations: Record<string, number> }
  | { type: "find"; query: string }
  | { type: "find-step"; direction: "next" | "prev" }
  | { type: "find-clear" }
  | { type: "tts-speak"; text: string; rate: number; followAlong: boolean; page?: number; chunkIndex: number }
  | { type: "tts-stop" };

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
    }
  | {
      type: "location";
      format: "markdown";
      anchor: string;
      section?: string;
      progression?: number;
    };

export type ViewerPerfMessage = {
  type: "perf";
  mark: "open-to-first-render";
  format: "pdf" | "epub" | "markdown";
  durationMs: number;
  pageCount?: number;
  sectionCount?: number;
};

export type ViewerToHost =
  | { type: "ready"; format: "pdf" | "epub" | "markdown" }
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
  | ViewerPerfMessage
  | { type: "toc"; items: TocItem[] }
  | { type: "find-result"; query: string; total: number; active: number }
  | { type: "tts-event"; state: "started" | "ended" | "error"; chunkIndex: number; message?: string }
  | { type: "tap-center" };

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

function isOptionalString(value: unknown): value is string | undefined {
  return value === undefined || typeof value === "string";
}

function isOptionalNumber(value: unknown): value is number | undefined {
  return value === undefined || (typeof value === "number" && Number.isFinite(value));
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

function isTocItems(value: unknown): value is TocItem[] {
  return (
    Array.isArray(value) &&
    value.every(
      (item) =>
        isRecord(item) &&
        typeof item.id === "string" &&
        typeof item.label === "string" &&
        typeof item.level === "number",
    )
  );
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
      if (value.format !== "pdf" && value.format !== "epub" && value.format !== "markdown") return null;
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
      if (value.format === "markdown") {
        if (
          typeof value.anchor !== "string" ||
          value.anchor.length === 0 ||
          !isOptionalString(value.section) ||
          !isOptionalNumber(value.progression)
        ) {
          return null;
        }
        return {
          type: "location",
          format: "markdown",
          anchor: value.anchor,
          section: value.section,
          progression: value.progression,
        };
      }
      return null;
    case "perf":
      if (
        value.mark !== "open-to-first-render" ||
        (value.format !== "pdf" && value.format !== "epub" && value.format !== "markdown") ||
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
    case "toc":
      if (!isTocItems(value.items)) return null;
      return { type: "toc", items: value.items };
    case "find-result":
      if (
        typeof value.query !== "string" ||
        typeof value.total !== "number" ||
        typeof value.active !== "number"
      ) {
        return null;
      }
      return { type: "find-result", query: value.query, total: value.total, active: value.active };
    case "tts-event":
      if (
        (value.state !== "started" && value.state !== "ended" && value.state !== "error") ||
        typeof value.chunkIndex !== "number" ||
        !isOptionalString(value.message)
      ) {
        return null;
      }
      return {
        type: "tts-event",
        state: value.state,
        chunkIndex: value.chunkIndex,
        ...(value.message ? { message: value.message } : {}),
      };
    case "tap-center":
      return { type: "tap-center" };
    default:
      return null;
  }
}
