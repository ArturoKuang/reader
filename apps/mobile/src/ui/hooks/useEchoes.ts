import { useEffect, useRef, useState } from "react";
import type { TextSlice } from "../../highlight/locate";
import type { HostToViewer, ViewerHighlight } from "../../reader/bridge";
import { echoId, echoMarks } from "../../reader/viewerMarks";
import { echoSentences, findEchoes, type EchoSentence } from "../../shared/echoes";
import type { EarlierNote } from "../../shared/relatedNotes";

interface Shown {
  notes: ReadonlyMap<string, EarlierNote>;
  marks: ReadonlyMap<string, ViewerHighlight>;
}

const nothing: Shown = { notes: new Map(), marks: new Map() };
/** The book opens first, and a note being kept is saved first. */
const SETTLE_MS = 900;

/**
 * Marks where the reader's earlier notes come up again in the open book. Returns the note behind
 * a mark. `notes` is only watched for changes.
 */
export function useEchoes({ here, slices, notes, everyNote, hidden, send }: {
  here: string;
  slices: readonly TextSlice[];
  notes: unknown;
  everyNote: () => Promise<EarlierNote[]>;
  /** The reader is getting help or listening. */
  hidden: boolean;
  send: (message: HostToViewer) => void;
}): (markId: string) => EarlierNote | undefined {
  const [shown, setShown] = useState<Shown>(nothing);
  const drawn = useRef<{ slices: readonly TextSlice[]; marks: Shown["marks"]; sentences?: EchoSentence[] }>({ slices, marks: nothing.marks });

  useEffect(() => {
    if (!slices.length) return;
    let live = true;
    const pause = async () => {
      await new Promise((resolve) => setTimeout(resolve, 0));
      if (!live) throw new Error("Superseded");
    };
    async function look() {
      // The page is drawn from scratch when its text arrives.
      if (drawn.current.slices !== slices) drawn.current = { slices, marks: nothing.marks };
      const page = drawn.current;
      page.sentences ??= await echoSentences(slices, pause);
      const echoes = await findEchoes(page.sentences, await everyNote(), here, undefined, pause);
      if (!live) return;
      const marks = new Map(echoMarks(echoes).map((mark) => [mark.id, mark]));
      const same = (mark: ViewerHighlight, other?: ViewerHighlight) => JSON.stringify(mark) === JSON.stringify(other);
      for (const [id, mark] of page.marks) if (!same(mark, marks.get(id))) send({ type: "remove", id });
      const added = [...marks.values()].filter((mark) => !same(mark, page.marks.get(mark.id)));
      if (added.length) send({ type: "restore", highlights: added });
      page.marks = marks;
      setShown({ marks, notes: new Map(echoes.map(({ note }) => [echoId(note), note])) });
    }
    const wait = setTimeout(() => void look().catch(() => {}), SETTLE_MS);
    return () => {
      live = false;
      clearTimeout(wait);
    };
  }, [here, slices, notes, everyNote, send]);

  const hide = hidden && shown.marks.size > 0;
  useEffect(() => {
    if (!hide) return;
    send({ type: "hide-echoes", hidden: true });
    return () => send({ type: "hide-echoes", hidden: false });
  }, [hide, send]);

  return (markId) => shown.notes.get(markId);
}
