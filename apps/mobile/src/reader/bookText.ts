import { Directory, File, Paths } from "expo-file-system";
import type { TextSlice } from "../shared/passageText";

/** What an opened book leaves behind: its text, so search can read it closed, and its cover. */
function folder(name: "reader-text" | "reader-covers"): Directory {
  const root = new Directory(Paths.cache, name);
  if (!root.exists) root.create({ intermediates: true });
  return root;
}

// The bytes of a book never change under its hash. Raise the number when what is kept changes.
const textFile = (sha256: string) => new File(folder("reader-text"), `${sha256}.1.json`);
const coverFile = (sha256: string) => new File(folder("reader-covers"), `${sha256}.1.jpg`);

export async function saveBookText(sha256: string, slices: readonly TextSlice[]): Promise<void> {
  const file = textFile(sha256);
  if (!file.exists && slices.length) await file.write(JSON.stringify(slices));
}

/** Null when the book has not been opened on this phone, or its text was cleared to make room. */
export async function readBookText(sha256: string): Promise<TextSlice[] | null> {
  const file = textFile(sha256);
  if (!file.exists) return null;
  try {
    return JSON.parse(await file.text()) as TextSlice[];
  } catch {
    file.delete(); // Written only in part. Opening the book writes it again.
    return null;
  }
}

export function coverUri(sha256: string): string | undefined {
  const file = coverFile(sha256);
  return file.exists ? file.uri : undefined;
}

export async function saveCover(sha256: string, jpeg: string): Promise<void> {
  const file = coverFile(sha256);
  if (!file.exists) await file.write(jpeg, { encoding: "base64" });
}
