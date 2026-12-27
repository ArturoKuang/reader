import { useCallback, useEffect, useState } from "react";
import { AccessibilityInfo } from "react-native";
import { homeKind } from "../homeLayout";

/** How long the controls introduce themselves when a book opens. */
export const INTRODUCTION_MS = 2200;

/**
 * Whether the controls are over the page. They show when a book opens, then leave it to the reader.
 * A tap on the page brings them back, and reading on sends them away.
 */
export function useChrome({ ready, busy }: {
  /** The page is there to be read. */
  ready: boolean;
  /** A sheet is open, or the reader is searching. */
  busy: boolean;
}) {
  const [shown, setShown] = useState(true);
  const [introducing, setIntroducing] = useState(homeKind !== "ipad"); // An iPad has room for them.
  // Someone who listens to the screen cannot tap a page to find them.
  const [spoken, setSpoken] = useState(false);

  useEffect(() => {
    void AccessibilityInfo.isScreenReaderEnabled().then(setSpoken).catch(() => {});
    const changes = AccessibilityInfo.addEventListener("screenReaderChanged", setSpoken);
    return () => changes.remove();
  }, []);

  const show = useCallback((next: boolean | ((shown: boolean) => boolean)) => {
    setIntroducing(false);
    setShown(next);
  }, []);

  useEffect(() => {
    if (!introducing || !ready || busy) return;
    const leave = setTimeout(() => show(false), INTRODUCTION_MS);
    return () => clearTimeout(leave);
  }, [introducing, ready, busy, show]);

  return { shown: shown || spoken, show };
}
