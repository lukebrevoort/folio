use exact_kernel::{Kernel, Offer, PropId};
use exact_runner::{DataError, DataSource, Event, Runner, Value};

#[derive(Default)]
struct Book {
    dirty: bool,
    failed: bool,
    undo: bool,
    redo: bool,
    writes: Vec<Vec<Value>>,
}
impl DataSource for Book {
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
                    Value::list(
                        (1..=12)
                            .map(|i| {
                                Value::record(vec![s(&format!("p{i}")), s(&format!("Page {i}"))])
                            })
                            .collect(),
                    ),
                    s("p4"),
                    Value::record(vec![
                        s("#23272c"),
                        Number(3.35),
                        Value::list(vec![]),
                        Value::list(vec![]),
                    ]),
                    Bool(self.dirty),
                    Bool(self.failed),
                    Bool(self.undo),
                    Bool(self.redo),
                ]))
            }
            "write" => {
                self.writes.push(args.to_vec());
                Ok(Value::record(vec![Bool(true), s("")]))
            }
            _ => panic!("{source}"),
        }
    }
}
fn boot(name: &str, data: Book) -> Runner<Book> {
    let path = std::env::current_exe().unwrap().with_file_name(name);
    Runner::boot(
        contract::compile_path(&path).unwrap(),
        data,
        Kernel::with_monospace(),
        Default::default(),
        "/",
    )
    .unwrap()
}
fn press(r: &mut Runner<Book>, id: &str) {
    let k = r.kernel().find_first_by_test_id(id).expect(id);
    r.dispatch(r.kernel().node_by_key(k).unwrap().id, Event::Press)
        .unwrap();
}
const CONTROLS: [&str; 5] = [
    "notebook-return",
    "notebook-browse",
    "notebook-insert",
    "ink-step-back",
    "ink-step-forward",
];
fn ready() -> Book {
    Book {
        undo: true,
        redo: true,
        ..Default::default()
    }
}
fn disabled(r: &Runner<Book>, id: &str) -> bool {
    let key = r.kernel().find_first_by_test_id(id).expect(id);
    r.kernel()
        .node_by_key(key)
        .unwrap()
        .props
        .bool(PropId::Disabled)
        .unwrap_or(false)
}
#[test]
fn layout() {
    for (name, labels) in [
        (
            "demo.contract",
            ["Library", "Pages 4/12 Page 4", "Add Page", "Undo", "Redo"],
        ),
        (
            "italian.contract",
            [
                "Libreria",
                "Pagine 4/12 Page 4",
                "Aggiungi",
                "Annulla",
                "Ripeti",
            ],
        ),
    ] {
        let mut r = boot(
            name,
            Book {
                undo: true,
                ..Default::default()
            },
        );
        for (w, h) in [(320., 667.), (768., 1024.), (1194., 834.), (375., 700.)] {
            r.set_viewport(w, h).unwrap();
            let root = r.roots()[0];
            r.kernel_mut()
                .compute_layout(root, Offer::definite(w as _, h as _))
                .unwrap();
            let node = |id: &str| {
                r.kernel()
                    .node_by_key(r.kernel().find_first_by_test_id(id).expect(id))
                    .unwrap()
            };
            let paper = node("folio-ink").frame;
            let mut frames = vec![];
            for (i, id) in CONTROLS
                .into_iter()
                .chain([
                    "pen-preset-fine",
                    "pen-preset-medium",
                    "pen-preset-bold",
                    "pen-width-toggle",
                    "pen-favorite-23272c",
                    "pen-favorite-1e52ad",
                    "pen-favorite-ad3946",
                    "pen-favorite-317158",
                    "pen-palette-toggle",
                ])
                .enumerate()
            {
                let n = node(id);
                let f = n.frame;
                if i < 5 {
                    assert_eq!(n.props.str(PropId::AccessibilityLabel), Some(labels[i]));
                    assert!(f.width >= 48. && f.height >= 48.);
                }
                assert!(
                    f.width >= 44.
                        && f.height >= 44.
                        && f.x >= 0.
                        && f.x + f.width <= w as f32
                        && f.y >= 0.
                        && f.y + f.height <= paper.y,
                    "{id} {f:?}"
                );
                for g in &frames[..i] {
                    let g: &exact_kernel::Frame = g;
                    assert!(
                        f.x >= g.x + g.width
                            || g.x >= f.x + f.width
                            || f.y >= g.y + g.height
                            || g.y >= f.y + f.height
                    );
                }
                frames.push(f);
            }
            assert!(
                frames[3].x <= 8.
                    && frames[3].y == frames[4].y
                    && frames[4].y <= frames[5].y
                    && frames[3].y >= frames[2].y + frames[2].height
            );
            println!("{name} {w} paper {} {:?}", paper.y, &frames[..5]);
            assert!(paper.y <= if w < 560. { 180. } else { 128. });
        }
    }
}
#[test]
fn history_add_and_pages() {
    let mut r = boot("app.contract", ready());
    assert!(
        r.kernel()
            .find_first_by_test_id("notebook-return")
            .is_none()
    );
    for old in [
        "pages",
        "new-page",
        "undo",
        "redo",
        "page-controls",
        "library-home",
    ] {
        assert!(r.kernel().find_first_by_test_id(old).is_none());
    }
    press(&mut r, CONTROLS[1]);
    assert!(r.kernel().find_first_by_test_id("page-list").is_some());
    assert!(r.data_ref().writes.is_empty());
    press(&mut r, CONTROLS[1]);
    let s = Value::str;
    for (i, (key, op)) in [(3, "undo"), (4, "redo"), (2, "newPage")]
        .into_iter()
        .enumerate()
    {
        press(&mut r, CONTROLS[key]);
        assert_eq!(r.data_ref().writes.len(), i + 1);
        assert_eq!(
            r.data_ref().writes[i],
            vec![
                s(op),
                s("p4"),
                s("#23272c"),
                Value::Number(3.35),
                Value::list(vec![]),
                Value::list(vec![])
            ]
        );
    }
    press(&mut r, "pen-preset-bold");
    assert_eq!(r.data_ref().writes[3][3], Value::Number(6.2));
}
#[test]
fn guarded() {
    for (name, book, expected) in [
        ("blocked.contract", ready(), [true; 5]),
        (
            "demo.contract",
            Book {
                failed: true,
                dirty: true,
                ..ready()
            },
            [true, true, true, false, false],
        ),
        (
            "demo.contract",
            Book {
                dirty: true,
                ..Default::default()
            },
            [true, false, false, true, true],
        ),
        (
            "demo.contract",
            Book {
                redo: true,
                ..Default::default()
            },
            [false, false, false, true, false],
        ),
        (
            "demo.contract",
            Book {
                undo: true,
                ..Default::default()
            },
            [false, false, false, false, true],
        ),
    ] {
        let mut r = boot(name, book);
        for (id, off) in CONTROLS.into_iter().zip(expected) {
            assert_eq!(disabled(&r, id), off, "{name} {id}");
            if off {
                press(&mut r, id);
            }
        }
        assert!(
            r.data_ref().writes.is_empty()
                && r.kernel().find_first_by_test_id("page-list").is_none()
        );
    }
}
#[test]
fn synthetic_home() {
    let mut r = boot("demo.contract", ready());
    press(&mut r, CONTROLS[0]);
    assert_eq!(r.data_ref().writes.len(), 1);
    assert_eq!(r.data_ref().writes[0][0], Value::str("libraryHome"));
}

#[test]
fn separate_page_guards() {
    let mut r = boot(
        "organizer.contract",
        Book {
            dirty: true,
            ..ready()
        },
    );
    assert!(disabled(&r, CONTROLS[1]));
    press(&mut r, CONTROLS[1]);
    assert!(r.kernel().find_first_by_test_id("page-list").is_none());
    assert!(!disabled(&r, CONTROLS[2]));
    press(&mut r, CONTROLS[2]);
    assert_eq!(r.data_ref().writes.len(), 1);
    assert_eq!(r.data_ref().writes[0][0], Value::str("newPage"));
}
