import { trimSwiftWhitespace } from "./wordId";

/**
 * Port of ReaderCore `XML` (EPUB.swift): the small tag scanner Reader on the
 * Mac uses to read `container.xml` and the OPF. Kept literal so the phone
 * derives the same `epubID` (sync `docId`) as the Mac for the same file.
 *
 * Swift walks Characters. Every structural character here is ASCII, so UTF-16
 * indexes match, with one exception kept below: Swift treats "\r\n" as one
 * Character, so it never splits a tag name on it.
 */
export interface XmlElement {
  name: string;
  attributes: Record<string, string>;
  inner: string;
}

const WHITESPACE = /^\p{White_Space}$/u;
const LETTER = /^\p{L}$/u;

function isWhitespaceAt(text: string, index: number): boolean {
  return WHITESPACE.test(text[index] ?? "");
}

function entity(token: string): string | null {
  switch (token) {
    case "amp":
      return "&";
    case "lt":
      return "<";
    case "gt":
      return ">";
    case "quot":
      return '"';
    case "apos":
      return "'";
    case "nbsp":
      return " ";
    default: {
      const hex = token.startsWith("#x") ? token.slice(2) : null;
      const dec = !hex && token.startsWith("#") ? token.slice(1) : null;
      const digits = hex ?? dec;
      if (digits === null) return null;
      if (!(hex ? /^[0-9a-fA-F]+$/ : /^[0-9]+$/).test(digits)) return null;
      const value = parseInt(digits, hex ? 16 : 10);
      if (value > 0x10ffff || (value >= 0xd800 && value <= 0xdfff)) return null;
      return String.fromCodePoint(value);
    }
  }
}

export function xmlDecode(text: string): string {
  let output = "";
  let index = 0;
  while (index < text.length) {
    if (text[index] === "&") {
      const semi = text.indexOf(";", index);
      if (semi >= 0) {
        const replacement = entity(text.slice(index + 1, semi));
        if (replacement !== null) {
          output += replacement;
          index = semi + 1;
          continue;
        }
      }
    }
    output += text[index];
    index += 1;
  }
  return output;
}

function plainText(xml: string): string {
  let output = "";
  let inTag = false;
  for (const character of xml) {
    if (character === "<") {
      inTag = true;
      continue;
    }
    if (character === ">") {
      inTag = false;
      continue;
    }
    if (!inTag) output += character;
  }
  return xmlDecode(output);
}

/** `XML.textValue`: tag-stripped, decoded, trimmed; empty is null. */
export function xmlTextValue(element: XmlElement): string | null {
  const value = trimSwiftWhitespace(plainText(element.inner));
  return value.length === 0 ? null : value;
}

function tagName(cleaned: string): string {
  let end = 0;
  while (end < cleaned.length) {
    const character = cleaned[end];
    if (character === "\r" && cleaned[end + 1] === "\n") {
      end += 2;
      continue;
    }
    if (character === " " || character === "\n" || character === "\t" || character === "\r") break;
    end += 1;
  }
  return cleaned.slice(0, end);
}

function parseTag(header: string): [string, Record<string, string>] {
  let cleaned = header;
  if (cleaned.endsWith("/")) cleaned = cleaned.slice(0, -1);
  let leading = 0;
  while (leading < cleaned.length && " \n\t\r".includes(cleaned[leading])) leading += 1;
  const name = tagName(cleaned.slice(leading));
  if (name.length === 0) return ["", {}];
  const attributes: Record<string, string> = {};
  // Swift drops `name.count` characters from the start of `cleaned`, not from after the name.
  const rest = trimSwiftWhitespace(cleaned.slice(name.length));
  let cursor = 0;
  while (cursor < rest.length) {
    while (cursor < rest.length && isWhitespaceAt(rest, cursor)) cursor += 1;
    if (cursor >= rest.length) break;
    let key = "";
    while (cursor < rest.length && rest[cursor] !== "=" && !isWhitespaceAt(rest, cursor)) {
      key += rest[cursor];
      cursor += 1;
    }
    while (cursor < rest.length && isWhitespaceAt(rest, cursor)) cursor += 1;
    if (cursor >= rest.length || rest[cursor] !== "=") break;
    cursor += 1;
    while (cursor < rest.length && isWhitespaceAt(rest, cursor)) cursor += 1;
    if (cursor >= rest.length) break;
    const quote = rest[cursor];
    if (quote !== '"' && quote !== "'") break;
    cursor += 1;
    let value = "";
    while (cursor < rest.length && rest[cursor] !== quote) {
      value += rest[cursor];
      cursor += 1;
    }
    if (cursor < rest.length) cursor += 1;
    attributes[key] = xmlDecode(value);
  }
  return [name, attributes];
}

function indexOrNull(text: string, token: string, from: number): number | null {
  const at = text.indexOf(token, from);
  return at < 0 ? null : at;
}

function matchingClose(name: string, start: number, xml: string): { start: number; end: number } | null {
  const openToken = "<" + name;
  const closeToken = "</" + name;
  let depth = 1;
  let cursor = start;
  while (cursor < xml.length) {
    const nextComment = indexOrNull(xml, "<!--", cursor);
    const nextCDATA = indexOrNull(xml, "<![CDATA[", cursor);
    const nextOpen = indexOrNull(xml, openToken, cursor);
    const nextClose = indexOrNull(xml, closeToken, cursor);
    const tags = [nextOpen, nextClose].filter((value): value is number => value !== null);
    const nextTag = tags.length > 0 ? Math.min(...tags) : null;
    if (nextComment !== null && (nextTag === null || nextComment < nextTag)) {
      const end = xml.indexOf("-->", nextComment);
      if (end < 0) return null;
      cursor = end + 3;
      continue;
    }
    if (nextCDATA !== null && (nextTag === null || nextCDATA < nextTag)) {
      const end = xml.indexOf("]]>", nextCDATA);
      if (end < 0) return null;
      cursor = end + 3;
      continue;
    }
    if (nextClose !== null && (nextOpen === null || nextClose < nextOpen)) {
      depth -= 1;
      const end = xml.indexOf(">", nextClose);
      if (end < 0) return null;
      if (depth === 0) return { start: nextClose, end: end + 1 };
      cursor = end + 1;
    } else if (nextOpen !== null) {
      const afterName = Math.min(xml.length, nextOpen + openToken.length);
      if (afterName < xml.length) {
        const boundary = xml[afterName];
        if (LETTER.test(boundary) || boundary === ":" || boundary === "-") {
          cursor = afterName;
          continue;
        }
      }
      const end = xml.indexOf(">", nextOpen);
      if (end < 0) return null;
      const beforeEnd = end - 1;
      if (beforeEnd >= afterName && xml[beforeEnd] === "/") {
        cursor = end + 1;
        continue;
      }
      depth += 1;
      cursor = end + 1;
    } else {
      return null;
    }
  }
  return null;
}

/** `XML.elements(allIn:)`: top-level elements of one fragment. */
export function xmlElementsAllIn(xml: string): XmlElement[] {
  const found: XmlElement[] = [];
  let index = 0;
  while (index < xml.length) {
    const open = xml.indexOf("<", index);
    if (open < 0) break;
    const next = open + 1;
    if (next >= xml.length) break;
    const mark = xml[next];
    if (mark === "/" || mark === "!" || mark === "?") {
      const tail = xml.slice(open);
      if (tail.startsWith("<!--")) {
        const end = xml.indexOf("-->", open);
        if (end >= 0) {
          index = end + 3;
          continue;
        }
        break;
      }
      if (tail.startsWith("<![CDATA[")) {
        const end = xml.indexOf("]]>", open);
        if (end >= 0) {
          index = end + 3;
          continue;
        }
        break;
      }
      if (mark === "?") {
        const end = xml.indexOf("?>", open);
        if (end >= 0) {
          index = end + 2;
          continue;
        }
      }
      const close = xml.indexOf(">", open);
      if (close >= 0) {
        index = close + 1;
        continue;
      }
      break;
    }
    const close = xml.indexOf(">", open);
    if (close < 0) break;
    const header = xml.slice(next, close);
    const selfClosing = header.endsWith("/");
    const [name, attributes] = parseTag(header);
    const after = close + 1;
    if (selfClosing || name.length === 0) {
      if (name.length > 0) found.push({ name, attributes, inner: "" });
      index = after;
      continue;
    }
    const end = matchingClose(name, after, xml);
    if (end) {
      found.push({ name, attributes, inner: xml.slice(after, end.start) });
      index = end.end;
    } else {
      index = after;
    }
  }
  return found;
}

/** `XML.elements(named:in:)`: pre-order walk, matching `name` or `prefix:name`. */
export function xmlElementsNamed(name: string, xml: string): XmlElement[] {
  const found: XmlElement[] = [];
  const walk = (source: string) => {
    for (const element of xmlElementsAllIn(source)) {
      if (element.name === name || element.name.endsWith(":" + name)) found.push(element);
      if (element.inner.length > 0) walk(element.inner);
    }
  };
  walk(xml);
  return found;
}

/** `XML.firstAttribute`: the container's `rootfile`, else any top-level element. */
export function xmlFirstAttribute(name: string, xml: string): string | undefined {
  const rootfile = xmlElementsNamed("rootfile", xml)[0];
  const fromRoot = rootfile?.attributes[name];
  if (fromRoot !== undefined) return fromRoot;
  return xmlElementsAllIn(xml).find((element) => element.attributes[name] !== undefined)?.attributes[name];
}
