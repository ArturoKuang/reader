/**
 * Help with one passage, from the first offer to the reader's own note. Mirrors
 * `PassageHelpModel.swift`. It asks the tutor only after the reader does. The book viewer draws
 * what `view()` describes and reports every press back to `act`.
 */
import type { HelpBlock, HelpButton, HelpView } from "../shared/helpView";
import {
  anotherWay, FOLLOW_UP_LIMIT, followUp, helpAnswer, helpPieces, helpQuestion, helpSize, surroundings, wordQuestion,
  type HelpAnswer, type HelpPiece, type HelpSize,
} from "../shared/passageHelp";
import { readable } from "../shared/passageText";
import { placeOf, type EarlierNote, type RelatedNote } from "../shared/relatedNotes";
import type { TutorTurn } from "./studioTutor";

export interface HelpPassage {
  /** The viewer's name for this selection. */
  id: string;
  quote: string;
  before: string;
  after: string;
  /** The sentence a word is in. */
  sentence: string;
  /** Nothing more of the paragraph is left to select. */
  whole?: boolean;
  /** The reader has already asked for help, so there is nothing to offer. */
  ask?: boolean;
  rects: number[][];
  page?: number;
  cfi?: string;
  section?: string;
  /** Where Read Aloud can start. */
  offset?: number;
  spineIndex?: number;
  markdownSection?: number;
}

export interface Gloss {
  meaning: string;
  /** What the word means in this sentence. */
  here: string;
  part?: string;
  said?: string;
}

interface Turn {
  /** Absent for "Another way", which the reader did not type. */
  question?: string;
  answer?: HelpAnswer;
  error?: string;
}

/** What is already saved on this passage. */
export interface SavedPassage {
  highlight?: { id: string; color: number };
  note?: { id: string; question: string; body: string };
  word?: { id: string; text: string; meaning: string };
}

export interface HelpHost {
  /** The open book's fingerprint. */
  book: string;
  /** Draws the card, or takes it down. `saved` names the highlight or note it opens on. */
  show(view: HelpView | null, saved?: string): void;
  /** The reader's own earlier writing about this. */
  related(passage: HelpPassage, except?: string): Promise<RelatedNote[]>;
  dictionary(term: string): Promise<Omit<Gloss, "here">>;
  /** A word kept earlier with what it meant in this same sentence. */
  keptWord(term: string, sentence: string): Gloss | null;
  hasTutor(): Promise<boolean>;
  ask(passage: { quote: string; context: string; word?: string; page?: number; section?: string }, question: string, last: TutorTurn | undefined, signal: AbortSignal): Promise<string>;
  /** What the reader has already saved on exactly these words. */
  saved(passage: HelpPassage): SavedPassage;
  keepWord(passage: HelpPassage, term: string, gloss: Gloss): void;
  /** Saves the reader's words, in their earlier note if there is one, and returns the note's id. */
  keepNote(passage: HelpPassage, saved: SavedPassage, question: string, words: string): string;
  /** The words were kept without the reader pressing Keep. */
  keptUnfinished(): void;
  deleteNote(id: string): void;
  removeWord(id: string): void;
  /** The reader's other notes that this one is connected to. */
  connected(id: string): Promise<EarlierNote[]>;
  /** Lets the reader choose which notes to connect. Call `connectionsChanged` after each choice. */
  connect(id: string): void;
  /** Null takes the highlight off. */
  highlight(passage: HelpPassage, saved: SavedPassage, color: number | null): void;
  peek(note: EarlierNote): void;
  /** The viewer copies the passage itself. When it was not allowed to, this offers another way. */
  copied(text: string, done: boolean): void;
  share(text: string): void;
  listen(passage: HelpPassage): void;
  speak(word: string, changed: (speaking: boolean) => void): void;
  hush(): void;
  openSettings(): void;
  opened(): void;
  closed(): void;
  /** Lights the new note's words for a moment. */
  glow(id: string): void;
  colors: { id: number; hex: string; name: string }[];
}

type Phase = "offer" | "thinking" | "answer" | "writing" | "note";

const offers = { word: "What it means here", sentence: "Say it plainly", argument: "Show the steps" };
const thoughts = { word: "Looking at how it’s used", sentence: "Taking the sentence apart", argument: "Following the argument" };

export class PassageHelp {
  private passage: HelpPassage | null = null;
  private size: HelpSize = "word";
  private phase: Phase = "offer";
  private beforeWriting: Phase = "answer";
  private saved: SavedPassage = {};
  private related: RelatedNote[] = [];
  private linked: EarlierNote[] = [];
  private gloss: Gloss | null = null;
  private pieces: HelpPiece[] = [];
  private turns: Turn[] = [];
  private failure: string | null = null;
  private tutor = true;
  private asking = false;
  private comparing = false;
  private speaking = false;
  private question = "";
  private words = "";
  private request: AbortController | null = null;
  /** Explanations already fetched while this book is open. */
  private readonly ready = new Map<string, HelpPiece[]>();

  private host!: HelpHost;

  constructor(private readonly changed: (open: boolean) => void = () => {}) {}

  /** Call before anything else, and again whenever what it does has changed. */
  connect(host: HelpHost): void {
    this.host = host;
  }

  get open(): boolean {
    return this.passage !== null;
  }

  get term(): string {
    return readable(this.passage?.quote ?? "").replace(/^[^\p{L}\p{N}]+|[^\p{L}\p{N}]+$/gu, "");
  }

  // MARK: - Opening and closing

  /** A new selection. It gets an offer and nothing else until the reader takes it. */
  select(passage: HelpPassage): void {
    this.begin(passage, this.host.saved(passage));
    if (passage.ask) return void this.start();
    this.draw();
    this.findRelated(passage);
  }

  /** The reader tapped something they saved. Their note comes first, a plain highlight gets the offer. */
  openSaved(passage: HelpPassage, id: string, saved: SavedPassage): void {
    this.begin(passage, saved);
    if (saved.note || saved.word) this.phase = "note";
    this.host.show(this.view(), id);
    if (this.phase === "offer") this.findRelated(passage, id);
    else this.connectionsChanged();
  }

  /** Shows the notes this one is connected to now. */
  connectionsChanged(): void {
    const { passage, saved: { note } } = this;
    if (!passage || !note) return;
    void this.host.connected(note.id).then((linked) => {
      if (this.passage !== passage) return;
      this.linked = linked;
      if (this.phase === "note") this.draw();
    }).catch(() => {});
  }

  close(): void {
    if (!this.passage) return;
    this.leave();
    this.host.show(null);
  }

  /** Android's Back goes one step at a time. False when help was not open. */
  back(): boolean {
    if (!this.passage) return false;
    if (this.asking) {
      this.asking = false;
      this.draw();
    } else if (this.phase === "writing" && this.beforeWriting !== "note") {
      this.stopWriting();
    } else {
      this.close();
    }
    return true;
  }

  /** Writes unfinished words down now, since the app may not come back. Help stays open. */
  saveUnfinished(): boolean {
    const { passage } = this;
    if (!passage || !this.unsaved) return false;
    const id = this.host.keepNote(passage, this.saved, this.question, this.words);
    this.saved = { ...this.saved, word: undefined, note: { id, question: this.question.trim(), body: this.words.trim() } };
    return true;
  }

  private begin(passage: HelpPassage, saved: SavedPassage): void {
    this.leave();
    this.passage = passage;
    this.size = helpSize(readable(passage.quote));
    this.saved = saved;
    this.phase = "offer";
    this.related = [];
    this.linked = [];
    this.gloss = null;
    this.pieces = [];
    this.turns = [];
    this.failure = null;
    this.tutor = true;
    this.asking = this.comparing = this.speaking = false;
    this.question = this.words = "";
    this.changed(true);
    this.host.opened();
  }

  /** However help is left, words the reader typed are kept. */
  private leave(): void {
    this.request?.abort();
    this.request = null;
    if (!this.passage) return;
    if (this.saveUnfinished()) this.host.keptUnfinished();
    this.passage = null;
    this.changed(false);
    this.host.closed();
  }

  private get unsaved(): boolean {
    const words = this.words.trim();
    if (!words) return false;
    const { note } = this.saved;
    return !note || words !== note.body.trim() || this.question.trim() !== note.question.trim();
  }

  private findRelated(passage: HelpPassage, except?: string): void {
    void this.host.related(passage, except).then((found) => {
      if (this.passage !== passage || !found.length) return;
      this.related = found;
      if (this.phase === "offer") this.draw();
    }).catch(() => {});
  }

  private draw(): void {
    if (this.passage) this.host.show(this.view());
  }

  // MARK: - What the reader presses

  /** `id` is the view the press came from. One from a card already replaced is ignored. */
  act(id: string, act: string, value = ""): void {
    const { passage } = this;
    if (!passage || passage.id !== id) return;
    switch (act) {
      case "close":
        // The viewer has already taken the card down.
        return this.leave();
      case "start":
      case "retry":
        return void this.start();
      case "write":
        return this.write();
      case "back":
        return this.stopWriting();
      case "keep":
        return this.keep();
      case "compare":
        this.comparing = true;
        return this.draw();
      case "another":
        return void this.ask(undefined, anotherWay);
      case "ask":
        this.asking = true;
        return this.draw();
      case "send":
        return this.send(value);
      case "keep-word":
        if (!this.gloss) return;
        this.host.keepWord(passage, this.term, this.gloss);
        return this.close();
      case "say":
        if (this.speaking) return this.host.hush();
        return this.host.speak(this.term, (speaking) => {
          if (this.passage !== passage) return;
          this.speaking = speaking;
          this.draw();
        });
      case "peek": {
        const found = [...this.linked, ...this.related.map((item) => item.note)].find((note) => note.id === value);
        if (found) this.host.peek(found);
        return;
      }
      case "color": {
        const color = Number(value);
        this.close();
        const { saved } = this;
        if (color !== saved.highlight?.color) this.host.highlight(passage, saved, color);
        // The same color again takes it off, unless a note would go with it.
        else if (!saved.note) this.host.highlight(passage, saved, null);
        return;
      }
      case "unhighlight":
        this.close();
        return this.host.highlight(passage, this.saved, null);
      case "copy":
        this.close();
        return this.host.copied(readable(passage.quote), value === "copied");
      case "share":
        this.close();
        return this.host.share(readable(passage.quote));
      case "listen":
        this.close();
        return this.host.listen(passage);
      case "edit":
        return this.write();
      case "connect":
        if (this.saved.note) this.host.connect(this.saved.note.id);
        return;
      case "delete": {
        const { note, word } = this.saved;
        this.close();
        if (note) this.host.deleteNote(note.id);
        else if (word) this.host.removeWord(word.id);
        return;
      }
      case "explain":
        this.phase = "offer";
        return void this.start();
      case "settings":
        this.close();
        return this.host.openSettings();
    }
  }

  draft(id: string, question: string, words: string): void {
    if (this.passage?.id !== id || this.phase !== "writing") return;
    const blank = !this.words.trim();
    this.question = question;
    this.words = words;
    // Only the buttons under the field depend on this.
    if (blank !== !words.trim()) this.draw();
  }

  // MARK: - Explaining

  private async start(): Promise<void> {
    const { passage, size } = this;
    if (!passage) return;
    this.failure = null;
    if (size === "word") return this.startWord(passage);
    const key = `${size} ${readable(passage.quote)}`;
    const known = this.ready.get(key);
    if (known) {
      this.pieces = known;
      this.phase = "answer";
      return this.draw();
    }
    this.phase = "thinking";
    this.draw();
    if (!(await this.connected(passage))) return;
    await this.run(passage, helpQuestion(size), undefined, (reply) => {
      this.pieces = helpPieces(reply);
      this.ready.set(key, this.pieces);
    }, (problem) => {
      this.failure = problem;
    });
  }

  /** The dictionary answers first. The tutor then says what the word means in this sentence. */
  private async startWord(passage: HelpPassage): Promise<void> {
    const { term } = this;
    const kept = this.host.keptWord(term, passage.sentence);
    if (kept) {
      this.gloss = kept;
      this.phase = "answer";
      return this.draw();
    }
    this.phase = "thinking";
    this.draw();
    const [, connected] = await Promise.all([
      this.gloss ? null : this.host.dictionary(term).catch(() => ({ meaning: "" })).then((entry) => {
        if (this.passage !== passage) return;
        this.gloss = { ...entry, here: this.gloss?.here ?? "" };
        if (entry.meaning) this.draw();
      }),
      this.connected(passage).then(async (connected) => {
        if (!connected) return false;
        await this.run(passage, wordQuestion(term), undefined, (reply) => {
          const { text } = helpAnswer(reply);
          this.gloss = { ...(this.gloss ?? { meaning: "" }), here: text };
        }, (problem) => {
          this.failure = problem;
        });
        return true;
      }),
    ]);
    if (this.passage !== passage || connected) return;
    this.phase = "answer";
    this.draw();
  }

  /** Without a tutor the reader can still write, and look words up. */
  private async connected(passage: HelpPassage): Promise<boolean> {
    const tutor = await this.host.hasTutor().catch(() => false);
    if (this.passage !== passage) return false;
    this.tutor = tutor;
    if (!tutor && this.size !== "word") {
      this.phase = "answer";
      this.draw();
    }
    return tutor;
  }

  private send(typed: string): void {
    const asked = typed.trim().slice(0, FOLLOW_UP_LIMIT);
    if (!asked || this.waiting) return;
    this.asking = false;
    void this.ask(asked, followUp(asked));
  }

  private async ask(question: string | undefined, prompt: string): Promise<void> {
    const { passage } = this;
    if (!passage || this.waiting) return;
    const last = this.lastExchange;
    const turn: Turn = { question };
    this.turns.push(turn);
    this.draw();
    await this.run(passage, prompt, last, (reply) => {
      turn.answer = helpAnswer(reply);
    }, (problem) => {
      turn.error = problem;
    });
  }

  private async run(
    passage: HelpPassage, question: string, last: TutorTurn | undefined, done: (reply: string) => void, failed: (problem: string) => void,
  ): Promise<void> {
    const request = new AbortController();
    this.request?.abort();
    this.request = request;
    const { size, term } = this;
    try {
      const reply = await this.host.ask({
        quote: readable(passage.quote),
        context: surroundings(passage.before, passage.quote, passage.after),
        ...(size === "word" ? { word: term } : {}),
        page: passage.page,
        section: passage.section,
      }, question, last, request.signal);
      if (request.signal.aborted) return;
      done(reply);
    } catch (cause) {
      if (request.signal.aborted) return;
      failed(cause instanceof Error ? cause.message : "The tutor could not answer.");
    }
    if (this.request === request) this.request = null;
    if (this.phase === "thinking") this.phase = "answer";
    this.draw();
  }

  private get waiting(): boolean {
    const last = this.turns[this.turns.length - 1];
    return !!last && !last.answer && last.error === undefined;
  }

  /** The studio remembers one exchange, so it is told the latest. */
  private get lastExchange(): TutorTurn | undefined {
    const said = this.turns.filter((turn) => turn.answer).pop();
    if (said) return { question: said.question ?? "Explain it another way.", answer: said.answer!.text };
    const answer = this.size === "word"
      ? [this.gloss?.meaning, this.gloss?.here].filter(Boolean).join(" ")
      : this.pieces.map((piece) => `> ${piece.quote}\n${piece.plain}`).join("\n\n");
    if (!answer) return undefined;
    return { question: this.size === "word" ? wordQuestion(this.term) : helpQuestion(this.size), answer };
  }

  // MARK: - The reader's own words

  private write(): void {
    const { note } = this.saved;
    if (note && !this.words.trim()) {
      this.question = note.question;
      this.words = note.body;
    } else if (!this.question) {
      // The last thing the reader asked, never a question of ours.
      this.question = this.turns.filter((turn) => turn.question).pop()?.question ?? "";
    }
    this.asking = false;
    this.comparing = false;
    if (this.phase !== "writing") this.beforeWriting = this.phase === "thinking" ? "answer" : this.phase;
    this.phase = "writing";
    this.draw();
  }

  private stopWriting(): void {
    this.comparing = false;
    if (this.beforeWriting === "note") this.question = this.words = "";
    this.phase = this.beforeWriting;
    this.draw();
  }

  private keep(): void {
    const { passage } = this;
    if (!passage || !this.words.trim()) return;
    const id = this.host.keepNote(passage, this.saved, this.question, this.words);
    this.words = "";
    this.close();
    this.host.glow(id);
  }

  // MARK: - What the card shows

  view(): HelpView {
    const mine = this.phase === "writing" || this.phase === "note";
    return {
      id: this.passage?.id ?? "",
      offer: this.phase === "offer",
      size: this.size,
      voice: mine ? "you" : "tutor",
      blocks: this.blocks(),
    };
  }

  private blocks(): HelpBlock[] {
    switch (this.phase) {
      case "offer":
        return [
          ...this.related.slice(0, 1).map(({ note, reason }) => this.mine(note, `${reason} · ${placeOf(note, this.host.book)}`)),
          {
            kind: "actions",
            primary: { act: "start", label: offers[this.size] },
            quiet: [{ act: "write", label: "Note" }],
            menu: this.menu(),
          },
        ];
      case "thinking":
        return [...this.glossBlocks(), { kind: "think", text: thoughts[this.size] }];
      case "answer":
        return this.answer();
      case "writing":
        return this.writing();
      case "note":
        return this.note();
    }
  }

  private mine({ id, body, question, word }: EarlierNote, reason: string): HelpBlock {
    return { kind: "mine", id, text: body || question || "", reason, ...(word ? { word } : {}) };
  }

  private menu(): NonNullable<Extract<HelpBlock, { kind: "actions" }>["menu"]> {
    const { passage, saved } = this;
    const rows: (HelpButton | false)[] = [
      this.phase === "note" && { act: "explain", label: offers[this.size] },
      this.phase === "offer" && !passage?.whole && { act: "paragraph", label: "Select the whole paragraph" },
      this.phase === "offer" && { act: "write", label: "Write a note" },
      passage?.offset !== undefined && { act: "listen", label: "Listen from here" },
      { act: "copy", label: "Copy" },
      { act: "share", label: "Share" },
      !!saved.highlight && { act: "unhighlight", label: "Remove highlight" },
    ];
    return { color: saved.highlight?.color, colors: this.host.colors, rows: rows.filter((row) => row !== false) };
  }

  private glossBlocks(): HelpBlock[] {
    const { gloss } = this;
    if (!gloss || (!gloss.meaning && !gloss.here)) return [];
    return [{
      kind: "gloss", word: this.term, meaning: gloss.meaning, speaking: this.speaking,
      ...(gloss.here ? { here: gloss.here } : {}), ...(gloss.part ? { part: gloss.part } : {}), ...(gloss.said ? { said: gloss.said } : {}),
    }];
  }

  private answer(): HelpBlock[] {
    const { size, tutor, waiting } = this;
    const blocks: HelpBlock[] = size === "word" ? this.glossBlocks()
      : size === "argument" && this.pieces.length ? [{ kind: "steps", steps: this.pieces }]
        : this.pieces.map((piece): HelpBlock => ({ kind: "piece", ...piece }));
    const known = blocks.length > 0;
    if (this.failure) blocks.push({ kind: "notice", text: this.failure });
    else if (!tutor && size !== "word") blocks.push({ kind: "notice", text: "Your Mac Studio tutor explains sentences and arguments. Connect it in Settings. You can still write a note." });
    else if (!known) blocks.push({ kind: "notice", text: size === "word" ? `No meaning found for “${this.term}”.` : "The tutor had nothing to say about this." });
    for (const { question, answer, error } of this.turns) {
      blocks.push({
        kind: "turn", ...(question ? { question } : {}), ...(error === undefined ? {} : { error }),
        ...(answer ? { text: answer.text, beyond: answer.beyond, ...(answer.source ? { source: answer.source } : {}) } : {}),
      });
    }
    if (this.asking) blocks.push({ kind: "ask" });
    const quiet: (HelpButton | false)[] = [
      this.failure !== null && { act: "retry", label: "Try again" },
      !tutor && { act: "settings", label: "Settings" },
      size === "sentence" && this.pieces.length > 0 && !this.turns.some((turn) => !turn.question) && { act: "another", label: "Another way", disabled: waiting },
      tutor && known && !this.asking && { act: "ask", label: "Ask", disabled: waiting },
    ];
    const primary = size !== "word" ? { act: "write", label: "In my words", disabled: waiting }
      : known ? { act: "keep-word", label: "Keep meaning", disabled: waiting } : undefined;
    blocks.push({ kind: "actions", ...(primary ? { primary } : {}), quiet: quiet.filter((button) => button !== false) });
    return blocks;
  }

  private writing(): HelpBlock[] {
    const blank = !this.words.trim();
    const quiet: HelpButton[] = [{ act: "back", label: this.beforeWriting === "note" ? "Cancel" : "Back" }];
    // The passage's own points, already fetched. Comparing them is up to the reader.
    if (this.pieces.length) quiet.unshift({ act: "compare", label: "Compare", disabled: blank || this.comparing });
    return [
      { kind: "write", question: this.question, words: this.words },
      ...(this.comparing ? [{ kind: "check", items: this.pieces } as const] : []),
      { kind: "actions", primary: { act: "keep", label: "Keep", disabled: blank }, quiet },
    ];
  }

  private note(): HelpBlock[] {
    const { note, word } = this.saved;
    if (word) {
      return [
        { kind: "yours", word: word.text, body: word.meaning },
        { kind: "actions", quiet: [{ act: "delete", label: "Remove" }], menu: this.menu() },
      ];
    }
    return [
      { kind: "yours", body: note?.body ?? "", ...(note?.question ? { question: note.question } : {}) },
      ...this.linked.map((other) => this.mine(other, `Connected · ${placeOf(other, this.host.book)}`)),
      { kind: "actions", quiet: [{ act: "edit", label: "Edit" }, { act: "connect", label: "Connect" }, { act: "delete", label: "Delete" }], menu: this.menu() },
    ];
  }
}
