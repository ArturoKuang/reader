import type { HighlightRecord, NoteRecord } from "../contract/types";

const COLOR_NAMES: Record<number, string> = {
  1: "Yellow",
  2: "Green",
  3: "Blue",
  4: "Pink",
  5: "Purple",
  6: "Orange",
};

function locationText(item: { page?: number; section?: string }): string {
  if (typeof item.page === "number" && item.page > 0) return `p. ${item.page}`;
  if (item.section?.trim()) return item.section.trim();
  return "";
}

/**
 * Format a book's highlights and notes as clean Markdown for sharing/copying,
 * matching Reader macOS's AnnotationBrowser export.
 */
export function exportAnnotationsMarkdown(
  bookTitle: string,
  highlights: readonly HighlightRecord[],
  notes: readonly NoteRecord[],
): string {
  const notesById = new Map(notes.map((note) => [note.id, note]));
  const usedNotes = new Set<string>();
  const lines: string[] = [`# ${bookTitle}`, ""];

  for (const highlight of highlights) {
    const loc = locationText(highlight);
    const colorName = COLOR_NAMES[highlight.color] ?? "Highlight";
    const meta = [loc, colorName].filter(Boolean).join(" · ");
    if (meta) lines.push(`### ${meta}`);
    lines.push(`> ${highlight.quote.replace(/\n+/g, "\n> ")}`);
    const note = notesById.get(highlight.id);
    if (note?.body.trim()) {
      usedNotes.add(note.id);
      lines.push("");
      lines.push(note.body.trim());
    }
    lines.push("");
  }

  const standaloneNotes = notes.filter((note) => !usedNotes.has(note.id) && note.body.trim());
  if (standaloneNotes.length > 0) {
    lines.push("## Page & AI Notes", "");
    for (const note of standaloneNotes) {
      const loc = locationText(note);
      const badge = note.ai ? (note.provider ? `AI (${note.provider})` : "AI") : "Note";
      const header = [loc, badge].filter(Boolean).join(" · ");
      if (header) lines.push(`### ${header}`);
      if (note.quote.trim()) {
        lines.push(`> ${note.quote.trim().replace(/\n+/g, "\n> ")}`);
        lines.push("");
      }
      lines.push(note.body.trim());
      lines.push("");
    }
  }

  return lines.join("\n").trim() + "\n";
}
