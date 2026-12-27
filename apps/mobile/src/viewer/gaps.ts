/// <reference lib="dom" />
/** Opens the page after a line. The words above keep their place and every line keeps its breaks. */
import { blockOf, frameOf, type Flow } from "./flow";

export interface Gap {
  /** Window coordinate where the opening starts. */
  top(): number;
  set(height: number): void;
  remove(): void;
}

const cutStyle = "[data-reader-cut]::after{content:'';display:block;clear:both}";

/**
 * A float as wide as the column does not fit beside words, so it drops below the line it is
 * anchored to and pushes the next lines down. Nothing forces a break, so the text wraps
 * exactly as it did. Works the same in Chromium and WebKit, and inside EPUB columns.
 */
export function openProse(flow: Flow, index: number, last = true): Gap | null {
  const place = flow.after(index);
  const parent = place?.node.parentElement;
  const block = parent && blockOf(parent);
  if (!place || !parent || !block) return null;
  const { document } = flow;
  const view = document.defaultView!;
  // Table cells and flexible boxes are too narrow, or lay their children out side by side.
  for (let at: Element | null = block; at && at !== flow.root.parentElement; at = at.parentElement) {
    if (/table|flex|grid/.test(view.getComputedStyle(at).display)) return null;
  }
  if (view.getComputedStyle(block).writingMode !== "horizontal-tb") return null;

  if (!document.getElementById("reader-cut-style")) {
    const style = document.createElement("style");
    style.id = "reader-cut-style";
    style.textContent = cutStyle;
    (document.head ?? document.documentElement).append(style);
  }
  const gap = document.createElement("reader-gap");
  gap.setAttribute("aria-hidden", "true");
  gap.dataset.mdExclude = "true";
  for (const [name, value] of Object.entries({
    display: "block", float: "left", clear: "none", width: "100%", height: "0", "min-height": "0", "max-width": "none",
    margin: "0", padding: "0", border: "0", background: "none", visibility: "hidden", "pointer-events": "none",
  })) gap.style.setProperty(name, value, "important");

  let outside: Node = place.node;
  let within: Element | null = parent;
  // A box inside the line, such as a formula, cannot hold the opening.
  for (let at: Element | null = parent; at && at !== block; at = at.parentElement) {
    if (/^inline-/.test(view.getComputedStyle(at).display)) {
      outside = at;
      within = at.parentElement;
    }
  }
  if (outside === place.node && place.offset < place.node.length) place.node.splitText(place.offset);
  // Openings after the same line stack in reading order.
  while (last && outside.nextSibling?.nodeName.toLowerCase() === "reader-gap") outside = outside.nextSibling;
  within!.insertBefore(gap, outside.nextSibling);
  // Turned pages keep the first two lines of a paragraph together, and would move both.
  const alone = flow.lines(flow.paragraphAt(index - 1).start, index).length < 2;
  const orphans = (block as HTMLElement).style.orphans;
  if (alone) (block as HTMLElement).style.setProperty("orphans", "1", "important");
  const cuts = Number(block.getAttribute("data-reader-cut") ?? 0);
  block.setAttribute("data-reader-cut", String(cuts + 1));
  flow.read();

  return {
    top: () => gap.getBoundingClientRect().top + frameOf(document).top,
    set: (height) => gap.style.setProperty("height", `${height}px`, "important"),
    remove() {
      if (!document.defaultView) return; // The chapter is gone, and its opening with it.
      gap.remove();
      // Joins the text it split, and keeps every live range where it was.
      within!.normalize();
      if (alone) (block as HTMLElement).style.orphans = orphans;
      const left = Number(block.getAttribute("data-reader-cut")) - 1;
      if (left > 0) block.setAttribute("data-reader-cut", String(left));
      else block.removeAttribute("data-reader-cut");
      flow.read();
    },
  };
}

interface Cut {
  /** Distance from the top of the printed page. */
  y: number;
  height: number;
  last: boolean;
}

interface Slice {
  element: HTMLElement;
  picture: HTMLCanvasElement;
  top: number;
  tall: number;
}

const lip = 6;

/** A PDF page is a picture. Help cuts it into strips of paper, with its text and marks moved along. */
export class Paper {
  private cuts: Cut[] = [];
  private slices: Slice[] = [];
  private middles = new Map<HTMLElement, number>();
  private margin = "";
  private color = "#fff";

  constructor(private readonly page: { element: HTMLElement; textLayer: HTMLElement; bottom: () => number }) {}

  /** How much taller the page is while it is open. */
  get grown(): number {
    return this.cuts.reduce((sum, cut) => sum + cut.height, 0) * this.zoom;
  }

  private get canvas(): HTMLCanvasElement {
    return this.page.element.querySelector(":scope > canvas")!;
  }

  private get zoom(): number {
    return this.page.element.getBoundingClientRect().width / this.page.element.offsetWidth || 1;
  }

  /** Cuts between two lines, given their edges in window coordinates. */
  open(above: number, below: number, last = true): Gap | null {
    const { element, textLayer } = this.page;
    const { canvas } = this;
    if (!canvas.width || canvas.style.visibility === "hidden") return null;
    const zoom = this.zoom;
    const top = element.getBoundingClientRect().top;
    if (!this.cuts.length) {
      this.margin = element.style.marginBottom;
      for (const span of textLayer.querySelectorAll<HTMLElement>("span")) {
        const box = span.getBoundingClientRect();
        this.middles.set(span, (box.top + box.height / 2 - top) / zoom);
      }
      element.classList.add("cut");
    }
    const from = this.settle((above - top) / zoom);
    const row = this.quietRow(from, Math.max(from, this.settle((below - top) / zoom)));
    const cut = { y: this.cuts.find((other) => Math.abs(other.y - row) < 3)?.y ?? row, height: 0, last };
    this.cuts.push(cut);
    this.cuts.sort((a, b) => a.y - b.y || Number(a.last) - Number(b.last));
    this.slice();
    return {
      top: () => element.getBoundingClientRect().top + (cut.y + this.shiftAbove(cut)) * this.zoom,
      set: (height) => {
        cut.height = height / this.zoom;
        this.place();
      },
      remove: () => {
        this.cuts = this.cuts.filter((other) => other !== cut);
        if (this.cuts.length) this.slice();
        else this.mend();
      },
    };
  }

  private shiftAbove(cut: Cut): number {
    return this.cuts.slice(0, this.cuts.indexOf(cut)).reduce((sum, other) => sum + other.height, 0);
  }

  /** Where something seen at `y` on the open page is on the printed one. */
  settle(y: number): number {
    let shift = 0;
    for (const cut of this.cuts) {
      if (y < cut.y + shift + cut.height / 2) break;
      shift += cut.height;
    }
    return y - shift;
  }

  /** The emptiest row between two lines, so the cut misses commas and tails. */
  private quietRow(from: number, to: number): number {
    const { canvas } = this;
    const scale = canvas.height / this.page.element.offsetHeight;
    const first = Math.max(0, Math.round(from * scale));
    const rows = Math.min(canvas.height - first, Math.max(1, Math.round((to - from) * scale)));
    try {
      const { data } = canvas.getContext("2d")!.getImageData(0, first, canvas.width, rows);
      this.color = `rgb(${data[0]},${data[1]},${data[2]})`;
      let best = rows / 2;
      let least = Infinity;
      for (let row = 0; row < rows; row += 1) {
        let ink = 0;
        for (let at = row * canvas.width * 4, end = at + canvas.width * 4; at < end; at += 8) if (data[at]! < 190) ink += 1;
        const cost = ink * 1000 + Math.abs(row - rows / 2);
        if (cost < least) {
          least = cost;
          best = row;
        }
      }
      return (first + best) / scale;
    } catch {
      return (from + to) / 2;
    }
  }

  private slice(): void {
    const { element } = this.page;
    const base = this.canvas;
    const scale = base.height / element.offsetHeight;
    for (const slice of this.slices) slice.element.remove();
    this.slices = [];
    const edges = [0, ...this.cuts.map((cut) => cut.y), element.offsetHeight];
    for (let index = 0; index + 1 < edges.length; index += 1) {
      const top = edges[index]!;
      const tall = edges[index + 1]! - top;
      const strip = document.createElement("div");
      strip.className = "slice";
      strip.hidden = tall < 1;
      strip.style.background = this.color;
      const picture = document.createElement("canvas");
      picture.width = base.width;
      picture.height = Math.max(1, Math.round(tall * scale));
      picture.style.height = `${tall}px`;
      picture.getContext("2d")!.drawImage(base, 0, Math.round(top * scale), base.width, picture.height, 0, 0, base.width, picture.height);
      strip.append(picture);
      element.prepend(strip);
      this.slices.push({ element: strip, picture, top, tall });
    }
    for (const [span, middle] of this.middles) this.follow(span, middle);
    for (const mark of element.querySelectorAll<HTMLElement>(".marks > *")) this.adopt(mark);
    this.place();
  }

  /** Marks and find results are placed on the printed page, then move with their strip. */
  adopt(mark: HTMLElement): void {
    if (!this.cuts.length) return;
    const tall = this.page.element.offsetHeight;
    this.follow(mark, ((parseFloat(mark.style.top) + parseFloat(mark.style.height) / 2) / 100) * tall);
  }

  private follow(element: HTMLElement, middle: number): void {
    const strip = this.cuts.filter((cut) => cut.y < middle).length;
    element.style.marginTop = strip ? `var(--cut${strip})` : "";
  }

  private place(): void {
    const { element } = this.page;
    let shift = 0;
    this.slices.forEach((slice, index) => {
      const above = this.cuts[index - 1];
      const below = this.cuts[index];
      if (above) {
        shift += above.height;
        element.style.setProperty(`--cut${index}`, `${shift}px`);
      }
      const head = above ? Math.min(lip, above.height / 3) : 0;
      const foot = below ? Math.min(lip, below.height / 3) : 0;
      Object.assign(slice.element.style, { top: `${slice.top + shift - head}px`, height: `${slice.tall + head + foot}px` });
      slice.picture.style.top = `${head}px`;
    });
    element.style.marginBottom = `${this.page.bottom() + shift}px`;
  }

  /** Puts the page back in one piece. */
  mend(): void {
    this.cuts = [];
    const { element } = this.page;
    for (const slice of this.slices) slice.element.remove();
    this.slices = [];
    for (const span of this.middles.keys()) span.style.marginTop = "";
    for (const mark of element.querySelectorAll<HTMLElement>(".marks > *")) mark.style.marginTop = "";
    this.middles.clear();
    element.classList.remove("cut");
    element.style.marginBottom = this.margin;
  }
}
