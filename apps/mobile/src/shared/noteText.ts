/**
 * What a note says, taken apart: the question it answers, the reader's own words, and the notes it
 * is connected to. All three are plain Markdown in the note's body, so they survive the sidecar, the
 * vault and sync without a field of their own. Mirrors `NoteConnections.swift`; keep the two alike.
 */
import type { NoteRecord } from "../contract/types";
import { joinQuestion, splitQuestion } from "./passageHelp";
import { readable } from "./passageText";

/** A link from one of the reader's notes to another, in this book or any other. */
export interface NoteConnection {
  /** The start of the other note, so the link says something wherever Markdown is read. */
  label: string;
  /** The other note's book. */
  book: string;
  noteId: string;
  path: string;
}

export interface NoteText {
  question?: string;
  words: string;
  connections: NoteConnection[];
}

/** Enough of a note to connect to it, or to find what it is connected to. */
export interface NoteAddress {
  id: string;
  book: string;
}

export function sameNote(a: NoteAddress, b: NoteAddress): boolean {
  return a.id === b.id && a.book === b.book;
}

export function connectionTo(note: NoteAddress & { body: string; path: string }): NoteConnection {
  const words = readable(note.body);
  const letters = Array.from(words);
  const short = letters.length > 60 ? `${letters.slice(0, 60).join("").split(" ").filter(Boolean).slice(0, -1).join(" ")}…` : words;
  return { label: short.replace(/[[\]`]/g, ""), book: note.book, noteId: note.id, path: note.path };
}

/** Escapes what Swift's `URLQueryCodec` escapes, so both devices write the same link. */
function escape(value: string): string {
  return encodeURIComponent(value).replace(/[!'()*]/g, (mark) => `%${mark.charCodeAt(0).toString(16).toUpperCase()}`);
}

function unescape(value: string): string {
  try {
    return decodeURIComponent(value);
  } catch {
    return value;
  }
}

function lineOf({ label, book, noteId, path }: NoteConnection): string {
  return `↔ [${label}](reader://open?path=${escape(path)}&id=${escape(noteId)}&fp=${escape(book)})`;
}

function connectionIn(line: string): NoteConnection | null {
  const parts = /^↔ \[(.*)\]\(reader:\/\/open\/?\?(.*)\)$/.exec(line);
  if (!parts) return null;
  const fields = new Map(parts[2]!.split("#")[0]!.split("&").map((pair) => {
    const at = pair.indexOf("=");
    return [pair.slice(0, at), unescape(pair.slice(at + 1))];
  }));
  const [path, noteId, book] = [fields.get("path"), fields.get("id"), fields.get("fp")];
  return path && noteId && book ? { label: parts[1]!, book, noteId, path } : null;
}

export function readNote(body: string): NoteText {
  const lines = body.replace(/\r\n/g, "\n").split("\n");
  const connections: NoteConnection[] = [];
  while (lines.length) {
    const line = lines[lines.length - 1]!.trim();
    const connection = connectionIn(line);
    if (connection) connections.unshift(connection);
    else if (line) break;
    lines.pop();
  }
  const { question, body: words } = splitQuestion(connections.length ? lines.join("\n") : body);
  return { ...(question ? { question } : {}), words, connections };
}

export function writeNote({ question = "", words, connections }: NoteText): string {
  const said = joinQuestion(question, words);
  return [said, connections.map(lineOf).join("\n")].filter(Boolean).join("\n\n");
}

/** What the reader wrote, without the links to other notes. */
export function saidIn(body: string): string {
  const note = readNote(body);
  return note.connections.length ? joinQuestion(note.question ?? "", note.words) : body;
}

/** Other words with the same connections. */
export function saying(body: string, question: string, words: string): string {
  return writeNote({ question, words, connections: readNote(body).connections });
}

/** The same note connected to another one, or no longer connected to it. */
export function toggling(body: string, to: NoteConnection): string {
  const note = readNote(body);
  const rest = note.connections.filter((item) => item.noteId !== to.noteId || item.book !== to.book);
  return writeNote({ ...note, connections: rest.length < note.connections.length ? rest : [...rest, to] });
}

type Linked = NoteAddress & { connections?: readonly NoteConnection[] };

function links(from: Pick<Linked, "connections">, to: NoteAddress): boolean {
  return !!from.connections?.some((item) => item.noteId === to.id && item.book === to.book);
}

/** A connection is written in one of the two notes and counts for both. */
export function connectedTo<Note extends Linked>(note: Linked, notes: readonly Note[]): Note[] {
  return notes.filter((other) => !sameNote(other, note) && (links(note, other) || links(other, note)));
}

/**
 * The open book's notes after connecting one of them to another note, or disconnecting them.
 * Null when that link is written in another book, which has to be open to change it.
 */
export function reconnected(
  notes: readonly NoteRecord[], note: NoteAddress, other: Linked & { body: string; path: string }, now: string,
): NoteRecord[] | null {
  const mine = notes.find(({ id }) => id === note.id);
  if (!mine) return null;
  const elsewhere = links(other, note) && !links(readNote(mine.body), other);
  if (elsewhere && other.book !== note.book) return null;
  const [id, to] = elsewhere ? [other.id, { ...note, body: "", path: "" }] : [mine.id, other];
  return notes.map((item) => (item.id === id ? { ...item, body: toggling(item.body, connectionTo(to)), updated: now } : item));
}
