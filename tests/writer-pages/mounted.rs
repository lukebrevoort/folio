// Exercise Folio's actual root and coordinator hook with synthetic host replies.
use exact_kernel::Kernel;
use exact_runner::{DataError, DataSource, Event, Runner, Value};

#[derive(Default)]
struct Notebook {
    opens: usize,
}

impl DataSource for Notebook {
    fn query(&mut self, source: &str, args: &[Value]) -> Result<Value, DataError> {
        use Value::{Bool, Number};
        let s = Value::str;
        match source {
            "zoomState" => Ok(Value::record(vec![s("ticket"), Number(1.), Bool(false)])),
            "writingState" => {
                assert_eq!(args, &[s("ios")]);
                Ok(Value::record(vec![
                    Bool(true),
                    Bool(true),
                    Number(0.),
                    s(""),
                    Value::list(vec![
                        Value::record(vec![s("Z"), s("Page 1")]),
                        Value::record(vec![s("A"), s("Page 2")]),
                    ]),
                    s(if self.opens == 0 { "A" } else { "Z" }),
                    Value::record(vec![
                        s("#23272c"),
                        Number(3.35),
                        Value::list(vec![]),
                        Value::list(vec![]),
                    ]),
                    Bool(false),
                    Bool(false),
                    Bool(false),
                    Bool(false),
                    s("session"),
                    Number(5. + self.opens as f64),
                ]))
            }
            "openOrganizerPage" => {
                assert_eq!(args, &[s("session"), Number(5.), s("A"), s("Z")]);
                self.opens += 1;
                Ok(Value::record(vec![Bool(true), s("")]))
            }
            _ => panic!("unexpected {source}"),
        }
    }
}

#[test]
fn mounted_writer() {
    let path = std::env::current_exe()
        .unwrap()
        .with_file_name("app.contract");
    let mut r = Runner::boot(
        contract::compile_path(&path).unwrap(),
        Notebook::default(),
        Kernel::with_monospace(),
        Default::default(),
        "/",
    )
    .unwrap();
    let press = |r: &mut Runner<Notebook>, id: &str| {
        let key = r.kernel().find_first_by_test_id(id).expect(id);
        r.dispatch(r.kernel().node_by_key(key).unwrap().id, Event::Press)
            .unwrap();
        assert!(r.kernel().find_first_by_test_id("folio-ink").is_some());
    };
    for id in [
        "pages",
        "select",
        "tile-Z",
        "tile-A",
        "done",
        "close-pages",
        "pages",
    ] {
        press(&mut r, id);
        assert_eq!(r.data().opens, 0);
    }
    press(&mut r, "tile-Z");
    assert_eq!(r.data().opens, 1);
    assert!(r.kernel().find_first_by_test_id("page-grid").is_none());
    press(&mut r, "pages");
    let key = r.kernel().find_first_by_test_id("tile-Z").unwrap();
    assert_eq!(
        r.kernel()
            .node_by_key(key)
            .unwrap()
            .props
            .str(exact_kernel::PropId::AccessibilityCurrent),
        Some("page")
    );
}
