use std::collections::HashMap;
fn main() {
    let catalog = std::fs::read_to_string("/Users/mulgogi/src/rhoella/rhoella/bench/catalog.ftl").unwrap();
    let mut bundle = rhoella::Bundle::new();
    bundle.add_resource(&catalog).unwrap();
    let vv: HashMap<String, String> = HashMap::from([
        ("name".to_string(), "Ronald".to_string()), ("date".to_string(), "Tuesday".to_string()),
        ("n".to_string(), "3".to_string()), ("p".to_string(), "2".to_string()),
        ("letter".to_string(), "A".to_string()), ("caption".to_string(), "Architecture overview".to_string()),
        ("action".to_string(), "compile the corpus".to_string()),
    ]);
    for id in catalog.lines().filter_map(|l| l.split_once(" = ")).map(|(h, _)| h.trim().to_string()).filter(|h| !h.starts_with('-') && h.chars().all(|c| c.is_ascii_lowercase() || c.is_ascii_digit() || c == '-')) {
        match bundle.format(&id, &vv, None) { Ok(v) => println!("{id} => Ok({v})"), Err(e) => println!("{id} => ERR {e}") }
    }
}
