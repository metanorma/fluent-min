//! fluent-min: minimal Fluent (FTL) engine for Metanorma (Rust port).
//!
//! Conformance contract: vectors/ in the repository root — the Ruby
//! reference generated the expected resolutions.
//!
//! Supported syntax: messages `id = pattern` (terms with a leading
//! `-`), indented multiline continuation, placeables `{ $var }` /
//! `{ id }` / `{ -term }`, selectors with exact matching and a
//! mandatory default arm, escapes `\{` `\}` `\\`. A missing variable
//! renders as its own literal `{ name }`; resolution depth is bounded
//! and cycles raise.

use std::collections::HashMap;

pub const MAX_DEPTH: usize = 5;

#[derive(Debug, Clone)]
pub enum FluentError {
    Parse(String),
    Resolution(String),
}

impl std::fmt::Display for FluentError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            FluentError::Parse(m) => write!(f, "ParseError: {m}"),
            FluentError::Resolution(m) => write!(f, "ResolutionError: {m}"),
        }
    }
}

impl std::error::Error for FluentError {}

impl FluentError {
    pub fn kind(&self) -> &'static str {
        match self {
            FluentError::Parse(_) => "ParseError",
            FluentError::Resolution(_) => "ResolutionError",
        }
    }
}

#[derive(Debug, Clone)]
pub enum Element {
    Text(String),
    Var(String),
    Ref(String),
    Select {
        var: String,
        variants: Vec<(String, Vec<Element>)>,
        fallback: Vec<Element>,
    },
}

#[derive(Debug, Clone)]
pub struct Message {
    pub id: String,
    pub pattern: Vec<Element>,
}

#[derive(Debug, Default, Clone)]
pub struct Bundle {
    messages: HashMap<String, Message>,
}

fn skip_spaces(raw: &[u8], mut pos: usize) -> usize {
    while pos < raw.len() && (raw[pos] == b' ' || raw[pos] == b'\t') {
        pos += 1;
    }
    pos
}

fn skip_spaces_and_newlines(raw: &[u8], mut pos: usize) -> usize {
    while pos < raw.len() && (raw[pos] == b' ' || raw[pos] == b'\t' || raw[pos] == b'\n') {
        pos += 1;
    }
    pos
}

fn ident(raw: &[u8], pos: &mut usize) -> Result<String, FluentError> {
    let start = *pos;
    let mut i = start;
    if i < raw.len() && (raw[i].is_ascii_alphabetic() || raw[i] == b'-') {
        i += 1;
        while i < raw.len() && (raw[i].is_ascii_alphanumeric() || raw[i] == b'_' || raw[i] == b'-') {
            i += 1;
        }
        if i == start + 1 && !raw[start].is_ascii_alphabetic() && raw[start] != b'-' {
            // single "-" or digit-only id head is not an identifier
        }
        if raw[start].is_ascii_alphabetic() || raw[start] == b'-' {
            *pos = i;
            return Ok(String::from_utf8_lossy(&raw[start..i]).into_owned());
        }
    }
    Err(FluentError::Parse(format!(
        "identifier expected near {:?}",
        String::from_utf8_lossy(&raw[*pos..(*pos + 12).min(raw.len())])
    )))
}

fn parse_elements(raw: &[u8], pos: &mut usize, stop_arm: bool) -> Result<Vec<Element>, FluentError> {
    let mut elements = Vec::new();
    let mut buffer = String::new();
    while *pos < raw.len() {
        if stop_arm {
            let mut scan = *pos;
            while scan < raw.len() && (raw[scan] == b' ' || raw[scan] == b'\t' || raw[scan] == b'\n') {
                scan += 1;
            }
            if scan < raw.len() && (raw[scan] == b'*' || raw[scan] == b'[' || raw[scan] == b'}') {
                *pos = scan;
                break;
            }
        }
        let ch = raw[*pos];
        if ch == b'{' {
            if !buffer.is_empty() {
                elements.push(Element::Text(std::mem::take(&mut buffer)));
            }
            *pos += 1;
            let element = parse_placeable(raw, pos)?;
            elements.push(element);
        } else if ch == b'\\' && *pos + 1 < raw.len() && matches!(raw[*pos + 1], b'{' | b'}' | b'\\') {
            buffer.push(raw[*pos + 1] as char);
            *pos += 2;
        } else {
            let ch_len = utf8_len(raw[*pos]);
            buffer.push_str(&String::from_utf8_lossy(&raw[*pos..(*pos + ch_len).min(raw.len())]));
            *pos += ch_len;
        }
    }
    if !buffer.is_empty() {
        elements.push(Element::Text(buffer));
    }
    Ok(elements)
}

fn utf8_len(byte: u8) -> usize {
    match byte {
        0x00..=0x7F => 1,
        0xC0..=0xDF => 2,
        0xE0..=0xEF => 3,
        _ => 4,
    }
}

fn parse_placeable(raw: &[u8], pos: &mut usize) -> Result<Element, FluentError> {
    *pos = skip_spaces(raw, *pos);
    if *pos < raw.len() && raw[*pos] == b'$' {
        *pos += 1;
        let name = ident(raw, pos)?;
        *pos = skip_spaces(raw, *pos);
        if raw.get(*pos..=*pos + 1) == Some(b"->") {
            *pos += 2;
            return parse_select(raw, pos, name);
        }
        if *pos >= raw.len() || raw[*pos] != b'}' {
            return Err(FluentError::Parse(format!(
                "expected }} near {:?}",
                String::from_utf8_lossy(&raw[*pos..(*pos + 12).min(raw.len())])
            )));
        }
        *pos += 1;
        return Ok(Element::Var(name));
    }
    if *pos < raw.len() && (raw[*pos].is_ascii_alphabetic() || raw[*pos] == b'-') {
        let name = ident(raw, pos)?;
        *pos = skip_spaces(raw, *pos);
        if *pos >= raw.len() || raw[*pos] != b'}' {
            return Err(FluentError::Parse(format!(
                "expected }} near {:?}",
                String::from_utf8_lossy(&raw[*pos..(*pos + 12).min(raw.len())])
            )));
        }
        *pos += 1;
        return Ok(Element::Ref(name));
    }
    Err(FluentError::Parse(format!(
        "unsupported placeable near {:?}",
        String::from_utf8_lossy(&raw[*pos..(*pos + 12).min(raw.len())])
    )))
}

fn parse_select(
    raw: &[u8],
    pos: &mut usize,
    name: String,
) -> Result<Element, FluentError> {
    let mut variants: Vec<(String, Vec<Element>)> = Vec::new();
    let mut fallback: Option<Vec<Element>> = None;
    loop {
        *pos = skip_spaces_and_newlines(raw, *pos);
        let default_arm = *pos < raw.len() && raw[*pos] == b'*';
        if default_arm {
            *pos += 1;
        }
        if *pos >= raw.len() || raw[*pos] != b'[' {
            return Err(FluentError::Parse(format!(
                "selector arm expected near {:?}",
                String::from_utf8_lossy(&raw[*pos..(*pos + 12).min(raw.len())])
            )));
        }
        let close = raw[*pos + 1..]
            .iter()
            .position(|b| *b == b']')
            .map(|i| i + *pos + 1)
            .ok_or_else(|| FluentError::Parse("unclosed arm key".into()))?;
        let key = String::from_utf8_lossy(&raw[*pos + 1..close]).trim().to_string();
        *pos = skip_spaces(raw, close + 1);
        let elements = parse_elements(raw, pos, true)?;
        variants.push((key, elements.clone()));
        if default_arm {
            fallback = Some(elements);
        }
        *pos = skip_spaces_and_newlines(raw, *pos);
        if *pos < raw.len() && raw[*pos] == b'}' {
            *pos += 1;
            break;
        }
        if *pos >= raw.len() {
            return Err(FluentError::Parse(
                if fallback.is_none() {
                    "selector without default arm".into()
                } else {
                    "unclosed selector".into()
                },
            ));
        }
    }
    match fallback {
        Some(fallback) => Ok(Element::Select { var: name, variants, fallback }),
        None => Err(FluentError::Parse("selector without default arm".into())),
    }
}

fn build(id: String, inline: &str, indents: &[String]) -> Result<Message, FluentError> {
    let raw = if indents.is_empty() {
        inline.to_string()
    } else {
        let prefix = indents
            .iter()
            .map(|l| l.len() - l.trim_start_matches([' ', '\t']).len())
            .min()
            .unwrap_or(0);
        let lines: Vec<String> = indents.iter().map(|l| l[prefix..].to_string()).collect();
        if inline.trim().is_empty() {
            lines.join("\n")
        } else {
            let mut all = vec![inline.to_string()];
            all.extend(lines);
            all.join("\n")
        }
    };
    let bytes = raw.into_bytes();
    let mut pos = 0;
    let pattern = parse_elements(&bytes, &mut pos, false)?;
    Ok(Message { id, pattern })
}

fn id_line(line: &str) -> Option<(String, &str)> {
    let bytes = line.as_bytes();
    let mut i = 0;
    if i < bytes.len() && bytes[i] == b'-' {
        i += 1;
    }
    if i >= bytes.len() || !bytes[i].is_ascii_alphabetic() {
        return None;
    }
    i += 1;
    while i < bytes.len() && (bytes[i].is_ascii_alphanumeric() || bytes[i] == b'_' || bytes[i] == b'-') {
        i += 1;
    }
    let mut j = i;
    while j < bytes.len() && (bytes[j] == b' ' || bytes[j] == b'\t') {
        j += 1;
    }
    if j < bytes.len() && bytes[j] == b'=' {
        let mut k = j + 1;
        if k < bytes.len() && (bytes[k] == b' ' || bytes[k] == b'\t') {
            k += 1;
        }
        return Some((line[..i].to_string(), &line[k..]));
    }
    None
}

pub fn parse(source: &str) -> Result<Vec<Message>, FluentError> {
    let mut messages = Vec::new();
    let mut current: Option<(String, String, Vec<String>)> = None;
    for line in source.replace("\r\n", "\n").replace('\r', "\n").split('\n') {
        let line = line.to_string();
        if let Some((id, inline)) = id_line(&line) {
            if let Some((id, inline, indents)) = current.take() {
                messages.push(build(id, &inline, &indents)?);
            }
            current = Some((id, inline.to_string(), Vec::new()));
        } else if line.starts_with('#') || line.trim().is_empty() {
            if let Some((id, inline, indents)) = current.take() {
                messages.push(build(id, &inline, &indents)?);
            }
        } else if current.is_some() && (line.starts_with(' ') || line.starts_with('\t')) {
            current.as_mut().unwrap().2.push(line);
        } else if current.is_some() {
            return Err(FluentError::Parse(format!(
                "unindented continuation: {line:?}"
            )));
        } else if !line.trim().is_empty() {
            return Err(FluentError::Parse(format!("line outside any message: {line:?}")));
        }
    }
    if let Some((id, inline, indents)) = current {
        messages.push(build(id, &inline, &indents)?);
    }
    Ok(messages)
}

impl Bundle {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn add_resource(&mut self, source: &str) -> Result<&mut Self, FluentError> {
        for message in parse(source)? {
            self.messages.insert(message.id.clone(), message);
        }
        Ok(self)
    }

    pub fn format(&self, id: &str, vars: &HashMap<String, String>) -> Result<String, FluentError> {
        let message = self
            .messages
            .get(id)
            .ok_or_else(|| FluentError::Resolution(format!("unknown message {id:?}")))?;
        let mut out = String::new();
        format_pattern(&self.messages, &message.pattern, vars, 0, &mut out)?;
        Ok(out)
    }
}

fn var_string(vars: &HashMap<String, String>, name: &str) -> String {
    match vars.get(name) {
        Some(v) => v.clone(),
        None => format!("{{{name}}}"),
    }
}

fn format_pattern(
    messages: &HashMap<String, Message>,
    elements: &[Element],
    vars: &HashMap<String, String>,
    depth: usize,
    out: &mut String,
) -> Result<(), FluentError> {
    if depth > MAX_DEPTH {
        return Err(FluentError::Resolution("message nesting too deep".into()));
    }
    for element in elements {
        match element {
            Element::Text(text) => out.push_str(text),
            Element::Var(name) => out.push_str(&var_string(vars, name)),
            Element::Ref(id) => {
                let message = messages
                    .get(id)
                    .ok_or_else(|| FluentError::Resolution(format!("reference to unknown message {id:?}")))?;
                format_pattern(messages, &message.pattern, vars, depth + 1, out)?;
            }
            Element::Select { var, variants, fallback } => {
                let selector = var_string(vars, var);
                let arm = variants.iter().find(|(key, _)| *key == selector);
                format_pattern(messages, arm.map(|(_, p)| p).unwrap_or(fallback), vars, depth + 1, out)?;
            }
        }
    }
    Ok(())
}
