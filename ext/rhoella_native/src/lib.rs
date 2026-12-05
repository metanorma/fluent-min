//! The rhoella Rust core, bound for Ruby with magnus on rb-sys
//! (rhoella#31/#32). One engine implementation; byte-identity by
//! construction. Built with `cargo build --release` in this directory
//! (dev path); gem packaging via rake-compiler is the release slice.

use std::collections::HashMap;

use magnus::{function, prelude::*, Error, RModule, RString, Ruby};
use serde_json::{Map, Value};

fn core_error(ruby: &Ruby, error: rhoella::FluentError) -> Error {
    Error::new(
        ruby.exception_runtime_error(),
        format!("{}: {}", error.kind(), error),
    )
}

fn json_error(ruby: &Ruby, error: serde_json::Error) -> Error {
    Error::new(
        ruby.exception_runtime_error(),
        format!("ParseError: {error}"),
    )
}

fn object(pairs: Vec<(String, String)>) -> String {
    let mut map = Map::new();
    for (key, value) in pairs {
        map.insert(key, Value::String(value));
    }
    Value::Object(map).to_string()
}

// --- CLDR -----------------------------------------------------------------

fn release_inner() -> Result<String, Error> {
    let ruby = Ruby::get().expect("ruby initialized");
    rhoella::cldr_data::release().map_err(|e| core_error(&ruby, e))
}

fn locales_inner() -> Result<String, Error> {
    let ruby = Ruby::get().expect("ruby initialized");
    rhoella::cldr_data::locales()
        .map(|locales| Value::Array(locales.into_iter().map(Value::String).collect()).to_string())
        .map_err(|e| core_error(&ruby, e))
}

fn verify_inner() -> Result<bool, Error> {
    let ruby = Ruby::get().expect("ruby initialized");
    rhoella::cldr_data::verify().map_err(|e| core_error(&ruby, e))
}

fn plural_rules_inner(locale: String, plural_type: String) -> Result<Option<String>, Error> {
    let ruby = Ruby::get().expect("ruby initialized");
    match rhoella::cldr_data::plural_rules(&locale, &plural_type) {
        Ok(Some(pairs)) => Ok(Some(object(pairs))),
        Ok(None) => Ok(None),
        Err(e) => Err(core_error(&ruby, e)),
    }
}

fn plural_category_inner(
    number: String,
    locale: String,
    plural_type: String,
) -> Result<String, Error> {
    let ruby = Ruby::get().expect("ruby initialized");
    rhoella::plural_category(&number, &locale, &plural_type).map_err(|e| core_error(&ruby, e))
}

fn calendar_symbols_inner(locale: String) -> Result<Option<String>, Error> {
    let ruby = Ruby::get().expect("ruby initialized");
    rhoella::cldr_data::calendar_symbols(&locale)
        .map(|value| value.map(|v| v.to_string()))
        .map_err(|e| core_error(&ruby, e))
}

fn list_patterns_inner() -> Result<String, Error> {
    let ruby = Ruby::get().expect("ruby initialized");
    rhoella::cldr_data::list_patterns()
        .map(|value| value.to_string())
        .map_err(|e| core_error(&ruby, e))
}

fn list_inner(items: String, locale: String, conj: String, style: String) -> Result<String, Error> {
    let ruby = Ruby::get().expect("ruby initialized");
    let items: Vec<String> = serde_json::from_str(&items).map_err(|e| json_error(&ruby, e))?;
    let refs: Vec<&str> = items.iter().map(String::as_str).collect();
    rhoella::cldr_data::list(&refs, &locale, &conj, &style).map_err(|e| core_error(&ruby, e))
}

fn number_symbols_inner(locale: String) -> Result<Option<String>, Error> {
    let ruby = Ruby::get().expect("ruby initialized");
    rhoella::cldr_data::number_symbols(&locale)
        .map(|value| value.map(|v| v.to_string()))
        .map_err(|e| core_error(&ruby, e))
}

fn number_format_inner(locale: String) -> Result<Option<String>, Error> {
    let ruby = Ruby::get().expect("ruby initialized");
    rhoella::cldr_data::number_format(&locale)
        .map(|value| value.map(|v| v.to_string()))
        .map_err(|e| core_error(&ruby, e))
}

fn rbnf_inner(locale: String) -> Result<Option<String>, Error> {
    let ruby = Ruby::get().expect("ruby initialized");
    rhoella::cldr_data::rbnf(&locale)
        .map(|value| value.map(|v| v.to_string()))
        .map_err(|e| core_error(&ruby, e))
}

fn display_name_inner(code: String, locale: String, kind: String) -> Result<Option<String>, Error> {
    let ruby = Ruby::get().expect("ruby initialized");
    rhoella::cldr_data::display_name(&code, &locale, &kind).map_err(|e| core_error(&ruby, e))
}

fn spellout_inner(number: i64, locale: String, ruleset: String) -> Result<String, Error> {
    let ruby = Ruby::get().expect("ruby initialized");
    rhoella::spellout(number as i128, &locale, &ruleset).map_err(|e| core_error(&ruby, e))
}

fn ordinal_inner(number: i64, locale: String, ruleset: String) -> Result<String, Error> {
    let ruby = Ruby::get().expect("ruby initialized");
    rhoella::ordinal(number as i128, &locale, &ruleset).map_err(|e| core_error(&ruby, e))
}

fn set_data_dir_inner(path: Option<String>) {
    rhoella::cldr_data::set_data_dir(path.map(std::path::PathBuf::from));
}

fn load_data_dir_inner(path: String) -> Result<bool, Error> {
    let ruby = Ruby::get().expect("ruby initialized");
    rhoella::cldr_data::load_cldr_data(&path)
        .map(|_| true)
        .map_err(|e| core_error(&ruby, e))
}

// --- Collation ------------------------------------------------------------

fn collation_sort_key_inner(input: String, locale: Option<String>) -> Result<RString, Error> {
    let ruby = Ruby::get().expect("ruby initialized");
    rhoella::cldr_data::collation_sort_key(&input, locale.as_deref())
        .map(|bytes| ruby.str_from_slice(&bytes))
        .map_err(|e| core_error(&ruby, e))
}

fn collation_compare_inner(a: String, b: String, locale: Option<String>) -> Result<i8, Error> {
    let ruby = Ruby::get().expect("ruby initialized");
    use std::cmp::Ordering;
    rhoella::cldr_data::collation_compare(&a, &b, locale.as_deref())
        .map(|order| match order {
            Ordering::Less => -1,
            Ordering::Equal => 0,
            Ordering::Greater => 1,
        })
        .map_err(|e| core_error(&ruby, e))
}

// --- Fluent ---------------------------------------------------------------

/// Formats a raw pattern against a variable bag and an id → pattern
/// message map, through the Rust core's raw-pattern entry point.
fn format_with_options_inner(
    pattern: String,
    vars_json: String,
    messages_json: String,
    locale: String,
    use_isolating: bool,
) -> Result<String, Error> {
    let ruby = Ruby::get().expect("ruby initialized");
    let vars: HashMap<String, String> =
        serde_json::from_str(&vars_json).map_err(|e| json_error(&ruby, e))?;
    let raw: HashMap<String, String> =
        serde_json::from_str(&messages_json).map_err(|e| json_error(&ruby, e))?;

    let mut resource = String::new();
    for (id, value) in &raw {
        resource.push_str(id);
        resource.push_str(" = ");
        let indented = value
            .lines()
            .enumerate()
            .map(|(index, line)| {
                if index == 0 {
                    line.to_string()
                } else {
                    format!("    {line}")
                }
            })
            .collect::<Vec<_>>()
            .join("\n");
        resource.push_str(&indented);
        resource.push('\n');
    }

    let parsed = rhoella::parse(&resource).map_err(|e| core_error(&ruby, e))?;
    let messages: HashMap<String, rhoella::Message> = parsed
        .into_iter()
        .map(|message| (message.id.clone(), message))
        .collect();

    rhoella::format_with_options(&pattern, &vars, &messages, &locale, use_isolating)
        .map_err(|e| core_error(&ruby, e))
}

fn format_inner(pattern: String, vars_json: String, messages_json: String) -> Result<String, Error> {
    format_with_options_inner(pattern, vars_json, messages_json, "en-US".to_string(), false)
}

fn format_with_locale_inner(
    pattern: String,
    vars_json: String,
    messages_json: String,
    locale: String,
) -> Result<String, Error> {
    format_with_options_inner(pattern, vars_json, messages_json, locale, false)
}

#[magnus::init]
fn init(ruby: &Ruby) -> Result<(), Error> {
    let module = ruby.define_module("RhoellaNative")?;

    let cldr: RModule = module.define_module("Cldr")?;
    cldr.define_module_function("release", function!(release_inner, 0))?;
    cldr.define_module_function("locales", function!(locales_inner, 0))?;
    cldr.define_module_function("verify", function!(verify_inner, 0))?;
    cldr.define_module_function("plural_rules", function!(plural_rules_inner, 2))?;
    cldr.define_module_function("plural_category", function!(plural_category_inner, 3))?;
    cldr.define_module_function("calendar_symbols", function!(calendar_symbols_inner, 1))?;
    cldr.define_module_function("list_patterns", function!(list_patterns_inner, 0))?;
    cldr.define_module_function("list", function!(list_inner, 4))?;
    cldr.define_module_function("number_symbols", function!(number_symbols_inner, 1))?;
    cldr.define_module_function("number_format", function!(number_format_inner, 1))?;
    cldr.define_module_function("rbnf", function!(rbnf_inner, 1))?;
    cldr.define_module_function("display_name", function!(display_name_inner, 3))?;
    cldr.define_module_function("spellout", function!(spellout_inner, 3))?;
    cldr.define_module_function("ordinal", function!(ordinal_inner, 3))?;
    cldr.define_module_function("set_data_dir", function!(set_data_dir_inner, 1))?;
    cldr.define_module_function("load_data_dir", function!(load_data_dir_inner, 1))?;

    let collation: RModule = module.define_module("Collation")?;
    collation.define_module_function("sort_key", function!(collation_sort_key_inner, 2))?;
    collation.define_module_function("compare", function!(collation_compare_inner, 3))?;

    let fluent: RModule = module.define_module("Fluent")?;
    fluent.define_module_function("format", function!(format_inner, 3))?;
    fluent.define_module_function("format_with_locale", function!(format_with_locale_inner, 4))?;
    fluent.define_module_function("format_with_options", function!(format_with_options_inner, 5))?;

    Ok(())
}
