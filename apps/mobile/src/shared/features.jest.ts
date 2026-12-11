import { describe, expect, it } from "@jest/globals";
import { sniffBookFormat } from "../contract/bookIdentity";
import { bookFilename } from "../library/addBook";
import {
  buildAskMessages,
  buildGroundedContext,
  parseAnthropicResponse,
  parseOpenAIResponse,
} from "./aiPrompts";
import { exportAnnotationsMarkdown } from "./exportMarkdown";
import { renderMarkdownDocument } from "./markdown";
import {
  emptyHistory,
  findBookmarkAt,
  isGlobalMarkKey,
  isValidMarkKey,
  recordJump,
  removeMark,
  rotatePage,
  stepBack,
  stepForward,
  toggleBookmark,
  upsertMark,
} from "./marks";
import { clampFontScale, clampPdfZoom, DEFAULT_SETTINGS, parseSettings, serializeSettings } from "./settings";
import {
  buildTtsPlan,
  chunkIndexAtFraction,
  firstChunkForPage,
  formatDuration,
  nextSpeedPreset,
  skipBySeconds,
  totalPlanSeconds,
} from "./ttsPlanner";
import {
  exportWordsCsv,
  exportWordsMarkdown,
  filterAndSortWords,
  recordWordLookup,
  toggleWordLearned,
  undoWordLookup,
} from "./words";

describe("Markdown format sniffing and rendering", () => {
  it("detects .md and .markdown files and builds filenames cleanly", () => {
    const bytes = new TextEncoder().encode("# Notes\n\nHello world.");
    expect(sniffBookFormat(bytes, "journal.md")).toBe("markdown");
    expect(sniffBookFormat(bytes, "guide.markdown")).toBe("markdown");
    expect(sniffBookFormat(bytes, "plain.txt")).toBeNull();
    expect(bookFilename("guide.markdown", "file:///guide.markdown", "markdown")).toBe("guide.markdown");
    expect(bookFilename("notes", "file:///notes", "markdown")).toBe("notes.md");
  });

  it("renders headings, TOC, GFM tables, task lists, math, wikilinks, mermaid, and escapes XSS", () => {
    const md = [
      "---",
      "title: Ignored Frontmatter",
      "---",
      "# Opening Chapter",
      "",
      "A paragraph with **bold**, *italic*, `code`, $E=mc^2$, and [[Concept|Alias]].",
      "",
      "## Architecture",
      "",
      "| Col A | Col B |",
      "| --- | --- |",
      "| 1 | 2 |",
      "",
      "- [x] Done item",
      "- [ ] Open item",
      "",
      "```mermaid",
      "flowchart LR",
      "  A --> B",
      "```",
      "",
      "<script>alert(1)</script> [bad](javascript:alert(1))",
    ].join("\n");

    const rendered = renderMarkdownDocument(md);
    expect(rendered.toc.map((t) => [t.level, t.label])).toEqual([
      [1, "Opening Chapter"],
      [2, "Architecture"],
    ]);
    expect(rendered.html).toContain("<strong>bold</strong>");
    expect(rendered.html).toContain("<em>italic</em>");
    expect(rendered.html).toContain('<span class="md-math-inline">E=mc^2</span>');
    expect(rendered.html).toContain('<span class="md-wikilink">Alias</span>');
    expect(rendered.html).toContain("<table><thead><tr><th>Col A</th><th>Col B</th></tr></thead>");
    expect(rendered.html).toContain('type="checkbox" disabled checked');
    expect(rendered.html).toContain('class="md-mermaid" data-md-skip="true"');
    expect(rendered.html).not.toContain("<script>");
    expect(rendered.html).not.toContain("javascript:alert");
  });
});

describe("Bookmarks, vim marks, navigation history, and PDF rotations", () => {
  it("toggles bookmarks and finds them by page or CFI", () => {
    const first = toggleBookmark([], { id: "bm1", label: "Page 5", page: 5, created: "2026-01-01T00:00:00Z" });
    expect(first.added).toBe(true);
    expect(findBookmarkAt(first.bookmarks, { page: 5 })?.id).toBe("bm1");
    const second = toggleBookmark(first.bookmarks, { id: "bm2", label: "Page 5", page: 5, created: "2026-01-02T00:00:00Z" });
    expect(second.added).toBe(false);
    expect(second.bookmarks).toEqual([]);
  });

  it("distinguishes local a-z and global A-Z marks and upserts cleanly", () => {
    expect(isGlobalMarkKey("A")).toBe(true);
    expect(isGlobalMarkKey("a")).toBe(false);
    expect(isValidMarkKey("7")).toBe(true);
    expect(isValidMarkKey("!")).toBe(false);

    const marks = upsertMark([], {
      key: "a",
      isGlobal: false,
      bookId: "b1",
      page: 10,
      updated: "2026-01-01T00:00:00Z",
    });
    const replaced = upsertMark(marks, {
      key: "a",
      isGlobal: false,
      bookId: "b1",
      page: 22,
      updated: "2026-01-02T00:00:00Z",
    });
    expect(replaced).toHaveLength(1);
    expect(replaced[0]?.page).toBe(22);
    expect(removeMark(replaced, "a")).toEqual([]);
  });

  it("tracks Back/Forward reading history and wraps PDF page rotations", () => {
    let h = emptyHistory();
    h = recordJump(h, { format: "pdf", page: 1 });
    h = recordJump(h, { format: "pdf", page: 10 });
    const back1 = stepBack(h, { format: "pdf", page: 25 });
    expect(back1.target).toEqual({ format: "pdf", page: 10 });
    const fwd1 = stepForward(back1.history, { format: "pdf", page: 10 });
    expect(fwd1.target).toEqual({ format: "pdf", page: 25 });

    let rot = rotatePage(undefined, 3, 90);
    expect(rot).toEqual({ "3": 90 });
    rot = rotatePage(rot, 3, -90);
    expect(rot).toEqual({});
    rot = rotatePage(rot, 3, -90);
    expect(rot).toEqual({ "3": 270 });
  });
});

describe("Vocabulary store, undo, filtering, and Markdown/CSV export", () => {
  it("records lookups, undoes cleanly, toggles learned, and exports Markdown & CSV", () => {
    const occ1 = {
      id: "l_1",
      quote: "spleen",
      prefix: "driving off the ",
      suffix: " and regulating",
      page: 1,
      sentence: "It is a way I have of driving off the spleen.",
      date: "2026-01-01T00:00:00Z",
      extras: {},
    };
    const first = recordWordLookup([], {
      word: "Spleen",
      definition: "Bad temper; melancholy.",
      partOfSpeech: "noun",
      occurrence: occ1,
    });
    expect(first.words).toHaveLength(1);
    expect(first.entry.id).toBe("w_spleen");

    const undone = undoWordLookup(first.words, first.undo);
    expect(undone).toEqual([]);

    const learned = toggleWordLearned(first.words, "w_spleen");
    expect(filterAndSortWords(learned, { filter: "learned" })).toHaveLength(1);
    expect(filterAndSortWords(learned, { filter: "learning" })).toHaveLength(0);

    const md = exportWordsMarkdown([{ bookTitle: "Moby-Dick", word: learned[0]! }]);
    expect(md).toContain("## spleen *(noun)* ✓");
    expect(md).toContain("Bad temper; melancholy.");

    const csv = exportWordsCsv([{ bookTitle: "Moby-Dick, Vol. 1", word: learned[0]! }]);
    expect(csv).toContain('"Moby-Dick, Vol. 1"');
    expect(csv).toContain(",yes");
  });

  it("exports book highlights and standalone page/AI notes as Markdown", () => {
    const md = exportAnnotationsMarkdown(
      "Moby-Dick",
      [
        {
          id: "h1",
          color: 1,
          quote: "Call me Ishmael.",
          prefix: "",
          suffix: "",
          page: 1,
          rects: [],
          extras: {},
        },
      ],
      [
        {
          id: "h1",
          quote: "Call me Ishmael.",
          prefix: "",
          suffix: "",
          page: 1,
          ai: false,
          scope: "passage",
          body: "Opening hook.",
          extras: {},
        },
        {
          id: "n2",
          quote: "",
          prefix: "",
          suffix: "",
          page: 2,
          ai: true,
          provider: "Claude",
          scope: "book",
          body: "Theme of obsession.",
          extras: {},
        },
      ],
    );
    expect(md).toContain("# Moby-Dick");
    expect(md).toContain("> Call me Ishmael.");
    expect(md).toContain("Opening hook.");
    expect(md).toContain("## Page & AI Notes");
    expect(md).toContain("AI (Claude)");
  });
});

describe("TTS planner, AI grounded prompts, and settings", () => {
  it("plans sentences, skips ±15s, cycles speeds, and formats duration", () => {
    const chunks = buildTtsPlan([
      { page: 1, text: "First sentence here. Second sentence follows immediately!" },
      { page: 2, text: "Third sentence opens page two." },
    ]);
    expect(chunks).toHaveLength(3);
    expect(firstChunkForPage(chunks, 2)).toBe(2);
    expect(totalPlanSeconds(chunks, 1.0)).toBeGreaterThan(3);
    expect(skipBySeconds(chunks, 0, 15, 1.0)).toBe(2);
    expect(chunkIndexAtFraction(chunks, 0.5)).toBe(1);
    expect(nextSpeedPreset(1.0)).toBe(1.25);
    expect(nextSpeedPreset(2.0)).toBe(0.75);
    expect(formatDuration(125)).toBe("2:05");
  });

  it("assembles grounded full-book and long-book AI contexts and parses provider responses", () => {
    const shortCtx = buildGroundedContext({
      bookTitle: "Demo",
      slices: [{ label: "Page 1", page: 1, text: "Whales swim in oceans." }],
      currentPage: 1,
      question: "Where do whales swim?",
    });
    expect(shortCtx.contextNote).toContain("Full book");

    const bigSlices = Array.from({ length: 40 }, (_, i) => ({
      label: `Page ${i + 1}`,
      page: i + 1,
      text: i === 25 ? "Pequod sails with Captain Ahab. ".repeat(40) : "Filler text about maritime weather. ".repeat(40),
    }));
    const longCtx = buildGroundedContext({
      bookTitle: "Big Book",
      slices: bigSlices,
      currentPage: 1,
      question: "Who sails the Pequod?",
    });
    expect(longCtx.contextNote).toContain("Current section");
    expect(longCtx.contextText).toContain("Captain Ahab");

    const built = buildAskMessages({
      bookTitle: "Demo",
      contextText: shortCtx.contextText,
      question: "Explain",
      focusQuote: "Whales swim",
      locationLabel: "p. 1",
      history: [],
    });
    expect(built.messages[0]?.content).toContain("Whales swim");

    expect(parseOpenAIResponse({ choices: [{ message: { content: "Answer A" } }] })).toBe("Answer A");
    expect(parseAnthropicResponse({ content: [{ type: "text", text: "Answer B" }] })).toBe("Answer B");
  });

  it("parses and clamps settings cleanly", () => {
    const roundtrip = parseSettings(serializeSettings({ ...DEFAULT_SETTINGS, aiProvider: "anthropic", ttsRate: 1.5 }));
    expect(roundtrip.aiProvider).toBe("anthropic");
    expect(roundtrip.ttsRate).toBe(1.5);
    expect(clampFontScale(9)).toBe(2.0);
    expect(clampPdfZoom(0.1)).toBe(0.75);
  });
});
