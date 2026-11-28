/**
 * fluent-min: minimal Fluent (FTL) engine for Metanorma (TypeScript
 * port; wasm-ready — no platform APIs in the engine core).
 *
 * Conformance contract: vectors/ in the repository root — the Ruby
 * reference generated the expected resolutions.
 *
 * Supported syntax (the Fluent subset Metanorma needs): messages
 * `id = pattern` (terms with a leading `-`), indented multiline
 * continuation, placeables `{ $var }` / `{ id }` / `{ -term }`,
 * selectors with exact matching and a mandatory default arm, escapes
 * `\{` `\}` `\\`. A missing variable renders as its own literal
 * `{ name }`; resolution depth is bounded and cycles raise.
 */
import * as fs from "node:fs";

export class FluentError extends Error {}
export class ParseError extends FluentError {}
export class ResolutionError extends FluentError {}

export const MAX_DEPTH = 5;

export interface Element {
  tag: "text" | "var" | "ref" | "select";
  value?: string;
  variants?: [string, Element[]][];
  fallback?: Element[];
}

export interface Message {
  id: string;
  pattern: Element[];
}

const ID_LINE = /^(-?[A-Za-z][A-Za-z0-9_-]*)[ \t]*=[ \t]?(.*)$/;
const COMMENT = /^#(##)?/;
const IDENT = /[A-Za-z-][A-Za-z0-9_-]*/y;

interface Cursor {
  raw: string;
  pos: number;
}

function skipSpaces(c: Cursor): void {
  while (c.pos < c.raw.length && (c.raw[c.pos] === " " || c.raw[c.pos] === "\t")) c.pos += 1;
}

function skipSpacesAndNewlines(c: Cursor): void {
  while (c.pos < c.raw.length && " \t\n".includes(c.raw[c.pos])) c.pos += 1;
}

function ident(c: Cursor): string {
  IDENT.lastIndex = c.pos;
  const m = IDENT.exec(c.raw);
  if (!m) throw new ParseError(`identifier expected near ${JSON.stringify(c.raw.slice(c.pos, c.pos + 12))}`);
  c.pos = IDENT.lastIndex;
  return m[0];
}

function parseElements(c: Cursor, stop: "arm" | null): Element[] {
  const elements: Element[] = [];
  let buffer = "";
  while (c.pos < c.raw.length) {
    if (stop === "arm") {
      let scan = c.pos;
      while (scan < c.raw.length && " \t\n".includes(c.raw[scan])) scan += 1;
      const ch = c.raw[scan];
      if (ch === "*" || ch === "[" || ch === "}") {
        c.pos = scan;
        break;
      }
    }
    const char = c.raw[c.pos];
    if (char === "{") {
      if (buffer) { elements.push({ tag: "text", value: buffer }); buffer = ""; }
      elements.push(parsePlaceable({ raw: c.raw, pos: c.pos + 1 }, stop, c));
    } else if (char === "\\" && c.pos + 1 < c.raw.length && "{}\\".includes(c.raw[c.pos + 1])) {
      buffer += c.raw[c.pos + 1];
      c.pos += 2;
    } else {
      buffer += char;
      c.pos += 1;
    }
  }
  if (buffer) elements.push({ tag: "text", value: buffer });
  return elements;
}

function parsePlaceable(cursor: Cursor, stop: "arm" | null, outer: Cursor): Element {
  const c: Cursor = { ...cursor };
  skipSpaces(c);
  if (c.raw[c.pos] === "$") {
    c.pos += 1;
    const name = ident(c);
    skipSpaces(c);
    if (c.raw.slice(c.pos, c.pos + 2) === "->") {
      const parsed = parseSelect({ raw: c.raw, pos: c.pos + 2 });
      outer.pos = parsed.pos;
      return { tag: "select", value: name, variants: parsed.variants, fallback: parsed.fallback };
    }
    if (c.raw[c.pos] !== "}") throw new ParseError(`expected } near ${JSON.stringify(c.raw.slice(c.pos, c.pos + 12))}`);
    outer.pos = c.pos + 1;
    return { tag: "var", value: name };
  }
  if (c.raw[c.pos] && /[A-Za-z-]/.test(c.raw[c.pos])) {
    const name = ident(c);
    skipSpaces(c);
    if (c.raw[c.pos] !== "}") throw new ParseError(`expected } near ${JSON.stringify(c.raw.slice(c.pos, c.pos + 12))}`);
    outer.pos = c.pos + 1;
    return { tag: "ref", value: name };
  }
  throw new ParseError(`unsupported placeable near ${JSON.stringify(c.raw.slice(c.pos, c.pos + 12))}`);
}

function parseSelect(c: Cursor): { variants: [string, Element[]][]; fallback: Element[]; pos: number } {
  const variants: [string, Element[]][] = [];
  let fallback: Element[] | null = null;
  for (;;) {
    skipSpacesAndNewlines(c);
    const defaultArm = c.raw[c.pos] === "*";
    if (defaultArm) c.pos += 1;
    if (c.raw[c.pos] !== "[") throw new ParseError(`selector arm expected near ${JSON.stringify(c.raw.slice(c.pos, c.pos + 12))}`);
    const close = c.raw.indexOf("]", c.pos + 1);
    if (close < 0) throw new ParseError("unclosed arm key");
    const key = c.raw.slice(c.pos + 1, close).trim();
    c.pos = skipSpacesAt(c.raw, close + 1);
    const elements = parseElements(c, "arm");
    variants.push([key, elements]);
    if (defaultArm) fallback = elements;
    skipSpacesAndNewlines(c);
    if (c.raw[c.pos] === "}") { c.pos += 1; break; }
    if (c.pos >= c.raw.length) {
      throw new ParseError(fallback === null ? "selector without default arm" : "unclosed selector");
    }
  }
  if (fallback === null) throw new ParseError("selector without default arm");
  return { variants, fallback, pos: c.pos };
}

function skipSpacesAt(raw: string, pos: number): number {
  while (pos < raw.length && (raw[pos] === " " || raw[pos] === "\t")) pos += 1;
  return pos;
}

function build(id: string, inline: string, indents: string[]): Message {
  let raw = inline;
  if (indents.length) {
    const prefix = Math.min(...indents.map((l) => l.length - l.trimStart().length));
    const lines = indents.map((l) => l.slice(prefix));
    raw = inline.trim() === "" ? lines.join("\n") : [inline, ...lines].join("\n");
  }
  const c: Cursor = { raw, pos: 0 };
  return { id, pattern: parseElements(c, null) };
}

export function parse(source: string): Message[] {
  const messages: Message[] = [];
  let current: { id: string; inline: string; indents: string[] } | null = null;
  for (const line of source.replace(/\r\n?/g, "\n").split("\n")) {
    const match = ID_LINE.exec(line);
    if (match) {
      if (current) messages.push(build(current.id, current.inline, current.indents));
      current = { id: match[1], inline: match[2], indents: [] };
    } else if (COMMENT.test(line) || !line.trim()) {
      if (current) messages.push(build(current.id, current.inline, current.indents));
      current = null;
    } else if (current && (line.startsWith(" ") || line.startsWith("\t"))) {
      current.indents.push(line);
    } else if (current) {
      throw new ParseError(`unindented continuation for ${JSON.stringify(current.id)}: ${JSON.stringify(line)}`);
    } else if (line.trim()) {
      throw new ParseError(`line outside any message: ${JSON.stringify(line)}`);
    }
  }
  if (current) messages.push(build(current.id, current.inline, current.indents));
  return messages;
}

export class Bundle {
  messages = new Map<string, Message>();

  addResource(source: string): this {
    for (const message of parse(source)) this.messages.set(message.id, message);
    return this;
  }

  format(id: string, variables: Record<string, unknown> = {}): string {
    const message = this.messages.get(id);
    if (!message) throw new ResolutionError(`unknown message ${JSON.stringify(id)}`);
    return formatPattern(this.messages, message.pattern, variables, 0);
  }
}

function formatPattern(
  messages: Map<string, Message>,
  elements: Element[],
  variables: Record<string, unknown>,
  depth: number,
): string {
  if (depth > MAX_DEPTH) throw new ResolutionError("message nesting too deep");
  const out: string[] = [];
  for (const element of elements) {
    if (element.tag === "text") out.push(element.value ?? "");
    else if (element.tag === "var") {
      const value = variables[element.value!];
      out.push(value === undefined || value === null ? `{${element.value}}` : String(value));
    } else if (element.tag === "ref") {
      const message = messages.get(element.value!);
      if (!message) throw new ResolutionError(`reference to unknown message ${JSON.stringify(element.value)}`);
      out.push(formatPattern(messages, message.pattern, variables, depth + 1));
    } else {
      const value = variables[element.value!];
      const selector = value === undefined || value === null ? `{${element.value}}` : String(value);
      const arm = element.variants!.find(([key]) => key === selector);
      out.push(formatPattern(messages, arm ? arm[1] : element.fallback!, variables, depth + 1));
    }
  }
  return out.join("");
}

export function loadResource(path: string): Bundle {
  return new Bundle().addResource(fs.readFileSync(path, "utf-8"));
}
