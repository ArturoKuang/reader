import type { Locator } from "../sync/wire";
import type { LibraryBook } from "../library/catalog";

/** Non-empty reader jump destination: either a highlight id, a locator, or both. */
export type JumpTo =
  | { highlightId: string; locator?: Locator }
  | { highlightId?: undefined; locator: Locator };

export type AppRoute =
  | { name: "library" }
  | { name: "reader"; book: LibraryBook; jumpTo?: JumpTo }
  | { name: "notebook"; book: LibraryBook }
  | { name: "search"; books: readonly LibraryBook[] };

export const libraryRoute: AppRoute = { name: "library" };

export function readerRoute(book: LibraryBook, jumpTo?: JumpTo): AppRoute {
  return jumpTo ? { name: "reader", book, jumpTo } : { name: "reader", book };
}

export function notebookRoute(book: LibraryBook): AppRoute {
  return { name: "notebook", book };
}

export function searchRoute(books: readonly LibraryBook[]): AppRoute {
  return { name: "search", books };
}

export function backFrom(route: AppRoute): AppRoute {
  if (route.name === "notebook") return readerRoute(route.book);
  return libraryRoute;
}
