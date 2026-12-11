/**
 * Offline Markdown document AST, mirroring `Packages/ReaderCore/Sources/ReaderCore/MarkdownModel.swift`.
 * Keeping section splitting, slugging, and `mdloc(...)` anchors identical ensures highlights and
 * reading positions interoperate cleanly between Mac and mobile.
 */

export interface MarkdownFrontMatterField {
  key: string;
  value: string;
  items: string[];
}

export interface MarkdownFrontMatter {
  rawYAML: string;
  fields: MarkdownFrontMatterField[];
  title?: string;
  tags: string[];
}

export interface MarkdownHeading {
  id: string;
  level: number;
  title: string;
  sourceLine: number;
  sectionIndex: number;
}

export interface MarkdownWikiLink {
  target: string;
  heading?: string;
  alias?: string;
  isEmbed: boolean;
}

export function wikiLinkDisplayText(link: MarkdownWikiLink): string {
  if (link.alias && link.alias.length > 0) return link.alias;
  if (!link.heading) return link.target;
  return link.target.length === 0 ? link.heading : `${link.target} > ${link.heading}`;
}

export type MarkdownInline =
  | { kind: "text"; value: string }
  | { kind: "emphasis"; children: MarkdownInline[] }
  | { kind: "strong"; children: MarkdownInline[] }
  | { kind: "strikethrough"; children: MarkdownInline[] }
  | { kind: "code"; value: string }
  | { kind: "link"; children: MarkdownInline[]; url: string; title?: string }
  | { kind: "image"; alt: string; url: string; title?: string }
  | { kind: "wikilink"; link: MarkdownWikiLink }
  | { kind: "math"; tex: string; display: boolean }
  | { kind: "footnoteReference"; id: string }
  | { kind: "softBreak" }
  | { kind: "lineBreak" };

export type MarkdownColumnAlignment = "none" | "left" | "center" | "right";
export type MarkdownCalloutFold = "fixed" | "collapsed" | "expanded";

export interface MarkdownListItem {
  /** Undefined for an ordinary item; true or false for a task item. */
  task?: boolean;
  blocks: MarkdownBlock[];
}

export type MarkdownBlock =
  | { kind: "heading"; level: number; id: string; content: MarkdownInline[] }
  | { kind: "paragraph"; content: MarkdownInline[] }
  | { kind: "blockquote"; blocks: MarkdownBlock[] }
  | { kind: "callout"; calloutType: string; title: MarkdownInline[]; fold: MarkdownCalloutFold; blocks: MarkdownBlock[] }
  | { kind: "list"; ordered: boolean; start: number; tight: boolean; items: MarkdownListItem[] }
  | { kind: "table"; alignments: MarkdownColumnAlignment[]; header: MarkdownInline[][]; rows: MarkdownInline[][][] }
  | { kind: "code"; language?: string; text: string }
  | { kind: "math"; tex: string }
  | { kind: "thematicBreak" };

export interface MarkdownSection {
  index: number;
  anchorID: string;
  title: string;
  level: number;
  blocks: MarkdownBlock[];
  plainText: string;
}

export interface MarkdownDocumentModel {
  title: string;
  frontMatter?: MarkdownFrontMatter;
  headings: MarkdownHeading[];
  sections: MarkdownSection[];
  footnotes: Record<string, MarkdownBlock[]>;
  wikilinks: MarkdownWikiLink[];
}

export function escapeHtml(value: string): string {
  return value
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;")
    .replace(/'/g, "&#39;");
}
