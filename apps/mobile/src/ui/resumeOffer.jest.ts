import { describe, expect, it } from "@jest/globals";
import { parseProgress, serializeProgress } from "../library/progress";
import { POSITION_TOAST_MS } from "../sync/status";
import { applyResume, localResumeLocator, priorLocator, resumeLocator, toastFromOffer } from "./resumeOffer";
import type { ResumeOffer } from "../sync/engine";

function offer(partial: Partial<ResumeOffer> & Pick<ResumeOffer, "locator" | "toast" | "toastLead" | "toastAction">): ResumeOffer {
  return {
    bookId: "sha256:aa",
    deviceId: "mac",
    deviceName: "your Mac",
    seq: 4,
    toastDurationMs: POSITION_TOAST_MS,
    ...partial,
  };
}

const remoteOffer = offer({
  locator: { format: "pdf", page: 4 },
  toast: "Opened where you left off on your Mac · Back to p. 4",
  toastLead: "Opened where you left off on QA v1 Observer Mac",
  toastAction: "Back to p. 4",
});

describe("cross-device position toast", () => {
  it("jumps to the remote page and offers Back to the prior local page", () => {
    const prior = priorLocator("pdf", { page: 1 });
    const planned = applyResume(remoteOffer, prior);
    expect(planned.jump).toEqual({ format: "pdf", page: 4 });
    expect(planned.toast?.lead).toBe("Opened where you left off on QA v1 Observer Mac");
    expect(planned.toast?.action).toBe("Back to p. 1");
    expect(planned.toast?.locator).toEqual({ format: "pdf", page: 1 });
    expect(planned.toast?.durationMs).toBe(POSITION_TOAST_MS);
    expect(resumeLocator(remoteOffer)).toEqual({ format: "pdf", page: 4 });
  });

  it("navigates back to the prior local locator, not the remote page, when the toast action is tapped", () => {
    const prior = { format: "pdf" as const, page: 1 };
    const planned = applyResume(remoteOffer, prior);
    expect(planned.toast?.action).toBe("Back to p. 1");
    expect(planned.toast?.locator).toEqual(prior);
    expect(planned.toast?.locator).not.toEqual(planned.jump);
    expect(planned.jump).toEqual({ format: "pdf", page: 4 });
  });

  it("defaults an unopened PDF to Back to p. 1", () => {
    expect(priorLocator("pdf", null)).toEqual({ format: "pdf", page: 1 });
    expect(priorLocator("pdf", undefined)).toEqual({ format: "pdf", page: 1 });
    const planned = applyResume(remoteOffer, priorLocator("pdf", null));
    expect(planned.toast?.action).toBe("Back to p. 1");
    expect(planned.toast?.locator).toEqual({ format: "pdf", page: 1 });
  });

  it("falls back to a page-less Back label for EPUB", () => {
    const epub = offer({
      locator: { format: "epub", cfi: "epubcfi(/6/8!/4/2/1:0)", progression: 0.5 },
      toast: "Opened where you left off on your Mac · Back to /6/8",
      toastLead: "Opened where you left off on your Mac",
      toastAction: "Back to /6/8",
    });
    const planned = applyResume(epub, priorLocator("epub", { page: undefined }));
    expect(planned.jump).toEqual({ format: "epub", cfi: "epubcfi(/6/8!/4/2/1:0)", progression: 0.5 });
    expect(planned.toast?.action).toBe("Back");
    expect(planned.toast?.locator).toBeNull();
  });

  it("hides the toast when the engine says the position is nearby or ours", () => {
    const hidden = offer({
      locator: { format: "pdf", page: 40 },
      toast: null,
      toastLead: null,
      toastAction: null,
    });
    expect(toastFromOffer(hidden, { format: "pdf", page: 1 })).toBeNull();
    expect(applyResume(hidden, { format: "pdf", page: 1 }).toast).toBeNull();
    expect(applyResume(hidden, { format: "pdf", page: 1 }).jump).toEqual({ format: "pdf", page: 40 });
    expect(resumeLocator(hidden)).toEqual({ format: "pdf", page: 40 });
  });

  it("restores saved local PDF page when reopening without a remote offer", () => {
    const prior = priorLocator("pdf", { page: 7 });
    const planned = applyResume(null, prior);
    expect(planned.jump).toEqual({ format: "pdf", page: 7 });
    expect(planned.toast).toBeNull();
    expect(localResumeLocator("pdf", { page: 7 })).toEqual({ format: "pdf", page: 7 });
    expect(applyResume(null, priorLocator("pdf", { page: 1 }))).toEqual({ jump: null, toast: null });
    expect(applyResume(null, priorLocator("pdf", null))).toEqual({ jump: null, toast: null });
  });

  it("restores saved local EPUB CFI when reopening without a remote offer", () => {
    const cfi = "epubcfi(/6/8!/4/2/1:0)";
    const raw = serializeProgress({ chapterKey: "/6/8", cfi, progression: 0.42, updatedAt: 100 });
    const parsed = parseProgress(raw);
    expect(parsed?.cfi).toBe(cfi);
    const prior = priorLocator("epub", parsed);
    expect(prior).toEqual({ format: "epub", cfi, progression: 0.42 });
    const planned = applyResume(null, prior);
    expect(planned.jump).toEqual({ format: "epub", cfi, progression: 0.42 });
    expect(planned.toast).toBeNull();
  });

  it("restores saved local and remote Markdown anchors", () => {
    const anchor = "mdloc(s=2,a=architecture)";
    const raw = serializeProgress({ anchor, progression: 0.65, updatedAt: 100 });
    const parsed = parseProgress(raw);
    expect(parsed?.anchor).toBe(anchor);
    const prior = priorLocator("markdown", parsed);
    expect(prior).toEqual({ format: "markdown", anchor, progression: 0.65 });
    expect(localResumeLocator("markdown", parsed)).toEqual({ format: "markdown", anchor, progression: 0.65 });
    expect(applyResume(null, prior)).toEqual({
      jump: { format: "markdown", anchor, progression: 0.65 },
      toast: null,
    });

    const remoteMd = offer({
      locator: { format: "markdown", anchor: "mdloc(s=4,a=summary)", progression: 0.9 },
      toast: "Opened where you left off on your Mac · Back",
      toastLead: "Opened where you left off on your Mac",
      toastAction: "Back",
    });
    const remotePlanned = applyResume(remoteMd, prior);
    expect(remotePlanned.jump).toEqual({ format: "markdown", anchor: "mdloc(s=4,a=summary)", progression: 0.9 });
    expect(remotePlanned.toast?.action).toBe("Back");
    expect(remotePlanned.toast?.locator).toEqual(prior);
  });
});
