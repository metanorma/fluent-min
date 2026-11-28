use fluent_min::Bundle;
use std::collections::HashMap;

const ROOT: &str = concat!(env!("CARGO_MANIFEST_DIR"), "/../..");

fn vars_of(value: &serde_json::Value) -> HashMap<String, String> {
    let mut map = HashMap::new();
    if let Some(obj) = value.as_object() {
        for (k, v) in obj {
            let s = v.as_str().map(str::to_string).unwrap_or_else(|| v.to_string());
            map.insert(k.clone(), s);
        }
    }
    map
}

fn run(resource: &str, expected: &serde_json::Value) {
    let text = std::fs::read_to_string(format!("{ROOT}/{resource}")).expect("resource");
    let mut bundle = Bundle::new();
    let vars = vars_of(&expected["vars"]);
    let message = expected["message"].as_str().expect("message id");

    let mut got = serde_json::Map::new();
    got.insert("message".into(), serde_json::Value::String(message.into()));
    got.insert("vars".into(), expected["vars"].clone());
    match bundle.add_resource(&text).and_then(|b| b.format(message, &vars)) {
        Ok(rendered) => {
            got.insert("expected".into(), serde_json::Value::String(rendered));
        }
        Err(e) => {
            got.insert("error".into(), serde_json::Value::String(e.kind().into()));
        }
    }
    assert_eq!(serde_json::Value::Object(got), *expected);
}

#[test]
fn parity() {
    let mut total = 0;
    let core: serde_json::Map<String, serde_json::Value> = serde_json::from_str(
        &std::fs::read_to_string(format!("{ROOT}/vectors/expected/core.json")).expect("vectors"),
    )
    .expect("parse");
    for expected in core.values() {
        run("vectors/resources/core.ftl", expected);
        total += 1;
    }
    let resources = [
        ("unknown-message", "vectors/resources/core.ftl"),
        ("cycle-a", "vectors/resources/cycle.ftl"),
        ("cycle-b", "vectors/resources/cycle.ftl"),
        ("too-deep", "vectors/resources/depth.ftl"),
        ("select-without-default", "vectors/resources/select-no-default.ftl"),
    ];
    let errors: serde_json::Map<String, serde_json::Value> = serde_json::from_str(
        &std::fs::read_to_string(format!("{ROOT}/vectors/expected/errors.json")).expect("vectors"),
    )
    .expect("parse");
    for (case_id, expected) in &errors {
        let resource = resources.iter().find(|(c, _)| c == case_id).unwrap().1;
        run(resource, expected);
        total += 1;
    }
    println!("fluent-min rust parity: {total} cases green");
}
