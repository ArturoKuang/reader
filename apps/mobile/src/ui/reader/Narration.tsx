import { useEffect, useMemo, useRef, useState } from "react";
import { AppState } from "react-native";
import * as Speech from "expo-speech";
import type { HostToViewer } from "../../reader/bridge";
import {
  buildTtsPlan, elapsedPlanSeconds, nextSpeedPreset, totalPlanSeconds,
} from "../../shared/ttsPlanner";
import type { TextSlice } from "../../shared/passageText";
import { TTSPlayerBar } from "./TTSPlayerBar";

export type NarrationPosition =
  | { page?: number; cfi?: string; section?: string }
  /** An exact place: a page, an EPUB chapter or an article section, and how far into its text. */
  | { page?: number; spineIndex?: number; markdownSection?: number; offset: number };

export function Narration({ slices, position, held = false, rate, follow, place, bookmarked, onRate, onClose, send }: {
  slices: readonly TextSlice[];
  position: NarrationPosition;
  /** Something else has the reader's attention, such as help with a word. */
  held?: boolean;
  rate: number;
  follow: boolean;
  /** Where the reader is, while the controls are showing. */
  place?: string;
  bookmarked?: boolean;
  onRate: (rate: number) => void;
  onClose: () => void;
  send: (message: HostToViewer) => void;
}) {
  // Build only on demand. Position reports from the viewer must never restart speech.
  const [initial] = useState(position);
  const plan = useMemo(() => {
    const chunks = buildTtsPlan(slices);
    if ("offset" in initial) {
      const unit = initial.markdownSection !== undefined ? "markdownSection" : initial.spineIndex !== undefined ? "spineIndex" : "page";
      const wanted = initial[unit] ?? 0;
      const first = chunks.findIndex((part) => {
        const at = part[unit];
        return at !== undefined && (at > wanted || (at === wanted && part.end > initial.offset));
      });
      return { chunks, first: first < 0 ? Math.max(0, chunks.length - 1) : first };
    }
    const { page, cfi, section } = initial;
    const step = cfi?.match(/^epubcfi\(\/6\/(\d+)/)?.[1];
    const first = chunks.findIndex((part) => {
      if (page) return (part.page ?? 0) >= page;
      if (step) return part.spineIndex === Number(step) / 2 - 1;
      return part.section === section;
    });
    return { chunks, first: Math.max(0, first) };
  }, [slices, initial]);
  const [cursor, setCursor] = useState<number | null>(null);
  const index = cursor ?? plan.first;
  const chunk = plan.chunks[index];
  const [playing, setPlaying] = useState(true);
  const [wasHeld, setWasHeld] = useState(held);
  if (held !== wasHeld) {
    setWasHeld(held);
    if (held) setPlaying(false);
  }
  const [started, setStarted] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const ready = useRef<Promise<Speech.Voice[]> | null>(null);

  useEffect(() => {
    const subscription = AppState.addEventListener("change", (state) => {
      if (state !== "active") setPlaying(false);
    });
    return () => subscription.remove();
  }, []);

  useEffect(() => {
    if (!playing || !chunk) return;
    let live = true;
    let submitted = false;
    function fail() {
      if (!live) return;
      ready.current = null;
      setError("Check your device’s text-to-speech voice, then tap Play.");
      setPlaying(false);
    }
    // Android queues speech during engine initialization, even across stop().
    // Wait for initialization before submitting the single current utterance.
    const timeout = setTimeout(fail, 12000);
    ready.current ??= Speech.getAvailableVoicesAsync();
    void ready.current.then((voices) => {
      if (!live) return;
      if (!voices.length) return fail();
      submitted = true;
      Speech.speak(chunk.text, {
        rate,
        onStart: () => {
          if (!live) return;
          clearTimeout(timeout);
          setStarted(true);
        },
        onDone: () => {
          if (!live) return;
          live = false;
          setStarted(false);
          if (index + 1 < plan.chunks.length) setCursor(index + 1);
          else {
            setPlaying(false);
            setCursor(plan.chunks.length);
          }
        },
        onStopped: () => { if (live) setPlaying(false); },
        onError: fail,
      });
    }).catch(fail);
    return () => {
      clearTimeout(timeout);
      const interrupt = live && submitted;
      live = false;
      if (interrupt) void Speech.stop().catch(() => {});
    };
  }, [chunk, index, plan, playing, rate]);

  useEffect(() => {
    if (!chunk || error) {
      send({ type: "tts-stop" });
    } else if (follow && (started || !playing)) {
      const { page, markdownSection, spineIndex, start, end } = chunk;
      send({ type: "tts-follow", page, markdownSection, spineIndex, start, end });
    }
  }, [chunk, started, playing, follow, send, error]);

  useEffect(() => {
    if (follow) return () => send({ type: "tts-stop" });
  }, [follow, send]);

  const empty = slices.length > 0 && !plan.chunks.length;
  function step(sentences: number) {
    const next = Math.max(0, Math.min(plan.chunks.length - 1, index + sentences));
    if (next === index) return;
    setStarted(false);
    setCursor(next);
  }
  function explain() {
    if (!chunk) return;
    setPlaying(false);
    const { page, markdownSection, spineIndex, start, end } = chunk;
    send({ type: "tts-explain", page, markdownSection, spineIndex, start, end });
  }
  return (
    <TTSPlayerBar
      place={place}
      bookmarked={bookmarked}
      state={{
        speaking: started && playing,
        playing: playing && !empty,
        elapsedSeconds: elapsedPlanSeconds(plan.chunks, index, rate),
        totalSeconds: totalPlanSeconds(plan.chunks, rate),
        rate,
        caption: !slices.length ? "Preparing text…" : !chunk ? "Finished" : follow ? undefined : chunk.text,
        error: empty ? "No readable text in this book." : error,
      }}
      onPlayPause={() => {
        if (empty) return;
        if (!chunk) setCursor(0);
        setStarted(false);
        setError(null);
        setPlaying(!playing);
      }}
      onCycleSpeed={() => { setStarted(false); onRate(nextSpeedPreset(rate)); }}
      onBack={() => step(-1)}
      onForward={() => step(1)}
      onExplain={chunk ? explain : undefined}
      onClose={onClose}
    />
  );
}
