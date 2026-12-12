use exact_kernel::{Kernel, Offer, PropId};
use exact_runner::{DataError, DataSource, Event, Runner, Value};

#[derive(Default)]
struct Book {
    deferred: bool,
    long_title: bool,
    added: usize,
    active: Option<Value>,
    dirty: bool,
    failed: bool,
    undo: bool,
    redo: bool,
    writes: Vec<Vec<Value>>,
}
impl DataSource for Book {
    fn ready(&self) -> bool {
        !self.deferred
    }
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
                        (1..=12 + self.added)
                            .map(|i| {
                                Value::record(vec![
                                    s(&format!("p{i}")),
                                    if self.long_title {
                                        s("Project notes for a very long afternoon — chapter four")
                                    } else {
                                        s(&format!("Page {i}"))
                                    },
                                ])
                            })
                            .collect(),
                    ),
                    self.active.clone().unwrap_or_else(|| s("p4")),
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
                if args[0] == s("newPage") {
                    self.added += 1;
                    self.active = Some(s(&format!("p{}", 12 + self.added)));
                } else if args[0] == s("openPage") {
                    self.active = Some(args[1].clone());
                }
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
const CONTROLS: [&str; 5] = ["library-home", "pages", "new-page", "undo", "redo"];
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
        (
            "german.contract",
            [
                "Bibliothek",
                "Seiten 4/12 Page 4",
                "Seite hinzufügen",
                "Letzten Schritt zurücknehmen",
                "Letzten Schritt wiederherstellen",
            ],
        ),
        (
            "large.contract",
            ["Library", "Pages 4/12 Page 4", "Add Page", "Undo", "Redo"],
        ),
        (
            "rtl.contract",
            [
                "المكتبة",
                "الصفحات 4/12 Page 4",
                "إضافة صفحة",
                "تراجع",
                "إعادة",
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
        let large = name == "large.contract";
        let rtl = name == "rtl.contract";
        if large {
            r.kernel_mut().set_root_font_size(32.).unwrap();
        }
        let mut history_id = None;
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
            let captioned = !large && name != "german.contract";
            for caption in ["caption-undo", "caption-redo"] {
                assert_eq!(
                    r.kernel().find_first_by_test_id(caption).is_some(),
                    captioned
                );
            }
            if large {
                assert!(node("notebook-position").frame.width > 60.);
            }
            for (i, start) in (if rtl {
                ["M17", "M15", "M9"]
            } else {
                ["M7", "M9", "M15"]
            })
            .into_iter()
            .enumerate()
            {
                assert!(
                    node(&format!("chrome-arrow-{i}"))
                        .props
                        .str(PropId::D)
                        .unwrap()
                        .starts_with(start)
                );
            }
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
                    assert_eq!(r.kernel().focus_lost(n.id, false, &[]), i == 4);
                    if i == 3 {
                        assert_eq!(*history_id.get_or_insert(n.id), n.id);
                    }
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
            if name == "demo.contract" && (w == 320. || w == 768.) {
                let mut lines = format!("paper {}\n", paper.y);
                for f in &frames {
                    lines.push_str(&format!(
                        "{:.2} {:.2} {:.2} {:.2}\n",
                        f.x, f.y, f.width, f.height
                    ));
                }
                std::fs::write(
                    std::env::current_exe()
                        .unwrap()
                        .with_file_name(format!("{w}.frames")),
                    lines,
                )
                .unwrap();
            }
            println!("{name} {w} paper {} {:?}", paper.y, &frames[..5]);
            assert_eq!(frames[3].x > frames[4].x, rtl);
            assert_eq!(frames[0].x > frames[2].x, rtl);
            assert!(
                (if rtl {
                    frames[3].x + frames[3].width >= w as f32 - 8.
                } else {
                    frames[3].x <= 8.
                }) && frames[3].y == frames[4].y
                    && frames[4].y <= frames[5].y
                    && frames[3].y >= frames[2].y + frames[2].height
            );

            assert!(paper.y <= if w < 560. { 180. } else { 128. });
        }
    }
}
#[test]
fn history_add_and_pages() {
    let mut r = boot("app.contract", ready());
    assert!(r.kernel().find_first_by_test_id("library-home").is_none());
    assert!(r.kernel().find_first_by_test_id("page-controls").is_some());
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
            let key = r.kernel().find_first_by_test_id(id).unwrap();
            let view = r.kernel().node_by_key(key).unwrap().id;
            assert_eq!(r.kernel().focus_lost(view, false, &[]), off);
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

#[test]
fn mirrored_and_compact_commands() {
    for name in ["german.contract", "large.contract", "rtl.contract"] {
        let mut r = boot(
            name,
            Book {
                undo: true,
                ..Default::default()
            },
        );
        r.set_viewport(320., 667.).unwrap();
        press(&mut r, CONTROLS[4]);
        assert!(r.data_ref().writes.is_empty());
        press(&mut r, CONTROLS[3]);
        assert_eq!(r.data_ref().writes.len(), 1);
        assert_eq!(r.data_ref().writes[0][0], Value::str("undo"));

        let mut r = boot(
            name,
            Book {
                redo: true,
                ..Default::default()
            },
        );
        r.set_viewport(375., 667.).unwrap();
        press(&mut r, CONTROLS[3]);
        assert!(r.data_ref().writes.is_empty());
        press(&mut r, CONTROLS[4]);
        assert_eq!(r.data_ref().writes.len(), 1);
        assert_eq!(r.data_ref().writes[0][0], Value::str("redo"));
    }
}

#[test]
fn production_layout() {
    use exact_runner::time::{Launch, launching_with};
    for rtl in [false, true] {
        for large in [false, true] {
            let mut r = launching_with(
                Launch {
                    direction: Some(if rtl {
                        exact_kernel::Direction::Rtl
                    } else {
                        exact_kernel::Direction::Ltr
                    }),
                    platform: Some(exact_runner::page::Platform::Ios),
                    ..Default::default()
                },
                || {
                    boot(
                        "app.contract",
                        Book {
                            long_title: true,
                            undo: true,
                            ..Default::default()
                        },
                    )
                },
            );
            if large {
                r.kernel_mut().set_root_font_size(32.).unwrap();
                r.set_preferences(exact_runner::Preferences {
                    accessibility_text_size: true,
                    ..Default::default()
                })
                .unwrap();
            }
            let mut undo = None;
            for (w, h) in [(320., 667.), (375., 700.), (768., 1024.), (1194., 834.)] {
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
                assert_eq!(
                    node("chrome-arrow-1")
                        .props
                        .str(PropId::D)
                        .unwrap()
                        .starts_with("M15"),
                    rtl
                );
                assert_eq!(
                    r.kernel().find_first_by_test_id("caption-undo").is_some(),
                    !large
                );
                assert_eq!(
                    node("active-page-title").props.str(PropId::Text),
                    Some("Project notes for a very long afternoon — chapter four")
                );
                assert!(node("active-page-title").frame.width > 0.);
                assert_eq!(*undo.get_or_insert(node("undo").id), node("undo").id);
                assert_eq!(node("undo").frame.x > node("redo").frame.x, rtl);
                assert_eq!(node("pages").frame.x > node("new-page").frame.x, rtl);
                let paper = node("folio-ink").frame;
                println!(
                    "production width {w} RTL {rtl} large {large} paper {} title {:?}",
                    paper.y,
                    node("active-page-title").frame
                );
                assert!(paper.height > 300.);
                let mut frames: Vec<exact_kernel::Frame> = vec![];
                for id in [
                    "pages",
                    "new-page",
                    "undo",
                    "redo",
                    "pen-preset-fine",
                    "pen-preset-medium",
                    "pen-preset-bold",
                    "pen-width-toggle",
                    "pen-favorite-23272c",
                    "pen-favorite-1e52ad",
                    "pen-favorite-ad3946",
                    "pen-favorite-317158",
                    "pen-palette-toggle",
                ] {
                    let f = node(id).frame;
                    let min = if frames.len() < 4 { 48. } else { 44. };
                    assert!(
                        f.width >= min
                            && f.height >= min
                            && f.x >= 0.
                            && f.x + f.width <= w as f32 + 0.01
                            && f.y >= 0.
                            && f.y + f.height <= paper.y,
                        "{id} {f:?}"
                    );
                    for g in &frames {
                        assert!(
                            f.x >= g.x + g.width
                                || g.x >= f.x + f.width
                                || f.y >= g.y + g.height
                                || g.y >= f.y + f.height
                        );
                    }
                    frames.push(f);
                }
            }
        }
    }
}

#[test]
fn production_open_page() {
    let mut r = boot("app.contract", ready());
    press(&mut r, "pages");
    let title = |r: &Runner<Book>| {
        let key = r
            .kernel()
            .find_first_by_test_id("active-page-title")
            .unwrap();
        r.kernel()
            .node_by_key(key)
            .unwrap()
            .props
            .str(PropId::Text)
            .unwrap()
            .to_owned()
    };
    assert_eq!(title(&r), "Page 4");
    press(&mut r, "open-page-p7");
    assert_eq!(title(&r), "Page 7");
    assert!(r.kernel().find_first_by_test_id("page-list").is_none());
    assert_eq!(r.data_ref().writes.len(), 1);
    assert_eq!(
        &r.data_ref().writes[0][..2],
        &[Value::str("openPage"), Value::str("p7")]
    );
    press(&mut r, "new-page");
    assert_eq!(title(&r), "Page 13");
    assert_eq!(
        &r.data_ref().writes[1][..2],
        &[Value::str("newPage"), Value::str("p7")]
    );
    press(&mut r, "pages");
    press(&mut r, "open-page-p4");
    assert_eq!(title(&r), "Page 4");
    assert_eq!(r.data_ref().writes.len(), 3);
}

#[test]
fn pending_operation() {
    let mut r = boot("app.contract", ready());
    r.data().deferred = true;
    press(&mut r, "undo");
    assert!(r.data_ref().writes.is_empty());
    for id in ["undo", "redo", "new-page", "pages", "pen-preset-bold"] {
        assert!(disabled(&r, id), "{id}");
        press(&mut r, id);
    }
    assert!(r.kernel().find_first_by_test_id("page-list").is_none());
    r.data().deferred = false;
    r.data_ready().unwrap();
    assert_eq!(r.data_ref().writes.len(), 1);
    assert_eq!(r.data_ref().writes[0][0], Value::str("undo"));
    assert!(!disabled(&r, "new-page"));
}

#[test]
fn failed_save_keeps_retry_and_history() {
    let mut r = boot(
        "app.contract",
        Book {
            failed: true,
            dirty: true,
            undo: true,
            ..Default::default()
        },
    );
    for id in ["pages", "new-page", "redo"] {
        assert!(disabled(&r, id));
        press(&mut r, id);
    }
    assert!(r.data_ref().writes.is_empty());
    assert!(r.kernel().find_first_by_test_id("page-list").is_none());
    assert!(r.kernel().find_first_by_test_id("unsaved-ink").is_some());
    assert!(!disabled(&r, "undo"));
    press(&mut r, "retry-save");
    assert_eq!(r.data_ref().writes.len(), 1);
    assert_eq!(
        &r.data_ref().writes[0][..2],
        &[Value::str("retry"), Value::str("p4")]
    );
}
