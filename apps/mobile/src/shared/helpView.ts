/** What the help beside a passage shows. The app decides, and the book viewer draws it in the line. */
import type { HelpPiece, HelpSize } from "./passageHelp";

export interface HelpButton {
  act: string;
  label: string;
  disabled?: boolean;
}

export interface HelpMenu {
  /** The passage's own highlight, 1 to 6. */
  color?: number;
  colors: { id: number; hex: string; name: string }[];
  rows: HelpButton[];
}

export type HelpBlock =
  /** An earlier note about the same thing. */
  | { kind: "mine"; id: string; text: string; reason: string; word?: string }
  | { kind: "think"; text: string }
  | { kind: "gloss"; word: string; meaning: string; here?: string; part?: string; said?: string; speaking?: boolean }
  | { kind: "piece"; quote: string; plain: string }
  /** The steps of an argument. They open under their own sentences when the page has room. */
  | { kind: "steps"; steps: HelpPiece[] }
  | { kind: "turn"; question?: string; text?: string; source?: string; beyond?: boolean; error?: string }
  | { kind: "ask" }
  | { kind: "write"; question: string; words: string }
  | { kind: "check"; items: HelpPiece[] }
  | { kind: "yours"; question?: string; body: string; word?: string }
  | { kind: "notice"; text: string }
  | { kind: "actions"; primary?: HelpButton; quiet: HelpButton[]; menu?: HelpMenu };

export interface HelpView {
  /** Changes when help opens on another passage. */
  id: string;
  /** An offer floats over the page. Anything the reader asked for opens the page. */
  offer: boolean;
  size: HelpSize;
  /** Whose words these are: the tutor's have a red edge, the reader's are yellow. */
  voice: "tutor" | "you";
  blocks: HelpBlock[];
}
