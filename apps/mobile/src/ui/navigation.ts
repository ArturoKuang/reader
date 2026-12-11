import type { JumpTo } from "../shared/navigation";
import type { LibraryBook } from "../library/catalog";

export type { JumpTo };

export type AppRoute =
  | { name: "library" }
  | { name: "reader"; book: LibraryBook; jumpTo?: JumpTo }
  | { name: "notebook"; book: LibraryBook }
  | { name: "search"; books: readonly LibraryBook[] }
  | { name: "words"; books: readonly LibraryBook[] }
  | { name: "settings"; books: readonly LibraryBook[]; returnTo?: LibraryBook };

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

export function wordsRoute(books: readonly LibraryBook[]): AppRoute {
  return { name: "words", books };
}

export function settingsRoute(books: readonly LibraryBook[], returnTo?: LibraryBook): AppRoute {
  return returnTo ? { name: "settings", books, returnTo } : { name: "settings", books };
}

export function backFrom(route: AppRoute): AppRoute {
  if (route.name === "notebook") return readerRoute(route.book);
  if (route.name === "settings" && route.returnTo) return readerRoute(route.returnTo);
  return libraryRoute;
}
