import AsyncStorage from "@react-native-async-storage/async-storage";
import { useEffect, useEffectEvent, useState, type RefObject } from "react";
import { AppState, BackHandler, Share } from "react-native";
import type { LookupRecord, NoteRecord, PassageAnchor, WordRecord } from "../../contract/types";
import { wordId } from "../../contract/wordId";
import { normalizeEpubSection } from "../../highlight/epubSection";
import type { TextSlice } from "../../highlight/locate";
import { captureAnchor } from "../../highlight/selection";
import { addHighlight, recall, removeHighlight, saveNote } from "../../highlight/store";
import type { LibraryBook } from "../../library/catalog";
import { locationLabel } from "../../notebook/items";
import type { HostToViewer } from "../../reader/bridge";
import { lookupDictionaryWord } from "../../reader/dictionary";
import { PassageHelp, type HelpHost, type HelpPassage } from "../../reader/help";
import { makeId } from "../../reader/ids";
import { STUDIO_KEY, studioOrigin, studioRequest, tutorPayload } from "../../reader/studioTutor";
import { openSavedPassage, savedAt } from "../../reader/viewerMarks";
import { connectedTo, saying } from "../../shared/noteText";
import { readable } from "../../shared/passageText";
import { findRelated, type EarlierNote } from "../../shared/relatedNotes";
import type { BookShelf } from "../../shared/shelf";
import { recordWordLookup, removeWord, undoWordLookup, type WordUndoSnapshot } from "../../shared/words";
import { speakWord, stopPronunciation } from "../PronounceWord";
import type { SyncController } from "../sync/SyncProvider";
import { tokens } from "../tokens";

interface Options {
  book: LibraryBook;
  shelfRef: RefObject<BookShelf>;
  slices: readonly TextSlice[];
  syncRef: RefObject<SyncController | null>;
  commit: (next: BookShelf, options?: { skipSync?: boolean }) => Promise<void>;
  send: (message: HostToViewer) => void;
  /** The notes and kept words of every book, this one's as they are now. */
  everyNote: () => Promise<EarlierNote[]>;
  notify: (text: string) => void;
  offerUndo: (text: string, undo: () => void) => void;
  onOpen: () => void;
  onListen: (passage: HelpPassage) => void;
  onPeek: (note: EarlierNote) => void;
  onConnect: (id: string) => void;
  onSettings: () => void;
  /** Android's Back when no help is open. */
  onBack: () => void;
}

/** The passage's own words and the 80 characters around them, which is how every note finds its place again. */
function anchorOf(passage: HelpPassage, format: LibraryBook["format"]): PassageAnchor & { rects: number[][] } {
  const { before, quote, after, page, cfi, spineIndex, rects } = passage;
  const section = format === "epub" ? normalizeEpubSection(passage.section, spineIndex ?? 0) : passage.section;
  return { ...captureAnchor(before + quote + after, before.length, before.length + quote.length, page, section), cfi, rects };
}

function noteFrom(passage: HelpPassage, format: LibraryBook["format"], body: string): NoteRecord {
  const { rects: _, ...anchor } = anchorOf(passage, format);
  const now = new Date().toISOString();
  return { id: makeId("n"), ...anchor, created: now, updated: now, ai: false, scope: "passage", body, extras: {} };
}

/** What help can read and change in the open book. */
function hostFor(options: Options): HelpHost {
  const { book, shelfRef, syncRef, commit, send, notify, offerUndo, everyNote } = options;

  function undoWord(undo: WordUndoSnapshot) {
    void commit({ ...shelfRef.current, words: undoWordLookup(shelfRef.current.words ?? [], undo) }, { skipSync: true });
    if (undo.previous) void syncRef.current?.putWord?.(book.fingerprint, undo.previous);
    else void syncRef.current?.deleteWord?.(book.fingerprint, undo.wordId);
  }

  return {
    book: book.fingerprint,
    colors: tokens.highlight.palette.map(({ id, hex, name }) => ({ id, hex, name })),
    show: (view, saved) => send({ type: "help", view, ...(saved ? { saved } : {}) }),
    opened: options.onOpen,
    closed: stopPronunciation,
    async related(passage, except) {
      return findRelated(readable(passage.quote), await everyNote(), book.fingerprint, { excluding: except, limit: 1 });
    },
    async dictionary(term) {
      const { definition, partOfSpeech, pronunciation } = await lookupDictionaryWord(term);
      return { meaning: definition, part: partOfSpeech, said: pronunciation };
    },
    keptWord(term, sentence) {
      const word = shelfRef.current.words?.find((item) => item.id === wordId(term));
      if (!word?.explanation || !word.lookups.some((lookup) => readable(lookup.sentence) === sentence)) return null;
      return { meaning: word.definition, here: word.explanation, part: word.partOfSpeech, said: word.pronunciation };
    },
    hasTutor: async () => studioOrigin(await AsyncStorage.getItem(STUDIO_KEY) ?? "") !== null,
    async ask({ quote, context, word, page, section }, question, last, signal) {
      const address = await AsyncStorage.getItem(STUDIO_KEY) ?? "";
      return studioRequest(address, tutorPayload({ bookTitle: book.title, locationLabel: locationLabel({ page, section }), quote, context, word }, question, last), signal);
    },
    saved: (passage) => savedAt(shelfRef.current, passage),
    keepWord(passage, term, gloss) {
      const { rects: _, ...anchor } = anchorOf(passage, book.format);
      const lookup: LookupRecord = { ...anchor, id: makeId("l"), quote: term, sentence: passage.sentence || readable(passage.quote), date: new Date().toISOString(), extras: {} };
      const recorded = recordWordLookup(shelfRef.current.words ?? [], {
        word: term, definition: gloss.meaning, pronunciation: gloss.said, partOfSpeech: gloss.part, occurrence: lookup,
      });
      const entry: WordRecord = { ...recorded.entry, ...(gloss.here ? { explanation: gloss.here, explanationProvider: "Mac Studio" } : {}) };
      void commit({ ...shelfRef.current, words: recorded.words.map((word) => (word.id === entry.id ? entry : word)) }, { skipSync: true });
      void syncRef.current?.putWord?.(book.fingerprint, entry);
      void syncRef.current?.putLookup?.(book.fingerprint, entry.id, lookup);
      offerUndo(`Kept “${term}”`, () => undoWord(recorded.undo));
    },
    removeWord(id) {
      const words = shelfRef.current.words ?? [];
      const word = words.find((item) => item.id === id);
      if (!word) return;
      void commit({ ...shelfRef.current, words: removeWord(words, id) }, { skipSync: true });
      void syncRef.current?.deleteWord?.(book.fingerprint, id);
      offerUndo(`Removed “${word.word}”`, () => undoWord({ wordId: id, previous: word }));
    },
    keepNote(passage, { highlight, note: earlier }, question, words) {
      const shelf = shelfRef.current;
      const before = shelf.notes.find(({ id }) => id === (earlier?.id ?? highlight?.id));
      const body = saying(before?.body ?? "", question, words);
      const now = new Date().toISOString();
      if (earlier && shelf.notes.some(({ id }) => id === earlier.id)) {
        void commit({ ...shelf, notes: shelf.notes.map((note) => (note.id === earlier.id ? { ...note, body, updated: now } : note)) });
        return earlier.id;
      }
      // A note on a highlight shares its id, which is how the Mac ties the two together.
      const linked = highlight && saveNote(shelf.highlights, shelf.notes, highlight.id, body, now);
      if (highlight && linked) {
        void commit({ ...shelf, notes: linked.notes });
        return highlight.id;
      }
      const note = noteFrom(passage, book.format, body);
      void commit({ ...shelf, notes: [...shelf.notes, note] });
      return note.id;
    },
    keptUnfinished: () => notify("Kept your note"),
    deleteNote(id) {
      const { notes } = shelfRef.current;
      const restore = recall(notes, id);
      void commit({ ...shelfRef.current, notes: notes.filter((note) => note.id !== id) });
      offerUndo("Note deleted", () => void commit({ ...shelfRef.current, notes: restore(shelfRef.current.notes) }));
    },
    async connected(id) {
      const notes = await everyNote();
      const note = notes.find((item) => item.id === id && item.book === book.fingerprint);
      return note ? connectedTo(note, notes) : [];
    },
    connect: (id) => options.onConnect(id),
    highlight(passage, { highlight }, color) {
      const shelf = shelfRef.current;
      if (color !== null) {
        const highlights = highlight
          ? shelf.highlights.map((item) => (item.id === highlight.id ? { ...item, color } : item))
          : addHighlight(shelf.highlights, anchorOf(passage, book.format), color, makeId("h")).highlights;
        void commit({ ...shelf, highlights, lastColor: color });
        return;
      }
      if (!highlight) return;
      const [highlights, notes] = [recall(shelf.highlights, highlight.id), recall(shelf.notes, highlight.id)];
      const noted = shelf.notes.some((note) => note.id === highlight.id);
      void commit({ ...shelf, ...removeHighlight(shelf.highlights, shelf.notes, highlight.id) });
      offerUndo(noted ? "Highlight and note removed" : "Highlight removed", () => {
        const now = shelfRef.current;
        void commit({ ...now, highlights: highlights(now.highlights), notes: notes(now.notes) });
      });
    },
    peek: (note) => options.onPeek(note),
    copied(text, done) {
      if (done) notify("Copied");
      else void Share.share({ message: text });
    },
    share: (text) => void Share.share({ message: `“${text}” — ${book.title}` }),
    listen: (passage) => options.onListen(passage),
    speak(word, changed) {
      speakWord(word, (state) => {
        changed(state === "playing");
        if (state === "failed") notify("No voice is available on this phone");
      });
    },
    hush: stopPronunciation,
    openSettings: () => options.onSettings(),
    glow: (id) => send({ type: "glow", id }),
  };
}

/** Runs the help card for the open book: what it reads, what it saves, and when it closes. */
export function usePassageHelp(options: Options) {
  const [open, setOpen] = useState(false);
  const [help] = useState(() => new PassageHelp(setOpen));

  useEffect(() => {
    help.connect(hostFor(options));
  });

  const goBack = useEffectEvent(() => options.onBack());
  useEffect(() => {
    const back = BackHandler.addEventListener("hardwareBackPress", () => {
      if (!help.back()) goBack();
      return true;
    });
    const state = AppState.addEventListener("change", (next) => {
      if (next !== "active") help.saveUnfinished();
    });
    return () => {
      back.remove();
      state.remove();
      help.close();
    };
  }, [help]);

  /** Opens what the reader saved under this id. False when nothing on a page has it. */
  function openSaved(id: string): boolean {
    const found = openSavedPassage(options.shelfRef.current, id, options.slices);
    if (!found) return false;
    help.openSaved({ ...found.passage, id: `${id}-${Date.now()}` }, id, found.saved);
    return true;
  }

  return { help, helpOpen: open, openSaved };
}
