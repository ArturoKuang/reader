import { useEffect, useRef, useState, type MutableRefObject } from "react";
import { AppState, BackHandler } from "react-native";
import { saveNote } from "../../highlight/store";
import type { BookShelf } from "../../shared/shelf";

export interface NoteDraftController {
  activeId: string | null;
  draft: string;
  setDraft: (text: string) => void;
  setActive: (id: string | null) => void;
  flushDraft: () => boolean;
  openSheet: (id: string) => void;
  dismissSheet: () => void;
  leaveReader: (go: () => void) => void;
}

/**
 * Manages the active highlight note sheet draft, flushing unsaved note text
 * when switching highlights, dismissing, backgrounding, pressing back, or unmounting.
 */
export function useNoteDraft(options: {
  shelfRef: MutableRefObject<BookShelf>;
  commit: (next: BookShelf, opts?: { skipSync?: boolean }) => Promise<void>;
  onNotice: (text: string) => void;
  onBack: () => void;
}): NoteDraftController {
  const { shelfRef, commit, onNotice, onBack } = options;
  const activeIdRef = useRef<string | null>(null);
  const draftRef = useRef("");
  const [activeId, setActiveId] = useState<string | null>(null);
  const [draft, setDraftState] = useState("");

  function setDraft(text: string) {
    draftRef.current = text;
    setDraftState(text);
  }

  function setActive(id: string | null) {
    activeIdRef.current = id;
    setActiveId(id);
  }

  function flushDraft(): boolean {
    const targetId = activeIdRef.current;
    if (!targetId) return false;
    const body = draftRef.current;
    if (body.trim().length === 0) return false;
    const current = shelfRef.current;
    const stored = current.notes.find((note) => note.id === targetId)?.body ?? "";
    if (body.trim() === stored.trim()) return false;
    const saved = saveNote(current.highlights, current.notes, targetId, body, new Date().toISOString());
    if (!saved) return false;
    void commit({ ...current, highlights: saved.highlights, notes: saved.notes });
    onNotice("Note saved");
    return true;
  }

  function openSheet(id: string) {
    if (activeIdRef.current && activeIdRef.current !== id) flushDraft();
    setActive(id);
    setDraft(shelfRef.current.notes.find((note) => note.id === id)?.body ?? "");
  }

  function dismissSheet() {
    flushDraft();
    setActive(null);
    setDraft("");
  }

  const flushDraftRef = useRef(flushDraft);
  const dismissSheetRef = useRef(dismissSheet);
  useEffect(() => {
    flushDraftRef.current = flushDraft;
    dismissSheetRef.current = dismissSheet;
  });

  useEffect(() => {
    const subscription = BackHandler.addEventListener("hardwareBackPress", () => {
      if (activeIdRef.current) {
        dismissSheetRef.current();
        return true;
      }
      onBack();
      return true;
    });
    return () => subscription.remove();
  }, [onBack]);

  useEffect(() => {
    const subscription = AppState.addEventListener("change", (state) => {
      if (state !== "active") flushDraftRef.current();
    });
    return () => subscription.remove();
  }, []);

  useEffect(() => {
    return () => {
      flushDraftRef.current();
    };
  }, []);

  function leaveReader(go: () => void) {
    flushDraft();
    go();
  }

  return {
    activeId,
    draft,
    setDraft,
    setActive,
    flushDraft,
    openSheet,
    dismissSheet,
    leaveReader,
  };
}
