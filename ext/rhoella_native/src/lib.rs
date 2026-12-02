//! The rhoella Rust core, bound for Ruby (magnus on rb-sys) —
//! rhoella#31/#32. One engine implementation; byte-identity by
//! construction. Built with `cargo build --release` in this directory
//! (dev path); gem packaging via rake-compiler is the release slice.

use magnus::{function, prelude::*, Error, RModule, Ruby};

fn render_number_inner(
    value: String,
    profile: String,
    format: Option<String>,
    lang: String,
) -> Result<String, Error> {
    rhoella::render_number(&value, &profile, format.as_deref(), &lang).map_err(|e| {
        let ruby = Ruby::get().expect("ruby initialized");
        Error::new(
            ruby.exception_runtime_error(),
            format!("{}: {}", e.kind(), e),
        )
    })
}

fn set_profiles_data_dir_inner(path: String) {
    rhoella::set_profiles_data_dir(std::path::Path::new(&path));
}

fn render_number_delta_inner(
    value: String,
    profile: String,
    format: Option<String>,
    lang: String,
    delta_yaml: String,
) -> Result<String, Error> {
    rhoella::render_number_delta(&value, &profile, format.as_deref(), &lang, &delta_yaml).map_err(|e| {
        let ruby = Ruby::get().expect("ruby initialized");
        Error::new(
            ruby.exception_runtime_error(),
            format!("{}: {}", e.kind(), e),
        )
    })
}

fn collation_sort_key_inner(input: String) -> Result<Vec<u8>, Error> {
    rhoella::cldr_data::collation_sort_key(&input).map_err(|e| {
        let ruby = Ruby::get().expect("ruby initialized");
        Error::new(
            ruby.exception_runtime_error(),
            format!("{}: {}", e.kind(), e),
        )
    })
}

fn collation_compare_inner(a: String, b: String) -> Result<String, Error> {
    use std::cmp::Ordering;
    let order = rhoella::cldr_data::collation_compare(&a, &b).map_err(|e| {
        let ruby = Ruby::get().expect("ruby initialized");
        Error::new(
            ruby.exception_runtime_error(),
            format!("{}: {}", e.kind(), e),
        )
    })?;
    Ok(match order {
        Ordering::Less => "less".to_string(),
        Ordering::Equal => "equal".to_string(),
        Ordering::Greater => "greater".to_string(),
    })
}

fn set_cldr_data_dir_inner(path: String) {
    rhoella::cldr_data::set_data_dir(Some(std::path::PathBuf::from(path)));
}

#[magnus::init]
fn init(ruby: &Ruby) -> Result<(), Error> {
    let module = ruby.define_module("RhoellaNative")?;
    let profiles: RModule = module.define_module("Profiles")?;
    profiles.define_module_function(
        "render_number",
        function!(render_number_inner, 4),
    )?;
    profiles.define_module_function(
        "set_profiles_data_dir",
        function!(set_profiles_data_dir_inner, 1),
    )?;
    profiles.define_module_function(
        "render_number_delta",
        function!(render_number_delta_inner, 5),
    )?;
    let collation: RModule = module.define_module("Collation")?;
    collation.define_module_function(
        "collation_sort_key",
        function!(collation_sort_key_inner, 1),
    )?;
    collation.define_module_function(
        "collation_compare",
        function!(collation_compare_inner, 2),
    )?;
    collation.define_module_function(
        "set_data_dir",
        function!(set_cldr_data_dir_inner, 1),
    )?;
    Ok(())
}
