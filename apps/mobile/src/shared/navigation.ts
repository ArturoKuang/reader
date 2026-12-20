import type { BookFileFormat } from "../contract/bookIdentity";
import type { Locator } from "../contract/types";

/** Non-empty reader jump destination: either a highlight id, a locator, or both. */
export type JumpTo =
  | { highlightId: string; locator?: Locator }
  | { highlightId?: undefined; locator: Locator };

/** Both kinds of article use the section viewer's mdloc anchors on this device. */
export function passageLocator(format: BookFileFormat, page?: number, cfi?: string): Locator | undefined {
  if (format === "pdf" && page && page > 0) return { format: "pdf", page };
  if (format === "epub" && cfi) return { format: "epub", cfi };
  if ((format === "markdown" || format === "html") && cfi?.startsWith("mdloc(")) {
    return { format: "markdown", anchor: cfi };
  }
  return undefined;
}
