import { useEffect, useState } from "react";
import { StyleSheet, Text, View } from "react-native";
import { connectedTo, sameNote } from "../../shared/noteText";
import type { EarlierNote } from "../../shared/relatedNotes";
import { PaperField, typeRamp } from "../Paper";
import { PaperSheet } from "../PaperSheet";
import { useTheme } from "../ThemeContext";
import { OwnNote } from "./OwnNote";

/** The other notes by book, newest first. Other books come before this one, since connecting is for them. */
export function connectable(notes: readonly EarlierNote[], note: { id: string; book: string }, query: string): { title: string; notes: EarlierNote[] }[] {
  const wanted = query.trim().toLowerCase();
  const books = new Map<string, EarlierNote[]>();
  for (const other of notes) {
    if (other.word || sameNote(other, note)) continue;
    if (wanted && ![other.body, other.question, other.quote, other.bookTitle].some((text) => text?.toLowerCase().includes(wanted))) continue;
    books.set(other.book, [...books.get(other.book) ?? [], other]);
  }
  const newest = (a: EarlierNote, b: EarlierNote) => (a.updated < b.updated ? 1 : -1);
  return [...books.values()].map((list) => list.sort(newest))
    .sort(([a], [b]) => Number(a!.book === note.book) - Number(b!.book === note.book) || newest(a!, b!))
    .map((list) => ({ title: list[0]!.book === note.book ? "This book" : list[0]!.bookTitle, notes: list }));
}

/** Connects a note to others, in this book or any other. */
export function ConnectSheet({ id, book, everyNote, onToggle, onClose }: {
  id: string;
  /** The open book's fingerprint. */
  book: string;
  everyNote: () => Promise<EarlierNote[]>;
  /** False when the connection could not be changed from this book. */
  onToggle: (other: EarlierNote) => boolean;
  onClose: () => void;
}) {
  const { palette } = useTheme();
  const [notes, setNotes] = useState<EarlierNote[] | null>(null);
  const [query, setQuery] = useState("");
  const [problem, setProblem] = useState("");
  const [changes, setChanges] = useState(0);
  useEffect(() => {
    let live = true;
    void everyNote().then((found) => live && setNotes(found)).catch(() => live && setNotes([]));
    return () => { live = false; };
  }, [everyNote, changes]);

  const mine = notes?.find((note) => note.id === id && note.book === book);
  const connected = mine && notes ? connectedTo(mine, notes) : [];
  const others = notes?.some((note) => !note.word && note !== mine);
  const books = connectable(notes ?? [], { id, book }, query);

  function toggle(other: EarlierNote) {
    const changed = onToggle(other);
    setProblem(changed ? "" : `Open “${other.bookTitle}” to disconnect this one.`);
    if (changed) setChanges(changes + 1);
  }

  return (
    <PaperSheet name="connect" title="Connect" visible onClose={onClose}>
      {mine ? <OwnNote note={mine} lines={3} /> : null}
      {others ? <PaperField testID="connect-search" accessibilityLabel="Find a note" placeholder="Find a note" value={query} onChangeText={setQuery} /> : null}
      {problem ? <Text testID="connect-problem" accessibilityLiveRegion="polite" style={[typeRamp.body, { color: palette.ink }]}>{problem}</Text> : null}
      {books.map(({ title, notes: list }) => (
        <View key={list[0]!.book} style={styles.book}>
          <Text accessibilityRole="header" numberOfLines={1} style={[typeRamp.meta, { color: palette.muted }]}>{title}</Text>
          {list.map((other) => {
            const selected = connected.some((item) => sameNote(item, other));
            return (
              <OwnNote key={other.id} testID="connect-note" note={other} lines={3} selected={selected}
                detail={selected ? "Connected. Tap to disconnect." : other.quote} onPress={() => toggle(other)} />
            );
          })}
        </View>
      ))}
      {notes && !books.length ? (
        <Text style={[typeRamp.body, { color: palette.muted }]}>{others ? "No note has those words." : "Your other notes will be listed here."}</Text>
      ) : null}
    </PaperSheet>
  );
}

const styles = StyleSheet.create({ book: { gap: 8 } });
