import type { Locator } from "../contract/types";

/** Non-empty reader jump destination: either a highlight id, a locator, or both. */
export type JumpTo =
  | { highlightId: string; locator?: Locator }
  | { highlightId?: undefined; locator: Locator };
