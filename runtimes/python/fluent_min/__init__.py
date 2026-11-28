"""fluent-min: minimal Fluent (FTL) engine for Metanorma (Python port).

Conformance contract: testsuite/ in the repository root — the Ruby
reference (reference/ruby/fluent_min.rb) is the arbiter that generated
the expected resolutions and the upstream classification manifest.

Supported syntax (the Fluent subset Metanorma needs):
* messages ``id = pattern`` (ids ``[A-Za-z][A-Za-z0-9_-]*``, terms with
  a leading ``-``)
* multiline patterns: continuation lines indented relative to the id
  line; the common indent is stripped and lines join with ``\\n`` — and
  while the pattern has unbalanced braces, any line at all continues
  the block (a placeable stays open across unindented lines)
* placeables: ``{ $var }``, message references ``{ id }`` / ``{ -term }``,
  string literals ``{"text"}`` (with ``\\uXXXX``, ``\\"`` and ``\\\\``
  escapes), number literals ``{1.5}``, and selectors
  ``{ $var -> [key] pattern ... *[other] pattern }`` with exact string
  matching and a mandatory default arm. Placeable interiors skip
  newlines: a placeable may span lines.
* escapes in text: ``\\{``, ``\\}`` and ``\\\\``

Parser v2 semantics (spec-shaped line machine with junk recovery):
line terminators are CR, LF and CRLF. A message block ends at a
comment or an id line; an unindented, brace-balanced line ends the
block and is junk outside any message; junk is consumed silently and
parsing continues. Entries whose joined pattern fails to parse are
dropped. String literals decode as UTF-16 code units — a surrogate
pair may straddle two adjacent string literals, and lone surrogates
decode to U+FFFD.

Fluent semantics preserved: a missing variable renders as its own
literal ``{ name }``; references resolve with the same variable bag;
resolution depth is bounded and cycles raise.
"""
from __future__ import annotations

import re
from dataclasses import dataclass

MAX_DEPTH = 5


class Error(Exception):
    pass


class ParseError(Error):
    pass


class ResolutionError(Error):
    pass


@dataclass
class Message:
    id: str
    pattern: list


# AST elements: ("text", str) | ("var", str) | ("ref", str) |
# ("select", var_name, [(key, pattern)], default_pattern)
ID_LINE = re.compile(r"\A(-?[A-Za-z][A-Za-z0-9_-]*)[ \t]*=[ \t]?(.*)\Z")
COMMENT = re.compile(r"\A(#|##|###)")
IDENT = re.compile(r"[A-Za-z-][A-Za-z0-9_-]*")
NUMBER = re.compile(r"(-?[0-9]+(?:\.[0-9]+)?)[ \t\n]*\}")
HEX4 = re.compile(r"[0-9A-Fa-f]{4}\Z")
BLANK_CHARS = " \t\n\x0b\x0c\r\x00"


def _is_blank(line: str) -> bool:
    return not line.strip(BLANK_CHARS)


def _parse_elements(raw: str, pos: int, stop: str | None):
    elements: list = []
    buffer: list[str] = []
    while pos < len(raw):
        if stop == "arm":
            scan = pos
            while scan < len(raw) and raw[scan] in " \t\n":
                scan += 1
            if scan < len(raw) and raw[scan] in "*[}":
                pos = scan
                break
        char = raw[pos]
        if char == "{":
            if buffer:
                elements.append(("text", "".join(buffer)))
                buffer = []
            element, pos = _parse_placeable(raw, pos + 1, stop)
            elements.append(element)
        elif char == "\\" and pos + 1 < len(raw) and raw[pos + 1] in "{}\\":
            buffer.append(raw[pos + 1])
            pos += 2
        else:
            buffer.append(char)
            pos += 1
    if buffer:
        elements.append(("text", "".join(buffer)))
    return _merge_adjacent_text(elements), pos


def _merge_adjacent_text(elements):
    """Adjacent literal text — including two adjacent string literals
    each carrying half of a UTF-16 surrogate pair — concatenates."""
    merged: list = []
    run: list[str] = []
    for element in elements:
        if element[0] == "text":
            run.append(element[1])
        elif element[0] == "units":
            run.append(_decode_units(element[1]))
        else:
            if run:
                merged.append(("text", "".join(run)))
                run = []
            merged.append(element)
    if run:
        merged.append(("text", "".join(run)))
    return merged


def _decode_units(units: list[int]) -> str:
    out: list[str] = []
    i = 0
    while i < len(units):
        code = units[i]
        if 0xD800 <= code <= 0xDBFF and i + 1 < len(units) and \
                0xDC00 <= units[i + 1] <= 0xDFFF:
            out.append(chr(0x10000 + ((code - 0xD800) << 10) +
                           (units[i + 1] - 0xDC00)))
            i += 2
        elif 0xD800 <= code <= 0xDFFF:
            out.append("�")
            i += 1
        else:
            out.append(chr(code))
            i += 1
    return "".join(out)


def _skip_placeable_spaces(raw, pos):
    while pos < len(raw) and raw[pos] in " \t\n":
        pos += 1
    return pos


def _parse_placeable(raw: str, pos: int, stop: str | None):
    pos = _skip_placeable_spaces(raw, pos)
    if pos < len(raw) and raw[pos] == '"':
        return _parse_string_literal(raw, pos)
    if pos < len(raw) and raw[pos] in "0123456789-":
        number = NUMBER.match(raw, pos)
        if number:
            return ("text", number.group(1)), number.end()
    if pos < len(raw) and raw[pos] == "$":
        pos += 1
        match = IDENT.match(raw, pos)
        if not match:
            raise ParseError(f"identifier expected near {raw[pos:pos + 12]!r}")
        name = match.group(0)
        pos = _skip_placeable_spaces(raw, match.end())
        if raw[pos:pos + 2] == "->":
            (variants, default), pos = _parse_select(raw, pos + 2)
            return ("select", name, variants, default), pos
        if pos >= len(raw) or raw[pos] != "}":
            raise ParseError(f"expected }} near {raw[pos:pos + 12]!r}")
        return ("var", name), pos + 1
    match = IDENT.match(raw, pos)
    if match:
        name = match.group(0)
        pos = _skip_placeable_spaces(raw, match.end())
        if pos >= len(raw) or raw[pos] != "}":
            raise ParseError(f"expected }} near {raw[pos:pos + 12]!r}")
        return ("ref", name), pos + 1
    raise ParseError(f"unsupported placeable near {raw[pos:pos + 12]!r}")


def _parse_string_literal(raw: str, pos: int):
    """String literals decode as UTF-16 code units — a surrogate pair
    may straddle two adjacent literals, so the literal keeps its units
    and adjacent text merges after."""
    pos += 1
    units: list[int] = []
    while True:
        if pos >= len(raw):
            raise ParseError("unterminated string literal")
        char = raw[pos]
        if char == '"':
            pos += 1
            break
        if char == "\\":
            esc = raw[pos + 1] if pos + 1 < len(raw) else ""
            if esc == "u":
                hexdigits = raw[pos + 2:pos + 6]
                if not re.match(r"[0-9A-Fa-f]{4}\Z", hexdigits):
                    raise ParseError("bad unicode escape")
                units.append(int(hexdigits, 16))
                pos += 6
            elif esc and esc in "{}\\\"":
                units.append(ord(esc))
                pos += 2
            else:
                raise ParseError("bad escape in string literal")
        else:
            units.append(ord(char))
            pos += 1
    pos = _skip_placeable_spaces(raw, pos)
    if pos >= len(raw) or raw[pos] != "}":
        raise ParseError(f"expected }} near {raw[pos:pos + 12]!r}")
    return ("units", units), pos + 1


def _parse_select(raw: str, pos: int):
    variants: list[tuple[str, list]] = []
    default = None
    while True:
        pos = _skip_placeable_spaces(raw, pos)
        default_arm = pos < len(raw) and raw[pos] == "*"
        if default_arm:
            pos += 1
        if pos >= len(raw) or raw[pos] != "[":
            raise ParseError(f"selector arm expected near {raw[pos:pos + 12]!r}")
        close = raw.find("]", pos + 1)
        if close < 0:
            raise ParseError("unclosed arm key")
        key = raw[pos + 1:close].strip()
        pos = _skip_placeable_spaces(raw, close + 1)
        elements, pos = _parse_elements(raw, pos, "arm")
        variants.append((key, elements))
        if default_arm:
            default = elements
        pos = _skip_placeable_spaces(raw, pos)
        if pos < len(raw) and raw[pos] == "}":
            break
    if default is None:
        raise ParseError("selector without default arm")
    return (variants, default), pos + 1


def _unbalanced(head: str, body: list[str]) -> bool:
    raw = "\n".join([head] + body)
    open_count = 0
    in_string = False
    for ch in raw:
        if in_string:
            if ch == '"':
                in_string = False
        elif ch == '"':
            in_string = True
        elif ch == "{":
            open_count += 1
        elif ch == "}":
            open_count -= 1
    return open_count > 0


def _build(message_id: str, head: str, body: list[str]) -> Message:
    lines = [head] + body
    indents = []
    for line in lines:
        if line == "":
            continue
        match = re.match(r"[ \t]+", line)
        indents.append(len(match.group()) if match else 0)
    prefix = min(indents) if indents else 0
    stripped = [line[prefix:] for line in lines]
    while len(stripped) > 1 and _is_blank(stripped[0]):
        stripped.pop(0)
    joined = "\n".join(stripped)
    elements, _ = _parse_elements(joined, 0, None)
    return Message(id=message_id, pattern=elements)


def parse(source: str) -> list[Message]:
    """Parser v2: spec-shaped line machine with junk recovery. Line
    terminators are CR, LF and CRLF; junk is consumed silently and
    parsing continues; entries whose joined pattern fails to parse are
    dropped."""
    lines = re.split(r"\r\n|\r|\n", source)
    if len(lines) > 1 and lines[-1] == "":
        lines.pop()
    messages: list[Message] = []
    block: tuple[str, str, list[str]] | None = None

    def close():
        nonlocal block
        if block is None:
            return
        try:
            messages.append(_build(block[0], block[1], block[2]))
        except Error:
            pass
        block = None

    for i, line in enumerate(lines):
        match = ID_LINE.match(line)
        if match:
            close()
            block = (match.group(1), match.group(2), [])
        elif COMMENT.match(line) or (line.strip(BLANK_CHARS) == "" and block is None):
            close()
        elif line.strip(BLANK_CHARS) == "":
            if block is None:
                continue
            # Lookahead: the blank line is interior to the block when a
            # later line continues it (indented, or the pattern is
            # still unbalanced); otherwise the message ends here.
            j = i + 1
            while j < len(lines) and lines[j].strip(BLANK_CHARS) == "":
                j += 1
            nxt = lines[j] if j < len(lines) else None
            if nxt is not None and (nxt[:1] in " \t" or _unbalanced(block[1], block[2])):
                block[2].append("")
            else:
                close()
        elif block is not None and (line[:1] in " \t" or _unbalanced(block[1], block[2])):
            # Continuation: indented lines, and — while the pattern has
            # unbalanced braces — unindented lines too.
            block[2].append(line)
        elif block is not None:
            # An unindented, brace-balanced line ends the block; the
            # line itself is junk outside any message.
            close()
        # else: junk outside any message — consumed, parsing continues.
    close()
    return messages


class Bundle:
    def __init__(self):
        self.messages: dict[str, Message] = {}

    def add_resource(self, source: str) -> "Bundle":
        for message in parse(source):
            self.messages[message.id] = message
        return self

    def format(self, message_id: str, variables: dict | None = None) -> str:
        message = self.messages.get(message_id)
        if message is None:
            raise ResolutionError(f"unknown message {message_id!r}")
        return _format(self.messages, message.pattern, variables or {}, 0)


def _format(messages, elements, variables, depth):
    if depth > MAX_DEPTH:
        raise ResolutionError("message nesting too deep")
    out = []
    for element in elements:
        tag = element[0]
        if tag == "text":
            out.append(element[1])
        elif tag == "var":
            value = variables.get(element[1])
            out.append("{%s}" % element[1] if value is None else str(value))
        elif tag == "ref":
            message = messages.get(element[1])
            if message is None:
                raise ResolutionError(
                    f"reference to unknown message {element[1]!r}")
            out.append(_format(messages, message.pattern, variables,
                               depth + 1))
        else:
            _, name, variants, default = element
            value = variables.get(name)
            selector = "{%s}" % name if value is None else str(value)
            arm = next((p for k, p in variants if k == selector), default)
            out.append(_format(messages, arm, variables, depth + 1))
    return "".join(out)
