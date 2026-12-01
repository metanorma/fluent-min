//! Dev build linkage: a ruby extension resolves its ruby symbols when
//! the interpreter loads it (mkmf's `-undefined dynamic_lookup`), so no
//! libruby link is needed. The gem's rake-compiler release path
//! supplies its own flags.

fn main() {
    #[cfg(target_os = "macos")]
    println!("cargo:rustc-link-arg=-Wl,-undefined,dynamic_lookup");
    println!("cargo:rerun-if-changed=build.rs");
}
