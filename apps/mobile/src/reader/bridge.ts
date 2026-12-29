import type { TocItem } from "../contract/types";
import type { TextSlice } from "../highlight/locate";
import type { TextPlace } from "../shared/bookText";
import type { HelpView } from "../shared/helpView";
import type { ReadingAppearance } from "../shared/settings";
import type { HelpPassage } from "./help";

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
  /** The highlight also has a note, so it is underlined too. */
  hasNote?: boolean;
  /**
   * A note with no highlight, or a kept word. A note about a whole argument is a dot in the margin.
   * An echo is a hollow square there: an earlier note comes up again in this line.
   */
  look?: "note" | "dot" | "echo";
}

export type HostToViewer =
  /** Help for the selection `view.id` names. `saved` opens it on a highlight or a note instead. */
  | { type: "help"; view: HelpView | null; saved?: string }
  | { type: "glow"; id: string }
  /** Echoes stay out of sight while the reader is getting help or listening. */
  | { type: "hide-echoes"; hidden: boolean }
  | { type: "open-pdf"; base64: string; workerSource?: string; page?: number }
  | { type: "open-epub"; base64: string; cfi?: string }
  | { type: "open-html"; source: string; title: string; anchor?: string; progression?: number }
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
  /** On a local return, prefer the saved scroll position if it's still within this section. */
  | { type: "goto"; anchor: string; progression?: number; restoreScroll?: boolean }
  | { type: "set-appearance"; appearance: ReadingAppearance }
  /** What lies over the page: the status bar, the home bar, and the controls above its first line. */
  | { type: "set-room"; top: number; bottom: number; start: number }
  | { type: "set-rotations"; rotations: Record<string, number> }
  | { type: "find"; query: string }
  | { type: "find-step"; direction: "next" | "prev" }
  | { type: "find-clear" }
  | { type: "tts-position" }
  | { type: "tts-follow"; page?: number; spineIndex?: number; markdownSection?: number; start: number; end: number }
  | { type: "tts-stop" }
  /** The reader wants help with what is being read aloud. It comes back as a selection. */
  | { type: "tts-explain"; page?: number; spineIndex?: number; markdownSection?: number; start: number; end: number }
  /** Brings a line of the book's text into view. */
  | ({ type: "reveal" } & TextPlace)
  /** Asks for a small picture of the book's cover, or of its first page. */
  | { type: "cover" }
  | { type: "pacer-start"; wpm: number; spotlight: boolean; rampEnabled: boolean; rampTargetWpm: number }
  | { type: "pacer-pause" }
  | { type: "pacer-resume" }
  | { type: "pacer-stop" }
  | { type: "pacer-step"; delta: -1 | 1 }
  | { type: "pacer-config"; wpm: number; spotlight: boolean; rampEnabled: boolean; rampTargetWpm: number };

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

export type ViewerPacerStateMessage = {
  type: "pacer-state";
  active: boolean;
  playing: boolean;
  wpm: number;
  effectiveWpm: number;
  spotlight: boolean;
  rampEnabled: boolean;
  sentenceIndex: number;
  sentenceCount: number;
};

/** The first character in view, after the page has come to rest. */
export interface ViewerPlaceMessage {
  type: "place";
  page?: number;
  spineIndex?: number;
  markdownSection?: number;
  offset: number;
}

export type ViewerToHost =
  | { type: "ready"; format: "pdf" | "epub" | "markdown" }
  | ({ type: "selection" } & HelpPassage)
  | { type: "help-action"; id: string; act: string; value?: string }
  | { type: "help-draft"; id: string; question: string; words: string }
  | { type: "corpus"; slices: (TextSlice & { playbackText?: string })[] }
  | ViewerLocatedMessage
  /** A tap on a highlight, or on anything else marked on the page. */
  | { type: "open-highlight"; id: string }
  | { type: "error"; message: string }
  | ViewerLocationMessage
  | ViewerPerfMessage
  | { type: "toc"; items: TocItem[] }
  | { type: "find-result"; query: string; total: number; active: number }
  | { type: "tap-center" }
  /** The reader scrolled or turned the page. */
  | { type: "moved" }
  | { type: "tts-position"; markdownSection: number; offset: number }
  | ViewerPlaceMessage
  | { type: "cover"; jpeg: string }
  | ViewerPacerStateMessage;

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

export function parsePacerCommand(raw: string): HostToViewer | null {
  let value: unknown;
  try {
    value = JSON.parse(raw);
  } catch {
    return null;
  }
  if (!isRecord(value) || typeof value.type !== "string") return null;
  switch (value.type) {
    case "pacer-start":
    case "pacer-config":
      if (
        typeof value.wpm !== "number" ||
        !Number.isFinite(value.wpm) ||
        typeof value.spotlight !== "boolean" ||
        typeof value.rampEnabled !== "boolean" ||
        typeof value.rampTargetWpm !== "number" ||
        !Number.isFinite(value.rampTargetWpm)
      ) {
        return null;
      }
      return {
        type: value.type,
        wpm: value.wpm,
        spotlight: value.spotlight,
        rampEnabled: value.rampEnabled,
        rampTargetWpm: value.rampTargetWpm,
      };
    case "pacer-pause":
    case "pacer-resume":
    case "pacer-stop":
      return { type: value.type };
    case "pacer-step":
      if (value.delta !== -1 && value.delta !== 1) return null;
      return { type: "pacer-step", delta: value.delta };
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
      if (value.format !== "pdf" && value.format !== "epub" && value.format !== "markdown") return null;
      return { type: "ready", format: value.format };
    case "selection":
      if (
        typeof value.id !== "string" ||
        typeof value.quote !== "string" ||
        typeof value.before !== "string" ||
        typeof value.after !== "string" ||
        typeof value.sentence !== "string" ||
        (value.whole !== undefined && typeof value.whole !== "boolean") ||
        (value.ask !== undefined && typeof value.ask !== "boolean") ||
        !isOptionalNumber(value.page) ||
        !isOptionalString(value.cfi) ||
        !isOptionalString(value.section) ||
        !isOptionalNumber(value.offset) ||
        !isOptionalNumber(value.spineIndex) ||
        !isOptionalNumber(value.markdownSection) ||
        !isRects(value.rects)
      ) {
        return null;
      }
      return value as ViewerToHost;
    case "help-action":
      if (typeof value.id !== "string" || typeof value.act !== "string" || !isOptionalString(value.value)) return null;
      return { type: "help-action", id: value.id, act: value.act, value: value.value };
    case "help-draft":
      if (typeof value.id !== "string" || typeof value.question !== "string" || typeof value.words !== "string") return null;
      return { type: "help-draft", id: value.id, question: value.question, words: value.words };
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
    case "tap-center":
    case "moved":
      return { type: value.type };
    case "place": {
      const { page, spineIndex, markdownSection, offset } = value;
      if (!isOptionalNumber(page) || !isOptionalNumber(spineIndex) || !isOptionalNumber(markdownSection) || typeof offset !== "number") return null;
      return { type: "place", page, spineIndex, markdownSection, offset };
    }
    case "cover":
      return typeof value.jpeg === "string" && value.jpeg ? { type: "cover", jpeg: value.jpeg } : null;
    case "tts-position":
      if (typeof value.markdownSection !== "number" || !Number.isSafeInteger(value.markdownSection) || value.markdownSection < 0 ||
          typeof value.offset !== "number" || !Number.isSafeInteger(value.offset) || value.offset < 0) return null;
      return { type: "tts-position", markdownSection: value.markdownSection, offset: value.offset };
    case "pacer-state":
      if (
        typeof value.active !== "boolean" ||
        typeof value.playing !== "boolean" ||
        typeof value.wpm !== "number" ||
        !Number.isFinite(value.wpm) ||
        typeof value.effectiveWpm !== "number" ||
        !Number.isFinite(value.effectiveWpm) ||
        typeof value.spotlight !== "boolean" ||
        typeof value.rampEnabled !== "boolean" ||
        typeof value.sentenceIndex !== "number" ||
        !Number.isFinite(value.sentenceIndex) ||
        typeof value.sentenceCount !== "number" ||
        !Number.isFinite(value.sentenceCount)
      ) {
        return null;
      }
      return {
        type: "pacer-state",
        active: value.active,
        playing: value.playing,
        wpm: value.wpm,
        effectiveWpm: value.effectiveWpm,
        spotlight: value.spotlight,
        rampEnabled: value.rampEnabled,
        sentenceIndex: value.sentenceIndex,
        sentenceCount: value.sentenceCount,
      };
    default:
      return null;
  }
}
