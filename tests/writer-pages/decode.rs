// Strictly decode app.ts answers against the unpatched production Contract.
use exact_js_value::{Shape, from_json_text};
use std::{env, fs, path::Path};

#[test]
fn writing_state() {
    let plan = contract::compile_path(&Path::new("app.contract").canonicalize().unwrap()).unwrap();
    let source = plan
        .sources
        .iter()
        .find(|row| plan.str(row.name) == "writingState")
        .unwrap();
    let shape = Shape::from_plan(&plan, source.ty).unwrap();
    for name in ["online", "offline", "failed"] {
        let path = env::current_exe()
            .unwrap()
            .with_file_name(format!("{name}.json"));
        let json = fs::read_to_string(path).unwrap();
        from_json_text(&json, &shape).unwrap_or_else(|error| panic!("{name}: {error}"));
        let extra = json.replacen('{', "{\"unknownKey\":0,", 1);
        assert!(
            from_json_text(&extra, &shape)
                .unwrap_err()
                .contains("unknownKey")
        );
        println!("PASS {name} decoded, unknown field refused");
    }
}
