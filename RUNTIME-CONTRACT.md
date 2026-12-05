# Runtime contract

The Ruby reference (`reference/ruby/rhoella.rb`) is the arbiter. This is the
public surface each runtime exposes; the conformance vectors pin behavior.

## Core

| Surface | Ruby | Rust | TypeScript | Python |
|---|---|---|---|---|
| `parse(source)` → messages | `Rhoella::Parser.parse` | `rhoella::parse` | `parse` | `parse` |
| `parseWithJunk(source)` → `{messages, junk}` | — (reference drops junk) | — (reference-shaped) | `parseWithJunk` | `parse_with_junk` |
| `Message` | `id`, `pattern`, `attributes`, `references` | `id`, `pattern`, `attributes`, `references` | `id`, `pattern`, `attributes`, `references()` | `id`, `pattern`, `attributes`, `references` |
| `Bundle` | `add_resource`, `register`, `format(id, vars, attr)` | `Bundle::new/add_resource/format` | `Bundle` | `Bundle` |
| raw pattern format | `Rhoella.format(pattern, vars, messages, options)` | `format`, `format_with_locale`, `format_with_options` | `format` (engine), napi raw entry points | `format` (engine), PyO3 raw entry points |
| options | `locale`, `use_isolating` | `locale`, `use_isolating` | engine options; native raw options | engine options; native raw options |
| `Budget` | `Budget` | `Budget` | `Budget` | bounded resolution |

Junk metadata is port-side introspection of the reference's silent drop; the
reference does not export it. Positional and named call arguments are parsed
internally by every runtime (the function registry receives them rendered);
they are not a public accessor.

## Locale layer

`spellout`, `ordinal`, `calendar_symbols`, `display_name`, `number_symbols`,
`number_format`, `plural_category`, `list`, and `Collation.sort_key` /
`compare` exist in all four runtimes. The Rust core is the engine when the
binding is installed; the pure readers remain the fallback and the arbiter's
implementation. The sealed `rhoella-cldr` package resolves through the
explicit path, the installed package, or `RHOELLA_CLDR_DATA`; the native legs
receive the resolved directory from the host loader.

## Engines

- Ruby: Magnus extension (`Rhoella::Native`); `RHOELLA_ENGINE=ruby` forces the
  reference (the vector generator does).
- TypeScript: napi binding behind `useNodeCldrData`; pure readers otherwise.
- Python: PyO3 binding after `load_cldr_data`; pure readers otherwise.
- Rust: the core itself.
