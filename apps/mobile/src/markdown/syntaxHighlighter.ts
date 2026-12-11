import { escapeHtml } from "./types";

/**
 * Table-driven syntax highlighter ported from `Packages/ReaderCore/Sources/ReaderCore/SyntaxHighlighter.swift`.
 * Output is always HTML-escaped.
 */

interface LanguageSpec {
  keywords: ReadonlySet<string>;
  comments: readonly string[];
  block?: readonly [string, string];
  quotes: string;
  ignoresCase: boolean;
  markup: boolean;
  markdown: boolean;
  keys: boolean;
}

function words(text: string): ReadonlySet<string> {
  return new Set(text.split(" ").filter(Boolean));
}

function lang(partial: Partial<LanguageSpec> & { keywords?: ReadonlySet<string> }): LanguageSpec {
  return {
    keywords: partial.keywords ?? new Set(),
    comments: partial.comments ?? [],
    block: partial.block,
    quotes: partial.quotes ?? "\"'",
    ignoresCase: partial.ignoresCase ?? false,
    markup: partial.markup ?? false,
    markdown: partial.markdown ?? false,
    keys: partial.keys ?? false,
  };
}

const ALIASES: Record<string, string> = {
  py: "python",
  js: "javascript",
  jsx: "javascript",
  ts: "javascript",
  tsx: "javascript",
  typescript: "javascript",
  rs: "rust",
  golang: "go",
  sh: "bash",
  shell: "bash",
  zsh: "bash",
  yml: "yaml",
  xml: "html",
  svg: "html",
  "c++": "c",
  cpp: "c",
  cc: "c",
  h: "c",
  hpp: "c",
  md: "markdown",
};

const SLASH = ["//"] as const;
const C_BLOCK = ["/*", "*/"] as const;

const LANGUAGES: Record<string, LanguageSpec> = {
  swift: lang({
    keywords: words(
      "actor as associatedtype async await break case catch class continue default defer deinit do else enum extension false fileprivate for func guard if import in init inout internal is let nil private protocol public repeat return self Self some any static struct subscript super switch throw throws true try typealias var where while",
    ),
    comments: SLASH,
    block: C_BLOCK,
    quotes: '"',
  }),
  python: lang({
    keywords: words(
      "False None True and as assert async await break class continue def del elif else except finally for from global if import in is lambda nonlocal not or pass raise return try while with yield match case self",
    ),
    comments: ["#"],
  }),
  javascript: lang({
    keywords: words(
      "abstract any as async await boolean break case catch class const continue debugger declare default delete do else enum export extends false finally for from function get if implements import in instanceof interface let new null number of private protected public readonly return set static string super switch this throw true try type typeof undefined var void while with yield",
    ),
    comments: SLASH,
    block: C_BLOCK,
    quotes: "\"'`",
  }),
  rust: lang({
    keywords: words(
      "as async await break const continue crate dyn else enum extern false fn for if impl in let loop match mod move mut pub ref return self Self static struct super trait true type unsafe use where while",
    ),
    comments: SLASH,
    block: C_BLOCK,
    quotes: '"',
  }),
  go: lang({
    keywords: words(
      "break case chan const continue default defer else fallthrough false for func go goto if import interface map nil package range return select struct switch true type var",
    ),
    comments: SLASH,
    block: C_BLOCK,
    quotes: "\"'`",
  }),
  bash: lang({
    keywords: words(
      "if then else elif fi for while until do done case esac function in return local export echo cd exit set unset source readonly shift",
    ),
    comments: ["#"],
  }),
  json: lang({ keywords: words("true false null"), quotes: '"', keys: true }),
  yaml: lang({ keywords: words("true false null yes no on off"), comments: ["#"], keys: true }),
  html: lang({ block: ["<!--", "-->"], markup: true }),
  css: lang({ keywords: words("important media import keyframes supports from to"), block: C_BLOCK, keys: true }),
  sql: lang({
    keywords: words(
      "select from where insert into values update set delete create table drop alter add join left right inner outer full on group by order having limit offset as and or not null is in like between distinct union all primary key foreign references index view with case when then else end asc desc",
    ),
    comments: ["--"],
    block: C_BLOCK,
    ignoresCase: true,
  }),
  c: lang({
    keywords: words(
      "alignas auto bool break case catch char class const constexpr continue default delete do double else enum explicit extern false float for friend goto if inline int long mutable namespace new noexcept nullptr operator private protected public register return short signed sizeof static struct switch template this throw true try typedef typename union unsigned using virtual void volatile while NULL include define ifdef ifndef endif pragma",
    ),
    comments: SLASH,
    block: C_BLOCK,
  }),
  markdown: lang({ markdown: true }),
};

function isLetter(ch: string): boolean {
  return /\p{L}/u.test(ch);
}

function isNumber(ch: string): boolean {
  return /\p{N}/u.test(ch);
}

function isWhitespace(ch: string): boolean {
  return /\s/u.test(ch);
}

function isUpper(ch: string): boolean {
  return /\p{Lu}/u.test(ch);
}

function isWord(ch: string): boolean {
  return isLetter(ch) || isNumber(ch) || ch === "_";
}

function highlightMarkdown(code: string): string {
  return code
    .split("\n")
    .map((line) => {
      const trimmed = line.replace(/^ +/, "");
      let kind: string | null = null;
      if (trimmed.startsWith("#")) kind = "kw";
      else if (trimmed.startsWith(">")) kind = "com";
      else if (trimmed.startsWith("```") || trimmed.startsWith("~~~")) kind = "str";
      else if (trimmed.startsWith("- ") || trimmed.startsWith("* ") || trimmed.startsWith("+ ")) kind = "op";
      const escaped = escapeHtml(line);
      return kind ? `<span class="tok-${kind}">${escaped}</span>` : escaped;
    })
    .join("\n");
}

export function highlightCode(code: string, language?: string): string {
  const name = (language ?? "").toLowerCase();
  const spec = LANGUAGES[ALIASES[name] ?? name];
  if (!spec) return escapeHtml(code);
  if (spec.markdown) return highlightMarkdown(code);

  const chars = [...code];
  let out = "";
  let plain = "";
  let i = 0;
  let inTag = false;

  const emit = (kind: string, end: number) => {
    out += escapeHtml(plain);
    plain = "";
    out += `<span class="tok-${kind}">${escapeHtml(chars.slice(i, end).join(""))}</span>`;
    i = end;
  };

  const starts = (token: string, at: number): boolean => {
    if (at + token.length > chars.length) return false;
    for (let k = 0; k < token.length; k += 1) {
      if (chars[at + k] !== token[k]) return false;
    }
    return true;
  };

  const nextNonSpace = (from: number): string | undefined => {
    for (let k = from; k < chars.length; k += 1) {
      if (chars[k] !== " " && chars[k] !== "\t") return chars[k];
    }
    return undefined;
  };

  while (i < chars.length) {
    const ch = chars[i];
    if (spec.block && starts(spec.block[0], i)) {
      let j = i + spec.block[0].length;
      while (j < chars.length && !starts(spec.block[1], j)) j += 1;
      emit("com", Math.min(chars.length, j + spec.block[1].length));
    } else if (
      spec.comments.some((prefix) => starts(prefix, i)) &&
      !(spec.comments.length === 1 && spec.comments[0] === "#" && i > 0 && !isWhitespace(chars[i - 1]))
    ) {
      let j = i;
      while (j < chars.length && chars[j] !== "\n" && chars[j] !== "\r") j += 1;
      emit("com", j);
    } else if (spec.markup) {
      if (ch === "<" && i + 1 < chars.length && (isLetter(chars[i + 1]) || chars[i + 1] === "/" || chars[i + 1] === "!")) {
        let j = i + 2;
        while (j < chars.length && (isWord(chars[j]) || chars[j] === "-" || chars[j] === ":")) j += 1;
        inTag = true;
        emit("kw", j);
      } else if (inTag && ch === ">") {
        inTag = false;
        emit("kw", i + 1);
      } else if (inTag && (ch === '"' || ch === "'")) {
        let j = i + 1;
        while (j < chars.length && chars[j] !== ch) j += 1;
        emit("str", Math.min(chars.length, j + 1));
      } else if (inTag && isLetter(ch)) {
        let j = i + 1;
        while (j < chars.length && (isWord(chars[j]) || chars[j] === "-" || chars[j] === ":")) j += 1;
        emit("prop", j);
      } else {
        plain += ch;
        i += 1;
      }
    } else if (spec.quotes.includes(ch)) {
      const triple = ch + ch + ch;
      let j: number;
      if (starts(triple, i)) {
        j = i + 3;
        while (j < chars.length && !starts(triple, j)) j += 1;
        j += 3;
      } else {
        j = i + 1;
        while (j < chars.length && chars[j] !== ch && (ch === "`" || (chars[j] !== "\n" && chars[j] !== "\r"))) {
          j += chars[j] === "\\" ? 2 : 1;
        }
        j += 1;
      }
      j = Math.min(j, chars.length);
      emit(spec.keys && nextNonSpace(j) === ":" ? "prop" : "str", j);
    } else if (isNumber(ch)) {
      let j = i + 1;
      while (j < chars.length && (isWord(chars[j]) || (chars[j] === "." && j + 1 < chars.length && isNumber(chars[j + 1])))) {
        j += 1;
      }
      emit("num", j);
    } else if (isLetter(ch) || ch === "_") {
      let j = i + 1;
      while (j < chars.length && (isWord(chars[j]) || (spec.keys && chars[j] === "-"))) j += 1;
      const word = chars.slice(i, j).join("");
      if (spec.keywords.has(spec.ignoresCase ? word.toLowerCase() : word)) emit("kw", j);
      else if (spec.keys && nextNonSpace(j) === ":") emit("prop", j);
      else if (j < chars.length && chars[j] === "(") emit("fn", j);
      else if (isUpper(ch)) emit("type", j);
      else {
        plain += word;
        i = j;
      }
    } else if ("+-*/%=<>!&|^~?".includes(ch)) {
      emit("op", i + 1);
    } else {
      plain += ch;
      i += 1;
    }
  }
  return out + escapeHtml(plain);
}
