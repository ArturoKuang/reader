import type { BookFileFormat } from "../contract/bookIdentity";
import type { Locator } from "../contract/types";
import type { TextPlace } from "./bookText";

/** Where to open a book: at a saved passage, a place, or a line of its text. */
export type JumpTo =
  | { highlightId: string; locator?: Locator; sourceOnly?: boolean; line?: undefined }
  | { highlightId?: undefined; locator: Locator; line?: undefined }
  | { highlightId?: undefined; locator?: undefined; line: TextPlace };

/** Both kinds of article use the section viewer's mdloc anchors on this device. */
export function passageLocator(format: BookFileFormat, page?: number, cfi?: string): Locator | undefined {
  if (format === "pdf" && page && page > 0) return { format: "pdf", page };
  if (format === "epub" && cfi) return { format: "epub", cfi };
  if ((format === "markdown" || format === "html") && cfi?.startsWith("mdloc(")) {
    return { format: "markdown", anchor: cfi };
  }
  return undefined;
}
