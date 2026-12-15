// Generated from spec/tokens.json by Scripts/gen-tokens.py. Do not edit by hand.

export const SHARED_TOKENS_VERSION = 2 as const;
export const SHARED_HIGHLIGHT_OPACITY = 0.38 as const;
export const SHARED_HIGHLIGHT_DEFAULT = 1 as const;

export const SHARED_HIGHLIGHT_PALETTE = [
  { id: 1, hex: "#F2C94C" },
  { id: 2, hex: "#6FCF97" },
  { id: 3, hex: "#56CCF2" },
  { id: 4, hex: "#F28FB1" },
  { id: 5, hex: "#BB6BD9" },
  { id: 6, hex: "#F2994A" },
] as const;

export const SHARED_HIGHLIGHT_HEX = [
  "F2C94C",
  "6FCF97",
  "56CCF2",
  "F28FB1",
  "BB6BD9",
  "F2994A",
] as const;

export const SHARED_SYNC_STATUS = {
  synced: { dot: "#27AE60", label: "Synced" },
  syncing: { dot: "#2F80ED", label: "Syncing…" },
  offline: { dot: "#8E8E93", label: "Offline, changes saved" },
  conflict: { dot: "#F2994A", label: "2 versions to review" },
  error: { dot: "#EB5757", label: "Can't reach Mac mini", action: "Retry" },
  storageFull: {
    dot: "#EB5757",
    label: "Mac mini is full",
    detail: "Books paused. Highlights and notes still sync.",
    action: "Check again",
    bookBadge: "Waiting for space",
  },
} as const;

export const SHARED_SPACE = [4, 8, 12, 16, 24, 32] as const;
export const SHARED_RADIUS = { chip: 999, card: 12, sheet: 16, highlightBar: 2 } as const;
export const SHARED_TYPE = {
  title: { size: 22, weight: "600" as const, lineHeight: 28 },
  heading: { size: 17, weight: "600" as const, lineHeight: 22 },
  body: { size: 16, weight: "400" as const, lineHeight: 24 },
  quote: { size: 15, weight: "400" as const, lineHeight: 22 },
  caption: { size: 13, weight: "400" as const, lineHeight: 18 },
} as const;
export const SHARED_TOUCH_TARGET_MIN = 44 as const;
