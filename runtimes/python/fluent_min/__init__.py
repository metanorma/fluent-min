"""fluent-min: minimal Fluent (FTL) engine for Metanorma (Python port).

Conformance contract: vectors/ in the repository root — the Ruby
reference (reference/ruby/fluent_min.rb) is the arbiter that generated
the expected resolutions.

Supported syntax (the Fluent subset Metanorma needs):
* messages ``id = pattern`` (ids ``[A-Za-z][A-Za-z0-9_-]*``, terms with
  a leading ``-``)
* multiline patterns: indented continuation lines, common indent
  stripped, joined with newlines
* placeables: ``{ $var }``, message references ``{ id }`` / ``{ -term }``,
  selectors ``{ $var -> [key] pattern ... *[other] pattern }`` with
  exact string matching and a mandatory default arm
* escapes in text: ``\\{``, ``\\}`` and ``\\\\``

Fluent semantics preserved: a missing variable renders as its own
literal ``{ name }``; references resolve with the same variable bag;
resolution depth is bounded and cycles raise.
"""
from __future__ import annotations

import re
from dataclasses import dataclass, field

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
    return elements, pos


def _skip_spaces(raw, pos):
    while pos < len(raw) and raw[pos] in " \t":
        pos += 1
    return pos


def _skip_spaces_and_newlines(raw, pos):
    while pos < len(raw) and raw[pos] in " \t\n":
        pos += 1
    return pos


def _parse_placeable(raw: str, pos: int, stop: str | None):
    pos = _skip_spaces(raw, pos)
    if pos < len(raw) and raw[pos] == "$":
        pos += 1
        match = IDENT.match(raw, pos)
        if not match:
            raise ParseError(f"identifier expected near {raw[pos:pos + 12]!r}")
        name = match.group(0)
        pos = match.end()
        pos = _skip_spaces(raw, pos)
        if raw[pos:pos + 2] == "->":
            pattern, pos = _parse_select(raw, pos + 2)
            return ("select", name, pattern[0], pattern[1]), pos
        if pos >= len(raw) or raw[pos] != "}":
            raise ParseError(f"expected }} near {raw[pos:pos + 12]!r}")
        return ("var", name), pos + 1
    match = IDENT.match(raw, pos)
    if match:
        name = match.group(0)
        pos = _skip_spaces(raw, match.end())
        if pos >= len(raw) or raw[pos] != "}":
            raise ParseError(f"expected }} near {raw[pos:pos + 12]!r}")
        return ("ref", name), pos + 1
    raise ParseError(f"unsupported placeable near {raw[pos:pos + 12]!r}")


def _parse_select(raw: str, pos: int):
    variants: list[tuple[str, list]] = []
    default = None
    while True:
        pos = _skip_spaces_and_newlines(raw, pos)
        default_arm = pos < len(raw) and raw[pos] == "*"
        if default_arm:
            pos += 1
        if pos >= len(raw) or raw[pos] != "[":
            raise ParseError(f"selector arm expected near {raw[pos:pos + 12]!r}")
        close = raw.find("]", pos + 1)
        if close < 0:
            raise ParseError("unclosed arm key")
        key = raw[pos + 1:close].strip()
        pos = _skip_spaces(raw, close + 1)
        elements, pos = _parse_elements(raw, pos, "arm")
        variants.append((key, elements))
        if default_arm:
            default = elements
        pos = _skip_spaces_and_newlines(raw, pos)
        if pos < len(raw) and raw[pos] == "}":
            break
        if pos >= len(raw):
            raise ParseError("selector without default arm" if default is None
                             else "unclosed selector")
    if default is None:
        raise ParseError("selector without default arm")
    return (variants, default), pos + 1


def parse(source: str) -> list[Message]:
    messages: list[Message] = []
    current: Message | None = None
    indents: list[str] = []
    for line in source.replace("\r\n", "\n").replace("\r", "\n").split("\n"):
        match = ID_LINE.match(line)
        if match:
            if current:
                messages.append(_build(current, indents))
            current = Message(id=match.group(1), pattern=[match.group(2)])
            indents = []
        elif COMMENT.match(line) or not line.strip():
            if current:
                messages.append(_build(current, indents))
            current = None
        elif current is not None and line[:1] in " \t":
            indents.append(line)
        elif current is not None:
            raise ParseError(
                f"unindented continuation for {current.id!r}: {line!r}")
        elif line.strip():
            raise ParseError(f"line outside any message: {line!r}")
    if current:
        messages.append(_build(current, indents))
    return messages


def _build(message: Message, indents: list[str]) -> Message:
    raw = message.pattern[0]
    if indents:
        prefix = min(len(line) - len(line.lstrip(" \t")) for line in indents)
        lines = [line[prefix:] for line in indents]
        raw = "\n".join(lines) if not raw.strip() else \
            "\n".join([raw] + lines)
    elements, _ = _parse_elements(raw, 0, None)
    return Message(id=message.id, pattern=elements)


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
