import { escapeHtml } from "./types";

/**
 * Offline LaTeX-to-MathML renderer ported from `Packages/ReaderCore/Sources/ReaderCore/LaTeXMathRenderer.swift`.
 */

export interface RenderedMath {
  mathML: string;
  spokenText: string;
}

interface MathNode {
  xml: string;
  speech: string;
  largeOperator?: boolean;
}

const GREEK: Record<string, string> = {
  alpha: "α", beta: "β", gamma: "γ", delta: "δ", epsilon: "ϵ", varepsilon: "ε", zeta: "ζ", eta: "η",
  theta: "θ", vartheta: "ϑ", iota: "ι", kappa: "κ", lambda: "λ", mu: "μ", nu: "ν", xi: "ξ", pi: "π",
  rho: "ρ", sigma: "σ", tau: "τ", upsilon: "υ", phi: "ϕ", varphi: "φ", chi: "χ", psi: "ψ", omega: "ω",
  Gamma: "Γ", Delta: "Δ", Theta: "Θ", Lambda: "Λ", Xi: "Ξ", Pi: "Π", Sigma: "Σ", Phi: "Φ", Psi: "Ψ", Omega: "Ω",
};

const OPERATORS: Record<string, readonly [string, string]> = {
  approx: ["≈", "approximately equals"], neq: ["≠", "not equal to"], ne: ["≠", "not equal to"],
  le: ["≤", "less than or equal to"], leq: ["≤", "less than or equal to"], ge: ["≥", "greater than or equal to"],
  geq: ["≥", "greater than or equal to"], times: ["×", "times"], cdot: ["⋅", "times"], div: ["÷", "divided by"],
  pm: ["±", "plus or minus"], mp: ["∓", "minus or plus"], to: ["→", "to"], rightarrow: ["→", "to"],
  leftarrow: ["←", "from"], Rightarrow: ["⇒", "implies"], Leftarrow: ["⇐", "is implied by"],
  Leftrightarrow: ["⇔", "if and only if"], iff: ["⇔", "if and only if"], implies: ["⇒", "implies"],
  mapsto: ["↦", "maps to"], equiv: ["≡", "is equivalent to"], sim: ["∼", "similar to"], propto: ["∝", "proportional to"],
  in: ["∈", "in"], notin: ["∉", "not in"], subset: ["⊂", "subset of"], subseteq: ["⊆", "subset of or equal to"],
  cup: ["∪", "union"], cap: ["∩", "intersection"], forall: ["∀", "for all"], exists: ["∃", "there exists"],
  partial: ["∂", "partial"], nabla: ["∇", "nabla"], ldots: ["…", "and so on"], cdots: ["⋯", "and so on"],
  dots: ["…", "and so on"], circ: ["∘", "composed with"], ast: ["∗", "star"], ll: ["≪", "much less than"],
  gg: ["≫", "much greater than"], langle: ["⟨", ""], rangle: ["⟩", ""], mid: ["∣", "given"], "|": ["‖", ""],
  "{": ["{", ""], "}": ["}", ""],
};

const LARGE: Record<string, readonly [string, string]> = {
  sum: ["∑", "sum"], prod: ["∏", "product"], int: ["∫", "integral"], oint: ["∮", "contour integral"],
  bigcup: ["⋃", "union"], bigcap: ["⋂", "intersection"], lim: ["lim", "limit"], max: ["max", "maximum"],
  min: ["min", "minimum"], sup: ["sup", "supremum"], inf: ["inf", "infimum"],
};

const FUNCTIONS = new Set([
  "sin", "cos", "tan", "cot", "sec", "csc", "log", "ln", "exp", "det",
  "arcsin", "arccos", "arctan", "sinh", "cosh", "tanh", "gcd",
]);

const ACCENTS: Record<string, readonly [string, string]> = {
  hat: ["^", "hat"], bar: ["¯", "bar"], overline: ["¯", "bar"], vec: ["→", "vector"],
  tilde: ["~", "tilde"], dot: ["˙", "dot"], ddot: ["¨", "double dot"],
};

const VARIANTS: Record<string, string> = {
  mathbf: "bold",
  mathit: "italic",
  mathbb: "double-struck",
  mathcal: "script",
};

const FENCES: Record<string, readonly [string, string]> = {
  pmatrix: ["(", ")"],
  bmatrix: ["[", "]"],
  Bmatrix: ["{", "}"],
  vmatrix: ["|", "|"],
  cases: ["{", ""],
};

const OP_WORDS: Record<string, string> = {
  "=": "equals", "+": "plus", "-": "minus", "<": "less than", ">": "greater than", "/": "over",
};

function joinNodes(nodes: MathNode[]): MathNode {
  const xml = nodes.map((node) => node.xml).join("");
  return {
    xml: nodes.length === 1 ? xml : `<mrow>${xml}</mrow>`,
    speech: nodes.map((node) => node.speech).join(" "),
  };
}

function tagNode(name: string, text: string, speech?: string): MathNode {
  return { xml: `<${name}>${escapeHtml(text)}</${name}>`, speech: speech ?? text };
}

function isDigit(ch: string): boolean {
  return ch >= "0" && ch <= "9";
}

function isAsciiLetter(ch: string): boolean {
  return (ch >= "a" && ch <= "z") || (ch >= "A" && ch <= "Z");
}

function isLetter(ch: string): boolean {
  return /\p{L}/u.test(ch);
}

function isSpace(ch: string): boolean {
  return /\s/u.test(ch);
}

export function renderLatexMath(tex: string, display: boolean): RenderedMath {
  const c = [...tex];
  let i = 0;

  const peek = (token: string): boolean => {
    if (i + token.length > c.length) return false;
    for (let k = 0; k < token.length; k += 1) {
      if (c[i + k] !== token[k]) return false;
    }
    return true;
  };

  const skipSpaces = () => {
    while (i < c.length && isSpace(c[i])) i += 1;
  };

  const raw = (): string => {
    skipSpaces();
    if (i >= c.length || c[i] !== "{") return "";
    i += 1;
    let level = 1;
    let text = "";
    while (i < c.length) {
      if (c[i] === "{") level += 1;
      if (c[i] === "}") {
        level -= 1;
        if (level === 0) {
          i += 1;
          break;
        }
      }
      text += c[i];
      i += 1;
    }
    return text;
  };

  const command = (): string => {
    i += 1;
    if (i >= c.length) return "";
    let name = "";
    while (i < c.length && isAsciiLetter(c[i])) {
      name += c[i];
      i += 1;
    }
    if (name.length === 0) {
      name = c[i];
      i += 1;
    }
    return name;
  };

  const row = (depth: number, until?: string): MathNode => {
    const nodes: MathNode[] = [];
    while (i < c.length) {
      if (
        c[i] === "}" ||
        c[i] === "&" ||
        (until !== undefined && c[i] === until) ||
        peek("\\\\") ||
        (peek("\\right") && !peek("\\rightarrow")) ||
        peek("\\end{")
      ) {
        break;
      }
      if (isSpace(c[i])) {
        i += 1;
        continue;
      }
      nodes.push(scripted(depth));
    }
    return joinNodes(nodes);
  };

  const argument = (depth: number): MathNode => {
    skipSpaces();
    if (i >= c.length || c[i] === "}") return { xml: "<mrow></mrow>", speech: "" };
    if (isDigit(c[i])) {
      const digit = c[i];
      i += 1;
      return tagNode("mn", digit);
    }
    return atom(depth);
  };

  const delimiter = (): MathNode => {
    skipSpaces();
    if (i >= c.length) return { xml: "", speech: "" };
    if (c[i] === ".") {
      i += 1;
      return { xml: "", speech: "" };
    }
    return atom(0);
  };

  const environment = (name: string, depth: number): MathNode => {
    if (name === "array") raw();
    const rows: MathNode[][] = [[]];
    while (i < c.length) {
      const cell = row(depth);
      rows[rows.length - 1].push(cell);
      if (i >= c.length) break;
      if (c[i] === "&") i += 1;
      else if (peek("\\\\")) {
        i += 2;
        rows.push([]);
      } else if (peek("\\end{")) {
        command();
        raw();
        break;
      } else {
        i += 1;
      }
    }
    const kept = rows.filter((cells) => !cells.every((cell) => cell.speech.length === 0));
    const body = kept.map((cells) => `<mtr>${cells.map((cell) => `<mtd>${cell.xml}</mtd>`).join("")}</mtr>`).join("");
    let xml = `<mtable>${body}</mtable>`;
    const fences = FENCES[name];
    if (fences) {
      xml = `<mrow><mo>${fences[0]}</mo>${xml}${fences[1] ? `<mo>${fences[1]}</mo>` : ""}</mrow>`;
    }
    const spoken = kept.map((cells) => cells.map((cell) => cell.speech).join(", ")).join("; ");
    return { xml, speech: (name === "cases" ? "cases: " : "matrix: ") + spoken };
  };

  const atom = (depth: number): MathNode => {
    const ch = c[i];
    if (depth > 40) {
      i += 1;
      return tagNode("mtext", ch);
    }
    if (ch === "{") {
      i += 1;
      const inner = row(depth + 1);
      if (i < c.length && c[i] === "}") i += 1;
      return inner;
    }
    if (isDigit(ch)) {
      let num = "";
      while (i < c.length && (isDigit(c[i]) || (c[i] === "." && i + 1 < c.length && isDigit(c[i + 1])))) {
        num += c[i];
        i += 1;
      }
      return tagNode("mn", num);
    }
    if (ch !== "\\") {
      i += 1;
      if (isLetter(ch)) return tagNode("mi", ch);
      return tagNode("mo", ch === "-" ? "−" : ch, OP_WORDS[ch] ?? ch);
    }
    const name = command();
    if (name in GREEK) return tagNode("mi", GREEK[name], name);
    if (name in OPERATORS) return tagNode("mo", OPERATORS[name][0], OPERATORS[name][1]);
    if (name in LARGE) return { ...tagNode("mo", LARGE[name][0], LARGE[name][1]), largeOperator: true };
    if (name === "infty") return tagNode("mi", "∞", "infinity");
    if (FUNCTIONS.has(name)) return tagNode("mi", name);
    if (name in ACCENTS) {
      const base = argument(depth + 1);
      const accent = ACCENTS[name];
      return { xml: `<mover accent="true">${base.xml}<mo>${accent[0]}</mo></mover>`, speech: `${base.speech} ${accent[1]}` };
    }
    switch (name) {
      case "frac":
      case "dfrac":
      case "tfrac": {
        const top = argument(depth + 1);
        const bottom = argument(depth + 1);
        return { xml: `<mfrac>${top.xml}${bottom.xml}</mfrac>`, speech: `${top.speech} over ${bottom.speech}` };
      }
      case "sqrt": {
        let index: MathNode | null = null;
        if (i < c.length && c[i] === "[") {
          i += 1;
          index = row(depth + 1, "]");
          if (i < c.length) i += 1;
        }
        const body = argument(depth + 1);
        if (index) return { xml: `<mroot>${body.xml}${index.xml}</mroot>`, speech: `root ${index.speech} of ${body.speech}` };
        return { xml: `<msqrt>${body.xml}</msqrt>`, speech: `square root of ${body.speech}` };
      }
      case "text":
      case "textrm":
      case "textbf":
      case "mbox": {
        const text = raw();
        const node = tagNode("mtext", text);
        return name === "textbf" ? { xml: `<mstyle mathvariant="bold">${node.xml}</mstyle>`, speech: text } : node;
      }
      case "mathrm":
      case "mathbf":
      case "mathit":
      case "mathbb":
      case "mathcal":
      case "operatorname": {
        const text = raw();
        const variant = VARIANTS[name] ?? "normal";
        return { xml: `<mi mathvariant="${variant}">${escapeHtml(text)}</mi>`, speech: text };
      }
      case "left": {
        const open = delimiter();
        const inner = row(depth + 1);
        let close: MathNode = { xml: "", speech: "" };
        if (peek("\\right")) {
          command();
          close = delimiter();
        }
        return { xml: `<mrow>${open.xml}${inner.xml}${close.xml}</mrow>`, speech: inner.speech };
      }
      case "begin":
        return environment(raw(), depth + 1);
      case ",":
      case ":":
      case ";":
      case " ":
      case "quad":
      case "qquad": {
        const width = name === "quad" ? "1em" : name === "qquad" ? "2em" : "0.2em";
        return { xml: `<mspace width="${width}"></mspace>`, speech: "" };
      }
      case "!":
      case "displaystyle":
      case "limits":
        return { xml: "", speech: "" };
      default:
        return tagNode("mtext", name.length === 1 ? name : `\\${name}`, name);
    }
  };

  const scripted = (depth: number): MathNode => {
    const base: MathNode = c[i] === "^" || c[i] === "_" ? { xml: "<mrow></mrow>", speech: "" } : atom(depth);
    let sub: MathNode | null = null;
    let sup: MathNode | null = null;
    while (true) {
      skipSpaces();
      if (i >= c.length) break;
      if (c[i] === "_" && sub === null) {
        i += 1;
        sub = argument(depth);
      } else if (c[i] === "^" && sup === null) {
        i += 1;
        sup = argument(depth);
      } else if (c[i] === "'" && sup === null) {
        i += 1;
        sup = tagNode("mo", "′", "prime");
      } else {
        break;
      }
    }
    if (!sub && !sup) return base;
    const under = Boolean(base.largeOperator && display);
    const name = sub && sup ? (under ? "munderover" : "msubsup") : sub ? (under ? "munder" : "msub") : under ? "mover" : "msup";
    const xml = `<${name}>${base.xml}${sub?.xml ?? ""}${sup?.xml ?? ""}</${name}>`;
    let speech = base.speech;
    if (base.largeOperator) {
      if (sub) speech += ` from ${sub.speech}`;
      if (sup) speech += ` to ${sup.speech}`;
      speech += " of";
    } else {
      if (sub) speech += ` sub ${sub.speech}`;
      if (sup) {
        speech +=
          sup.speech === "2"
            ? " squared"
            : sup.speech === "3"
              ? " cubed"
              : sup.speech === "prime"
                ? " prime"
                : ` to the power ${sup.speech}`;
      }
    }
    return { xml, speech };
  };

  const nodes: MathNode[] = [];
  while (i < c.length) {
    nodes.push(row(0));
    if (i < c.length) i += 1;
  }
  const all = joinNodes(nodes);
  const spoken = all.speech.split(/\s+/).filter(Boolean).join(" ");
  const attr = escapeHtml(spoken);
  const mathML = `<math xmlns="http://www.w3.org/1998/Math/MathML" display="${display ? "block" : "inline"}" data-tts-spoken="${attr}">${all.xml}</math>`;
  return { mathML, spokenText: spoken };
}
