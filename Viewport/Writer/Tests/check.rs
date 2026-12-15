use exact_kernel::{Kernel, PropId};
use exact_runner::{Event, Runner, Value};

fn boot() -> Runner<()> {
    let path = std::env::current_exe()
        .unwrap()
        .with_file_name("app.contract");
    let plan = contract::compile_path(&path).unwrap();
    Runner::boot(plan, (), Kernel::with_monospace(), Default::default(), "/").unwrap()
}

fn view(r: &Runner<()>, id: &str) -> u32 {
    let k = r.kernel();
    let keys = k.find_by_test_id(id);
    assert_eq!(keys.len(), 1, "{id}");
    k.node_by_key(keys[0]).unwrap().id
}

fn text(r: &Runner<()>, id: &str) -> String {
    r.kernel()
        .node(view(r, id))
        .unwrap()
        .props
        .str(PropId::Text)
        .unwrap()
        .to_string()
}

fn status(r: &mut Runner<()>, ticket: &str, ratio: f64, blocked: bool) {
    r.act(
        "status",
        vec![
            Value::str(ticket),
            Value::Number(ratio),
            Value::Bool(blocked),
        ],
    )
    .unwrap();
}

#[test]
fn accessible_controls() {
    let mut r = boot();
    for (scale, disabled) in [
        (1., [true, false, true]),
        (2., [false; 3]),
        (8., [false, true, false]),
    ] {
        status(&mut r, "session", scale, false);
        assert_eq!(text(&r, "zoom-level"), format!("{}%", scale * 100.));
        for ((id, label), off) in [
            ("zoom-out", "Zoom out"),
            ("zoom-in", "Zoom in"),
            ("zoom-fit", "Fit page"),
        ]
        .into_iter()
        .zip(disabled)
        {
            let node = r.kernel().node(view(&r, id)).unwrap();
            assert_eq!(node.props.str(PropId::AccessibilityLabel), Some(label));
            assert_eq!(node.props.bool(PropId::Disabled).unwrap_or(false), off);
        }
    }
}

#[test]
fn requests_carry_current_ticket_and_never_predict_the_result() {
    let mut r = boot();
    for (i, cmd) in ["in", "out", "fit"].into_iter().enumerate() {
        let ticket = format!("session-{i}");
        status(&mut r, &ticket, 2., false);
        r.dispatch(view(&r, &format!("zoom-{cmd}")), Event::Press)
            .unwrap();
        assert_eq!(text(&r, "receipt"), format!("{ticket}/{cmd}"));
        assert_eq!(text(&r, "count"), (i + 1).to_string());
        assert_eq!(text(&r, "zoom-level"), "200%");
    }
}

#[test]
fn missing_ticket_and_busy_or_invalid_frames_are_inert() {
    let mut r = boot();
    for (ticket, scale, blocked) in [
        ("", 2., false),
        ("ok", 2., true),
        ("ok", 0., false),
        ("ok", 9., false),
    ] {
        status(&mut r, ticket, scale, blocked);
        for id in ["zoom-in", "zoom-out", "zoom-fit"] {
            let button = view(&r, id);
            assert_eq!(
                r.kernel()
                    .node(button)
                    .unwrap()
                    .props
                    .bool(PropId::Disabled),
                Some(true)
            );
            r.dispatch(button, Event::Press).unwrap();
            assert_eq!(text(&r, "count"), "0");
        }
    }
}

#[test]
fn buttons_fit_and_have_full_touch_targets() {
    let mut r = boot();
    let root = r.roots()[0];
    for (w, h) in [(320., 800.), (768., 1024.), (1194., 834.)] {
        r.kernel_mut()
            .compute_layout(root, exact_kernel::Offer::definite(w, h))
            .unwrap();
        let mut right = 0.;
        for id in ["zoom-out", "zoom-level", "zoom-in", "zoom-fit"] {
            let frame = &r.kernel().node(view(&r, id)).unwrap().frame;
            if id != "zoom-level" {
                assert!(frame.width >= 44. && frame.height >= 44., "{id} {frame:?}");
            }
            assert!(
                frame.x >= right && frame.x + frame.width <= w,
                "{id} {frame:?}"
            );
            right = frame.x + frame.width;
        }
    }
}

#[test]
fn production_controls_use_active_page_and_fresh_ticket() {
    use Value::{Bool, Number};
    use exact_runner::{DataError, DataSource, page::Platform};
    fn s(value: &str) -> Value {
        Value::str(value)
    }
    use std::cell::Cell;
    use std::rc::Rc;
    struct Host(Rc<Cell<usize>>);
    impl DataSource for Host {
        fn query(&mut self, name: &str, args: &[Value]) -> Result<Value, DataError> {
            let i = self.0.get();
            match name {
                "writingState" => Ok(Value::record(vec![
                    Bool(true),
                    Bool(true),
                    Number(0.),
                    s(""),
                    Value::list(vec![Value::record(vec![s("A"), s("Page 1")])]),
                    s("A"),
                    Value::record(vec![
                        s("#23272c"),
                        Number(3.),
                        Value::list(vec![]),
                        Value::list(vec![]),
                    ]),
                    Bool(false),
                    Bool(false),
                    Bool(false),
                    Bool(false),
                ])),
                "zoomState" => Ok(Value::record(vec![
                    s(&format!("ticket-{i}")),
                    Number([1., 1.25, 1., 1.25, 1.][i]),
                    Bool(false),
                ])),
                "zoomPage" => {
                    assert_eq!(
                        args,
                        [
                            s("A"),
                            s(&format!("ticket-{i}")),
                            s(["in", "out", "in", "fit"][i])
                        ]
                    );
                    self.0.set(i + 1);
                    Ok(Value::record(vec![Bool(true)]))
                }
                _ => Err(DataError::UnknownSource(name.into())),
            }
        }
    }
    let plan =
        contract::compile_path(&std::env::current_dir().unwrap().join("app.contract")).unwrap();
    let n = Rc::new(Cell::new(0));
    let mut app = Platform::Ios.boot(|| {
        Runner::boot(
            plan,
            Host(n.clone()),
            Kernel::with_monospace(),
            Default::default(),
            "/",
        )
        .unwrap()
    });
    for (id, level) in [
        ("zoom-in", "125%"),
        ("zoom-out", "100%"),
        ("zoom-in", "125%"),
        ("zoom-fit", "100%"),
    ] {
        let node = |app: &Runner<Host>, name: &str| {
            app.kernel()
                .node_by_key(app.kernel().find_first_by_test_id(name).expect(name))
                .unwrap()
                .id
        };
        let button = node(&app, id);
        app.dispatch(button, Event::Press).unwrap();
        assert_eq!(
            app.kernel()
                .node(node(&app, "zoom-level"))
                .unwrap()
                .props
                .str(PropId::Text),
            Some(level)
        );
        node(&app, "folio-ink");
    }
    assert_eq!(n.get(), 4);
}
