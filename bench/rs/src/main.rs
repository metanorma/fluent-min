// Benchmark: rhoella-rs + fluent-rs — parse + format over the shared
// workload in one binary so the comparison is direct. Run in release:
//   cargo run --release -- <fixtures-dir> <catalog> [parse-iters] [format-iters]
// Both engines receive the same resource text and the same catalog;
// string-typed variables everywhere (the engines' common subset) and
// fluent isolation disabled (rhoella does not isolate — common subset).

use std::collections::HashMap;
use std::time::Instant;

fn vars() -> HashMap<String, String> {
    HashMap::from([
        ("name".to_string(), "Ronald".to_string()),
        ("date".to_string(), "Tuesday".to_string()),
        ("n".to_string(), "3".to_string()),
        ("p".to_string(), "2".to_string()),
        ("letter".to_string(), "A".to_string()),
        ("caption".to_string(), "Architecture overview".to_string()),
        ("action".to_string(), "compile the corpus".to_string()),
    ])
}

fn json_line(engine: &str, parse_us: f64, kb: f64, format_us: f64, sink: usize) -> String {
    format!(
        r#"{{"engine":"{}","parse_us":{:.1},"resource_kb":{:.1},"parse_mb_s":{:.1},"format_us_per_op":{:.2},"sink":{}}}"#,
        engine,
        parse_us,
        kb,
        kb / 1024.0 / (parse_us / 1_000_000.0),
        format_us,
        sink,
    )
}

fn main() {
    let args: Vec<String> = std::env::args().collect();
    let fixtures_dir = &args[1];
    let catalog_path = &args[2];
    let parse_iters: usize = args.get(3).map(|s| s.parse().unwrap()).unwrap_or(2000);
    let format_iters: usize = args.get(4).map(|s| s.parse().unwrap()).unwrap_or(200);

    let mut paths: Vec<_> = std::fs::read_dir(fixtures_dir)
        .unwrap()
        .filter_map(|e| {
            let p = e.unwrap().path();
            (p.extension()?.to_str()? == "ftl").then_some(p)
        })
        .collect();
    paths.sort();
    let resource: String = paths
        .iter()
        .map(|p| std::fs::read_to_string(p).unwrap())
        .collect::<Vec<_>>()
        .join("\n");
    let catalog = std::fs::read_to_string(catalog_path).unwrap();
    let ids: Vec<String> = catalog
        .lines()
        .filter_map(|l| {
            let (head, rest) = l.split_once(" = ")?;
            (!head.starts_with('-')
                && head.chars().all(|c| c.is_ascii_lowercase() || c.is_ascii_digit() || c == '-'))
            .then(|| {
                let _ = rest;
                head.to_string()
            })
        })
        .collect();
    let kb = resource.len() as f64 / 1024.0;

    // ---- rhoella-rs ----------------------------------------------------
    let t0 = Instant::now();
    for _ in 0..parse_iters {
        let mut b = rhoella::Bundle::new();
        let _ = b.add_resource(&resource);
    }
    let t1 = Instant::now();
    let mut bundle = rhoella::Bundle::new();
    bundle.add_resource(&catalog).unwrap();
    let vv = vars();
    let mut sink = 0usize;
    let t2 = Instant::now();
    for _ in 0..format_iters {
        for id in &ids {
            sink += bundle
                .format(id, &vv, None)
                .map(|value| value.map(|s| s.len()).unwrap_or(0))
                .unwrap_or(0);
        }
    }
    let t3 = Instant::now();

    println!(
        "{}",
        json_line(
            "rhoella-rs",
            t1.duration_since(t0).as_secs_f64() / parse_iters as f64 * 1e6,
            kb,
            t3.duration_since(t2).as_secs_f64() / (format_iters * ids.len()) as f64 * 1e6,
            sink,
        )
    );

    // ---- fluent-rs -----------------------------------------------------
    use fluent::{FluentArgs, FluentBundle, FluentResource};
    use unic_langid::langid;

    let t0 = Instant::now();
    for _ in 0..parse_iters {
        // The corpus is junk-heavy by design; fluent-rs hands the
        // resource back even on fatal errors — take it either way.
        let res = match FluentResource::try_new(resource.clone()) {
            Ok(r) => r,
            Err((r, _errors)) => r,
        };
        let mut b = FluentBundle::new(vec![langid!("en")]);
        b.set_use_isolating(false);
        let _ = b.add_resource(res);
    }
    let t1 = Instant::now();
    let res = match FluentResource::try_new(catalog.clone()) {
        Ok(r) => r,
        Err((r, _errors)) => r,
    };
    let mut bundle = FluentBundle::new(vec![langid!("en")]);
    bundle.set_use_isolating(false);
    bundle.add_resource(res).unwrap();
    let mut vv = FluentArgs::new();
    for (k, v) in vars() {
        vv.set(k, v);
    }
    let mut sink = 0usize;
    let mut errors = Vec::new();
    let t2 = Instant::now();
    for _ in 0..format_iters {
        for id in &ids {
            if let Some(msg) = bundle.get_message(id) {
                if let Some(pattern) = msg.value() {
                    sink += bundle.format_pattern(pattern, Some(&vv), &mut errors).len();
                }
            }
        }
        errors.clear();
    }
    let t3 = Instant::now();

    println!(
        "{}",
        json_line(
            "fluent-rs",
            t1.duration_since(t0).as_secs_f64() / parse_iters as f64 * 1e6,
            kb,
            t3.duration_since(t2).as_secs_f64() / (format_iters * ids.len()) as f64 * 1e6,
            sink,
        )
    );
}
