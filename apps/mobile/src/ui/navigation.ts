import type { JumpTo } from "../shared/navigation";
import type { LibraryBook } from "../library/catalog";
import type { NotebookTab } from "../notebook/items";
import type { WordFilterOption, WordSortOption } from "../shared/words";

export type { JumpTo };

// These are small snapshots taken only when following a passage link. The list is
// rebuilt from the current shelf on Back, preserving its query and disclosures.
export type WordsView = {
  query: string; filter: WordFilterOption; sort: WordSortOption; selectedBookId: string; expanded: Set<string>; scrollY?: number;
};
export type NotebookView = {
  tab: NotebookTab; query: string; colorFilter: number | null; sortOrder: "page" | "recent";
  wordFilter: WordFilterOption; showPassages?: boolean; expanded: Set<string>; scrollY?: number;
};

/** The three places of the app. They stay as they were left while a book is open over them. */
export type HomeTab = "library" | "notes" | "search";
type HomeRoute = { name: HomeTab };
type WordsRoute = { name: "words"; books: readonly LibraryBook[]; view?: WordsView };
type NotebookRoute = {
  name: "notebook"; book: LibraryBook; view?: NotebookView;
  /** Conflict review opens directly from the library. */
  origin?: HomeRoute | WordsRoute | ReaderRoute | ReviewRoute;
};
/** Where a book was opened from. A related note can lead from one book to another. */
export type PassageOrigin = HomeRoute | NotebookRoute | WordsRoute | ReaderRoute | ReviewRoute;
type ReaderRoute = { name: "reader"; book: LibraryBook; jumpTo?: JumpTo; origin?: PassageOrigin };
type ReviewRoute = { name: "review"; books: readonly LibraryBook[] };
type SettingsRoute = { name: "settings"; books: readonly LibraryBook[]; origin?: ReaderRoute };
export type AppRoute = PassageOrigin | SettingsRoute;

export function homeRoute(name: HomeTab): HomeRoute {
  return { name };
}

export const libraryRoute = homeRoute("library");

/** The tab on screen, or null while something is open over the tabs. */
export function homeTab(route: AppRoute): HomeTab | null {
  return route.name === "library" || route.name === "notes" || route.name === "search" ? route.name : null;
}

export function readerRoute(book: LibraryBook, jumpTo?: JumpTo, origin?: PassageOrigin): ReaderRoute {
  return { name: "reader", book, ...(jumpTo && { jumpTo }), ...(origin && { origin }) };
}

export function notebookRoute(book: LibraryBook, origin?: NotebookRoute["origin"]): NotebookRoute {
  return { name: "notebook", book, ...(origin && { origin }) };
}

export function wordsRoute(books: readonly LibraryBook[]): WordsRoute {
  return { name: "words", books };
}

export function settingsRoute(books: readonly LibraryBook[], origin?: ReaderRoute): SettingsRoute {
  return { name: "settings", books, ...(origin && { origin }) };
}

export function reviewRoute(books: readonly LibraryBook[]): ReviewRoute {
  return { name: "review", books };
}

/** A source can lead on to a related book, its notebook or settings. */
export function reviewBehind(route: AppRoute): ReviewRoute | undefined {
  if (route.name === "review") return route;
  return "origin" in route && route.origin ? reviewBehind(route.origin) : undefined;
}

/** What the reader's back button says. */
export function backLabel(origin?: PassageOrigin): string {
  if (!origin || origin.name === "library") return "Library";
  return `Back to ${origin.name === "reader" ? origin.book.title : origin.name}`;
}

export function backFrom(route: AppRoute): AppRoute {
  if (route.name === "notebook") {
    return route.origin?.name === "library" ? libraryRoute : readerRoute(route.book, undefined, route.origin);
  }
  if ((route.name === "reader" || route.name === "settings") && route.origin) return route.origin;
  return route.name === "words" ? homeRoute("notes") : libraryRoute;
}
