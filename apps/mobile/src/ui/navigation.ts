import type { JumpTo } from "../shared/navigation";
import type { LibraryBook } from "../library/catalog";
import type { NotebookTab } from "../notebook/items";
import type { SearchFilter } from "../search/display";
import type { WordFilterOption, WordSortOption } from "../shared/words";

export type { JumpTo };

// These are small snapshots taken only when following a passage link. The list is
// rebuilt from the current shelf on Back, preserving its query and disclosures.
export type SearchView = { query: string; filter: SearchFilter };
export type WordsView = {
  query: string; filter: WordFilterOption; sort: WordSortOption; selectedBookId: string; expanded: Set<string>; scrollY?: number;
};
export type NotebookView = {
  tab: NotebookTab; query: string; colorFilter: number | null; sortOrder: "page" | "recent";
  wordFilter: WordFilterOption; showPassages?: boolean; expanded: Set<string>; scrollY?: number;
};

type LibraryRoute = { name: "library" };
type SearchRoute = { name: "search"; books: readonly LibraryBook[]; view?: SearchView };
type WordsRoute = { name: "words"; books: readonly LibraryBook[]; view?: WordsView };
type NotebookRoute = {
  name: "notebook"; book: LibraryBook; view?: NotebookView;
  /** Conflict review opens directly from the library. */
  origin?: LibraryRoute | SearchRoute | WordsRoute;
};
export type PassageOrigin = NotebookRoute | SearchRoute | WordsRoute;
type ReaderRoute = { name: "reader"; book: LibraryBook; jumpTo?: JumpTo; origin?: PassageOrigin };
export type AppRoute = LibraryRoute | ReaderRoute | PassageOrigin | { name: "settings"; books: readonly LibraryBook[] };

export const libraryRoute: LibraryRoute = { name: "library" };

export function readerRoute(book: LibraryBook, jumpTo?: JumpTo, origin?: PassageOrigin): ReaderRoute {
  return { name: "reader", book, ...(jumpTo && { jumpTo }), ...(origin && { origin }) };
}

export function notebookRoute(book: LibraryBook, origin?: NotebookRoute["origin"]): NotebookRoute {
  return { name: "notebook", book, ...(origin && { origin }) };
}

export function searchRoute(books: readonly LibraryBook[]): SearchRoute {
  return { name: "search", books };
}

export function wordsRoute(books: readonly LibraryBook[]): WordsRoute {
  return { name: "words", books };
}

export function settingsRoute(books: readonly LibraryBook[]): AppRoute {
  return { name: "settings", books };
}

export function backFrom(route: AppRoute): AppRoute {
  if (route.name === "notebook") {
    return route.origin?.name === "library" ? libraryRoute : readerRoute(route.book, undefined, route.origin);
  }
  if (route.name === "reader" && route.origin) return route.origin;
  return libraryRoute;
}
