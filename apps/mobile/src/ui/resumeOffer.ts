import type { ResumeOffer } from "../sync/engine";
import type { KnownBookFormat, Locator } from "../sync/wire";
import { POSITION_TOAST_MS } from "../sync/status";

export interface PositionToastView {
  lead: string;
  action: string;
  /** Prior local locator the action jumps back to. Null when no local page/CFI is available (EPUB). */
  locator: Locator | null;
  durationMs: number;
}

export interface ResumePlan {
  /** Remote locator to apply on open, even when the toast stays hidden. */
  jump: Locator | null;
  toast: PositionToastView | null;
}

/**
 * Local locator from before a remote resume jump.
 * An unopened PDF defaults to page 1. EPUB returns its saved CFI when available.
 * Markdown returns its saved section anchor when available.
 */
export function priorLocator(
  format: KnownBookFormat,
  saved?: { page?: number; cfi?: string; anchor?: string; progression?: number } | null,
): Locator | null {
  if (format === "pdf") {
    const page = typeof saved?.page === "number" && saved.page >= 1 ? saved.page : 1;
    return { format: "pdf", page };
  }
  if (format === "markdown") {
    if (typeof saved?.anchor === "string" && saved.anchor.length > 0) {
      return { format: "markdown", anchor: saved.anchor, progression: saved.progression };
    }
    return null;
  }
  if (typeof saved?.cfi === "string" && saved.cfi.length > 0) {
    return { format: "epub", cfi: saved.cfi, progression: saved.progression };
  }
  return null;
}

/** Local locator to restore when reopening without a remote sync jump, or null if at start. */
export function localResumeLocator(
  format: KnownBookFormat,
  saved?: { page?: number; cfi?: string; anchor?: string; progression?: number } | null,
): Locator | null {
  if (format === "pdf") {
    return typeof saved?.page === "number" && saved.page > 1
      ? { format: "pdf", page: saved.page }
      : null;
  }
  if (format === "markdown") {
    return typeof saved?.anchor === "string" && saved.anchor.length > 0
      ? { format: "markdown", anchor: saved.anchor, progression: saved.progression }
      : null;
  }
  return typeof saved?.cfi === "string" && saved.cfi.length > 0
    ? { format: "epub", cfi: saved.cfi, progression: saved.progression }
    : null;
}

/** Button copy for undoing the auto-jump. EPUB has no page, so the label is just "Back". */
export function backActionLabel(locator: Locator | null | undefined): string {
  if (locator?.format === "pdf") return `Back to p. ${locator.page}`;
  return "Back";
}

/** Visible only when the engine produced a toast (other device, not nearby). */
export function toastFromOffer(
  offer: ResumeOffer | null | undefined,
  prior?: Locator | null,
): PositionToastView | null {
  if (!offer?.toastLead || !offer.toastAction) return null;
  return {
    lead: offer.toastLead,
    action: backActionLabel(prior),
    locator: prior ?? null,
    durationMs: offer.toastDurationMs || POSITION_TOAST_MS,
  };
}

export function shouldOfferResume(offer: ResumeOffer | null | undefined): boolean {
  return toastFromOffer(offer) !== null;
}

/** Remote locator to apply on open, even when the toast stays hidden (same device or nearby). */
export function resumeLocator(offer: ResumeOffer | null | undefined): Locator | null {
  return offer?.locator ?? null;
}

/**
 * Auto-jump to the remote locator (pointing the toast action at the prior local locator),
 * or restore the local saved locator when no remote jump is offered.
 */
export function applyResume(offer: ResumeOffer | null | undefined, prior: Locator | null): ResumePlan {
  const remote = resumeLocator(offer);
  if (remote) {
    return {
      jump: remote,
      toast: toastFromOffer(offer, prior),
    };
  }
  const local =
    prior && (prior.format === "epub" || prior.format === "markdown" || (prior.format === "pdf" && prior.page > 1))
      ? prior
      : null;
  return {
    jump: local,
    toast: null,
  };
}
