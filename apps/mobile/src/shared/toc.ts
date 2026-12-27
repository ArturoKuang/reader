import type { TocItem } from "../contract/types";

/** The heading the reader is under: the one they are at, or on numbered pages the last one before it. */
export function headingAt(toc: readonly TocItem[], place: { page?: number; anchor?: string; section?: string }): TocItem | undefined {
  const { page, anchor, section } = place;
  if (page !== undefined) return toc.filter((item) => item.page !== undefined && item.page <= page).at(-1);
  const id = anchor?.match(/\ba=([^,)]+)/)?.[1];
  return (id !== undefined ? toc.find((item) => item.anchorId === id) : undefined)
    ?? (section ? toc.find((item) => item.label === section) : undefined);
}
