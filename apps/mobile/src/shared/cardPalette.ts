/** Opaque colors for surfaces that can sit on a book page or on app chrome. */
function mix(from: string, to: string, amount: number): string {
  const a = Number.parseInt(from.slice(1), 16);
  const b = Number.parseInt(to.slice(1), 16);
  return "#" + [16, 8, 0].map((shift) => {
    const start = (a >> shift) & 255;
    const end = (b >> shift) & 255;
    return Math.round(start + (end - start) * amount).toString(16).padStart(2, "0");
  }).join("");
}

function luminance(color: string): number {
  const rgb = Number.parseInt(color.slice(1), 16);
  function linear(shift: number) {
    const c = ((rgb >> shift) & 255) / 255;
    return c <= 0.04045 ? c / 12.92 : Math.pow((c + 0.055) / 1.055, 2.4);
  }
  return 0.2126 * linear(16) + 0.7152 * linear(8) + 0.0722 * linear(0);
}

function adjust(seed: string, limit: string, passes: (color: string) => boolean): string {
  if (passes(seed)) return seed;
  let low = 0;
  let high = 1;
  // Check the rounded sRGB value that is actually sent to the native view.
  for (let step = 0; step < 10; step++) {
    const mid = (low + high) / 2;
    if (passes(mix(seed, limit, mid))) high = mid;
    else low = mid;
  }
  return mix(seed, limit, high);
}

/** Whatever the reader wrote is yellow, on every screen and in the page. */
export function ownWords(dark: boolean) {
  return dark
    ? { fill: "#3d3516", line: "#cfa836", ink: "#f6eabb", muted: "#cfc08a" }
    : { fill: "#fff2bd", line: "#efc441", ink: "#40360f", muted: "#6b5e20" };
}

/** The supplied paper is a #RRGGBB color from the active reading or app theme. */
export function cardPalette(paper: string) {
  const dark = luminance(paper) < 0.17913;
  const strongestInk = dark ? "#ffffff" : "#000000";
  const tint = (accent: string, amount: number) =>
    adjust(mix(paper, accent, amount), dark ? "#12161a" : "#ffffff", (color) =>
      dark ? luminance(color) <= 0.118 : luminance(color) >= 0.308);
  const note = tint("#469981", dark ? 0.21 : 0.13);
  const word = tint("#6287c8", dark ? 0.19 : 0.10);
  const noteMark = tint("#469981", dark ? 0.42 : 0.32);
  const wordMark = tint("#6287c8", dark ? 0.37 : 0.29);
  const surfaces = [paper, note, word, noteMark, wordMark].map(luminance);
  const edge = (dark ? Math.max(...surfaces) : Math.min(...surfaces)) + 0.05;
  const readable = (seed: string, minimum = 4.6) =>
    adjust(seed, strongestInk, (color) =>
      dark ? (luminance(color) + 0.05) / edge >= minimum : edge / (luminance(color) + 0.05) >= minimum);
  return {
    note, word, noteMark, wordMark,
    ink: readable(dark ? "#eef2ef" : "#252b29", 6),
    noteInk: readable(dark ? "#a1cbbf" : "#245344"),
    wordInk: readable(dark ? "#b0c6e3" : "#34496c"),
    noteEdge: readable(dark ? "#82ab9f" : "#5b8176", 3.1),
    wordEdge: readable(dark ? "#8ea6c9" : "#667e9f", 3.1),
    muted: readable(dark ? "#aebbb9" : "#626962"),
    error: readable(dark ? "#ffaaa1" : "#a43c30"),
  };
}
