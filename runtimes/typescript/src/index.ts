/**
 * fluent-min: minimal Fluent (FTL) engine for Metanorma (TypeScript
 * port; wasm-ready — no platform APIs in the engine core).
 *
 * Conformance contract: testsuite/ in the repository root — the Ruby
 * reference (reference/ruby/fluent_min.rb) generated the expected
 * resolutions and the upstream classification manifest.
 *
 * Supported syntax (the Fluent subset Metanorma needs): messages
 * `id = pattern` (terms with a leading `-`), multiline blocks with
 * blank-line lookahead and unbalanced-brace continuation, placeables
 * `{ $var }` / `{ id }` / `{ -term }`, string literals `{"text"}` with
 * \uXXXX, \" and \\ escapes, number literals `{1.5}`, and selectors
 * with exact matching and a mandatory default arm; placeable
 * interiors skip newlines, so a placeable may span lines. Escapes in
 * text: `\{` `\}` `\\`.
 *
 * Parser v2 semantics (spec-shaped line machine with junk recovery):
 * line terminators are CR, LF and CRLF. A message block ends at a
 * comment or an id line; an unindented, brace-balanced line ends the
 * block and is junk outside any message; junk is consumed silently
 * and parsing continues; entries whose joined pattern fails to parse
 * are dropped. String literals decode as UTF-16 code units — a
 * surrogate pair may straddle two adjacent string literals, and lone
 * surrogates decode to U+FFFD.
 *
 * Fluent semantics preserved: a missing variable renders as its own
 * literal `{ name }`; references resolve with the same variable bag;
 * resolution depth is bounded and cycles raise.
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

/** Internal: a string literal keeps its UTF-16 code units until
 * adjacent-text merge, so a surrogate pair may straddle two adjacent
 * literals. Never present in a returned pattern. */
interface UnitsElement {
  tag: "units";
  units: number[];
}

type RawElement = Element | UnitsElement;

export interface Message {
  id: string;
  pattern: Element[];
}

const ID_LINE = /^(-?[A-Za-z][A-Za-z0-9_-]*)[ \t]*=[ \t]?(.*)$/;
const COMMENT = /^#(##)?/;
const IDENT = /[A-Za-z-][A-Za-z0-9_-]*/y;
const NUMBER = /^(-?[0-9]+(?:\.[0-9]+)?)[ \t\n]*\}/;
const HEX4 = /^[0-9A-Fa-f]{4}$/;
// Ruby String#strip's whitespace set: NUL, tab, LF, VT, FF, CR, space.
const BLANK = /^[\t\n\v\f\r \x00]*$/;

function isBlank(line: string): boolean {
  return BLANK.test(line);
}

interface Cursor {
  raw: string;
  pos: number;
}

function skipPlaceableSpaces(c: Cursor): void {
  while (c.pos < c.raw.length && " \t\n".includes(c.raw[c.pos])) c.pos += 1;
}

function ident(c: Cursor): string {
  IDENT.lastIndex = c.pos;
  const m = IDENT.exec(c.raw);
  if (!m) throw new ParseError(`identifier expected near ${JSON.stringify(c.raw.slice(c.pos, c.pos + 12))}`);
  c.pos = IDENT.lastIndex;
  return m[0];
}

/** String literals decode as UTF-16 code units — a surrogate pair may
 * straddle two adjacent literals, so the literal keeps its units and
 * adjacent text merges after. */
function parseStringLiteral(c: Cursor): UnitsElement {
  c.pos += 1; // opening quote
  const units: number[] = [];
  for (;;) {
    if (c.pos >= c.raw.length) throw new ParseError("unterminated string literal");
    const char = c.raw[c.pos];
    if (char === '"') {
      c.pos += 1;
      break;
    }
    if (char === "\\") {
      const esc = c.raw[c.pos + 1];
      if (esc === "u") {
        const hex = c.raw.slice(c.pos + 2, c.pos + 6);
        if (!HEX4.test(hex)) throw new ParseError("bad unicode escape");
        units.push(parseInt(hex, 16));
        c.pos += 6;
      } else if (esc !== undefined && "{}\\\"".includes(esc)) {
        units.push(esc.charCodeAt(0));
        c.pos += 2;
      } else {
        throw new ParseError("bad escape in string literal");
      }
    } else {
      units.push(char.charCodeAt(0));
      c.pos += 1;
    }
  }
  skipPlaceableSpaces(c);
  if (c.raw[c.pos] !== "}") throw new ParseError(`expected } near ${JSON.stringify(c.raw.slice(c.pos, c.pos + 12))}`);
  c.pos += 1;
  return { tag: "units", units };
}

function decodeUnits(units: number[]): string {
  let out = "";
  let i = 0;
  while (i < units.length) {
    const code = units[i];
    if (code >= 0xd800 && code <= 0xdbff && i + 1 < units.length &&
        units[i + 1] >= 0xdc00 && units[i + 1] <= 0xdfff) {
      out += String.fromCodePoint(0x10000 + ((code - 0xd800) << 10) + (units[i + 1] - 0xdc00));
      i += 2;
    } else if (code >= 0xd800 && code <= 0xdfff) {
      out += "\u{FFFD}";
      i += 1;
    } else {
      out += String.fromCodePoint(code);
      i += 1;
    }
  }
  return out;
}

/** Adjacent literal text — including two adjacent string literals
 * each carrying half of a UTF-16 surrogate pair — concatenates. */
function mergeAdjacentText(elements: RawElement[]): Element[] {
  const merged: Element[] = [];
  let run: string[] = [];
  const flush = (): void => {
    if (run.length) { merged.push({ tag: "text", value: run.join("") }); run = []; }
  };
  for (const element of elements) {
    if (element.tag === "text") run.push(element.value ?? "");
    else if (element.tag === "units") run.push(decodeUnits(element.units));
    else { flush(); merged.push(element); }
  }
  flush();
  return merged;
}

function parseElements(c: Cursor, stop: "arm" | null): Element[] {
  const elements: RawElement[] = [];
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
  return mergeAdjacentText(elements);
}

function parsePlaceable(cursor: Cursor, stop: "arm" | null, outer: Cursor): RawElement {
  const c: Cursor = { ...cursor };
  skipPlaceableSpaces(c);
  if (c.raw[c.pos] === '"') {
    const literal = parseStringLiteral(c);
    outer.pos = c.pos;
    return literal;
  }
  if (c.raw[c.pos] && /[0-9-]/.test(c.raw[c.pos])) {
    const m = NUMBER.exec(c.raw.slice(c.pos));
    if (m) {
      outer.pos = c.pos + m[0].length;
      return { tag: "text", value: m[1] };
    }
  }
  if (c.raw[c.pos] === "$") {
    c.pos += 1;
    const name = ident(c);
    skipPlaceableSpaces(c);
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
    skipPlaceableSpaces(c);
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
    skipPlaceableSpaces(c);
    const defaultArm = c.raw[c.pos] === "*";
    if (defaultArm) c.pos += 1;
    if (c.raw[c.pos] !== "[") throw new ParseError(`selector arm expected near ${JSON.stringify(c.raw.slice(c.pos, c.pos + 12))}`);
    const close = c.raw.indexOf("]", c.pos + 1);
    if (close < 0) throw new ParseError("unclosed arm key");
    const key = c.raw.slice(c.pos + 1, close).trim();
    c.pos = close + 1;
    skipPlaceableSpaces(c);
    const elements = parseElements(c, "arm");
    variants.push([key, elements]);
    if (defaultArm) fallback = elements;
    skipPlaceableSpaces(c);
    if (c.raw[c.pos] === "}") { c.pos += 1; break; }
  }
  if (fallback === null) throw new ParseError("selector without default arm");
  return { variants, fallback, pos: c.pos };
}

/** Brace balance of the block so far, ignoring brace characters
 * inside string literals. */
function unbalanced(head: string, lines: string[]): boolean {
  let open = 0;
  let inString = false;
  for (const ch of [head, ...lines].join("\n")) {
    if (inString) {
      if (ch === '"') inString = false;
    } else if (ch === '"') inString = true;
    else if (ch === "{") open += 1;
    else if (ch === "}") open -= 1;
  }
  return open > 0;
}

interface Block {
  id: string;
  head: string;
  lines: string[];
}

/** A block closes into a Message when its joined pattern parses; a
 * pattern that fails to parse is Junk — the entry is dropped. */
function buildBlock(id: string, head: string, body: string[]): Message | null {
  const lines = [head, ...body];
  const indents = lines
    .filter((l) => l !== "")
    .map((l) => { const m = /^[ \t]+/.exec(l); return m ? m[0].length : 0; });
  const prefix = indents.length ? Math.min(...indents) : 0;
  const stripped = lines.map((l) => l.slice(prefix));
  while (stripped.length > 1 && isBlank(stripped[0])) stripped.shift();
  const joined = stripped.join("\n");
  try {
    return { id, pattern: parseElements({ raw: joined, pos: 0 }, null) };
  } catch (err) {
    if (err instanceof FluentError) return null;
    throw err;
  }
}

export function parse(source: string): Message[] {
  const lines = source.split(/\r\n|\r|\n/);
  if (lines.length > 1 && lines[lines.length - 1] === "") lines.pop();
  const messages: Message[] = [];
  let block: Block | null = null;
  const close = (): void => {
    if (!block) return;
    const built = buildBlock(block.id, block.head, block.lines);
    if (built) messages.push(built);
    block = null;
  };
  for (let i = 0; i < lines.length; i++) {
    const line = lines[i];
    const match = ID_LINE.exec(line);
    if (match) {
      close();
      block = { id: match[1], head: match[2], lines: [] };
    } else if (COMMENT.test(line) || (isBlank(line) && !block)) {
      close();
    } else if (isBlank(line)) {
      if (!block) continue;
      // Lookahead: the blank line is interior to the block when a
      // later line continues it (indented, or the pattern is still
      // unbalanced); otherwise the message ends here.
      let j = i + 1;
      while (j < lines.length && isBlank(lines[j])) j += 1;
      const nxt = j < lines.length ? lines[j] : null;
      if (nxt !== null && (/^[ \t]/.test(nxt) || unbalanced(block.head, block.lines))) {
        block.lines.push("");
      } else {
        close();
      }
    } else if (block && (/^[ \t]/.test(line) || unbalanced(block.head, block.lines))) {
      // Continuation: indented lines, and — while the pattern has
      // unbalanced braces — unindented lines too.
      block.lines.push(line);
    } else if (block) {
      // An unindented, brace-balanced line ends the block; the line
      // itself is junk outside any message.
      close();
    }
    // else: junk outside any message — consumed, parsing continues.
  }
  close();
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
