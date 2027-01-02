// Linux only. Boot the production plan in Exact's runner using its iOS
// platform enum. Dispatch into the real controls, without rendering UIKit.
use exact_kernel::{Frame, Kernel, Offer, PropId};
use exact_plan::{Plan, Value};
use exact_runner::{DataError, DataSource, Event, PointerEvent, ResourceChange, Runner, page::Platform};
use serde_json::{Value as Json, json};
use std::env;
use std::io::{BufRead, BufReader, Write};
use std::process::{Child, ChildStdin, ChildStdout, Command, Stdio};

struct Transport {
    child: Child,
    send: Option<ChildStdin>,
    receive: BufReader<ChildStdout>,
    events: Vec<(String, String)>,
    ticket: String,
    page: String,
    book: String,
    visit: String,
    revision: String,
    undo_ticket: String,
    redo_ticket: String,
    selected: u64,
    other: String,
    navigation: Vec<String>,
}

fn to_json(value: &Value) -> Json {
    match value {
        Value::Number(n) => json!(n),
        Value::Bool(b) => json!(b),
        Value::List(list) => Json::Array(list.iter().map(to_json).collect()),
        _ => json!(value.as_str().unwrap()),
    }
}

fn field(value: &Json) -> Value {
    match value {
        Json::String(s) => Value::str(s),
        Json::Bool(b) => Value::Bool(*b),
        Json::Number(n) => Value::Number(n.as_f64().unwrap()),
        Json::Array(a) => Value::list(a.iter().map(field).collect()),
        _ => panic!("expected a scalar or list"),
    }
}

fn record(value: &Json, names: &[&str]) -> Value {
    Value::record(names.iter().map(|s| field(&value[*s])).collect())
}

impl Transport {
    fn start() -> Self {
        let mut child = Command::new(env::var("BUN").unwrap())
            .arg("tests/lasso/route.mjs")
            .arg(format!("{}/source", env::var("PROBE").unwrap()))
            .arg(env::var("BOOK").unwrap())
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .spawn().unwrap();
        Self {
            send: child.stdin.take(),
            receive: BufReader::new(child.stdout.take().unwrap()),
            child,
            events: vec![],
            ticket: String::new(),
            page: String::new(),
            book: String::new(),
            visit: String::new(),
            revision: String::new(),
            undo_ticket: String::new(),
            redo_ticket: String::new(),
            selected: 0,
            other: String::new(),
            navigation: vec![],
        }
    }

    fn ask(&mut self, source: &str, args: &[Value]) -> Json {
        let fields: Vec<Json> = args.iter().map(to_json).collect();
        let pipe = self.send.as_mut().unwrap();
        writeln!(pipe, "{}", json!([source, fields])).unwrap();
        pipe.flush().unwrap();
        let mut line = String::new();
        assert!(self.receive.read_line(&mut line).unwrap() > 0, "writer ended");
        serde_json::from_str(&line).unwrap()
    }

    fn finish(&mut self) {
        // EOF tells the bridge to close the writer. Wait for its confirmed
        // exit instead of racing the second process against PageStore.
        drop(self.send.take());
        assert!(self.child.wait().unwrap().success(), "entry bridge failed");
    }

    // Pack the real writer reply in the record order declared in app.contract.
    fn state(&mut self, reply: &Json) -> Value {
        let frame = &reply["selection"];
        self.ticket = frame["ticket"].as_str().unwrap().into();
        self.selected = frame["count"].as_u64().unwrap();
        self.page = reply["active"].as_str().unwrap().into();
        self.other = reply["pages"][1]["id"].as_str().unwrap().into();
        self.book = reply["book"].as_str().unwrap().into();
        self.visit = reply["visit"].as_str().unwrap().into();
        self.revision = reply["revision"].as_str().unwrap().into();
        self.undo_ticket = reply["undoTicket"].as_str().unwrap().into();
        self.redo_ticket = reply["redoTicket"].as_str().unwrap().into();
        let mut values = vec![record(frame, &[
            "ticket", "count", "canPaste", "left", "top", "right", "bottom", "pasted",
        ])];
        let fields = ["ready", "inLibrary", "boardReturn", "canFile", "thumbnailSession", "paperStyle", "paperTicket", "paperChoosing",
                     "exportTicket", "notebookTicket", "insertTicket", "insertTitle", "inserting", "pdfSheet",
                     "pdfChoosing", "pdfSelection", "swipeAvailable", "fixedPages",
                     "pageTicket", "pageSelecting", "pageRecovery", "selectedPages", "pageTrash"];
        // Adjacent tickets can both be empty strings. Check names before packing.
        let declared = include_str!("../../app.contract").split_once("shape WritingState\n").unwrap().1
            .lines().skip(1).take_while(|line| !line.trim_start().starts_with("paperArea:"))
            .map(|line| line.trim().split_once(':').unwrap().0).collect::<Vec<_>>();
        assert_eq!(declared, fields, "WritingState field order");
        for name in fields {
            values.push(field(&reply[name]));
        }
        values.push(record(&reply["paperArea"], &["left", "top", "width", "height"]));
        for name in ["fingerMode", "fingerTicket", "eraserMode", "eraserTicket", "fitTicket"] {
            values.push(field(&reply[name]));
        }
        assert_eq!(reply["inLibrary"], false);
        assert_eq!(reply["shelf"], json!({"visit":"", "items":[], "positions":[], "recent":null, "recoveryBook":null}));
        values.push(Value::record(vec![Value::str(""), Value::list(vec![]), Value::list(vec![]), Value::NONE, Value::NONE]));
        for name in ["book", "visit", "revision", "canvasMounted", "visibleStrokeCount", "error"] {
            values.push(field(&reply[name]));
        }
        let pages = reply["pages"].as_array().unwrap().iter().map(|p| record(p, &["id", "title"]));
        values.push(Value::list(pages.collect()));
        values.push(field(&reply["active"]));
        values.push(record(&reply["tool"], &["color", "width", "custom", "recents"]));
        for name in ["dirty", "failed", "canUndo", "canRedo", "undoTicket", "redoTicket", "bookTitle"] {
            values.push(field(&reply[name]));
        }
        Value::record(values)
    }
}

impl DataSource for Transport {
    fn query(&mut self, source: &str, args: &[Value]) -> Result<Value, DataError> {
        // Count page commands at the entry without executing them in this
        // notebook. Mount.swift separately exercises a real A/B/A transition.
        if source == "write" && matches!(args[0].as_str(), Some("newPage" | "openPage" | "returnToLibrary")) {
            self.navigation.push(args[0].as_str().unwrap().to_string());
            return Ok(record(&json!({"ok":false, "error":"test intercepted navigation"}), &["ok", "error"]));
        }
        let reply = self.ask(source, args);
        if source == "writingState" {
            return Ok(self.state(&reply));
        }
        assert_eq!(reply["ok"], true, "{source} refused: {reply}");
        let (action, path) = if source == "lasso" {
            assert_eq!(args[0].as_str(), Some(self.page.as_str()));
            assert_eq!(args[2].as_str(), Some(self.ticket.as_str()));
            assert_eq!(args[4].as_str(), Some(self.book.as_str()));
            assert_eq!(args[5].as_str(), Some(self.visit.as_str()));
            (args[1].as_str().unwrap(), args[3].as_str().unwrap())
        } else {
            assert_eq!(source, "stepHistory");
            assert_eq!(args.len(), 6);
            let action = args[0].as_str().unwrap();
            let ticket = match action {
                "undo" => &self.undo_ticket,
                "redo" => &self.redo_ticket,
                _ => panic!("unexpected history action"),
            };
            assert!(!ticket.is_empty());
            for (arg, expected) in args[1..].iter().zip([&self.page, &self.book, &self.visit, &self.revision, ticket]) {
                assert_eq!(arg.as_str(), Some(expected.as_str()));
            }
            (action, "")
        };
        println!("Folio event {action} [{path}]");
        self.events.push((action.into(), path.into()));
        Ok(record(&reply, &["ok", "error"]))
    }
}

type App = Runner<Transport>;

fn frame(app: &mut App, name: &str) -> Frame {
    let root = app.roots()[0];
    let viewport = app.viewport();
    let offer = Offer::definite(viewport.width as f32, viewport.height as f32);
    app.kernel_mut().compute_layout(root, offer).unwrap();
    let keys = app.kernel().find_by_test_id(name);
    assert_eq!(keys.len(), 1, "expected one {name}");
    let frame = app.kernel().node_by_key(keys[0]).unwrap().frame;
    assert!(frame.width > 0. && frame.height > 0., "empty {name}: {frame:?}");
    frame
}

fn event(app: &mut App, name: &str, event: Event) {
    let keys = app.kernel().find_by_test_id(name);
    assert_eq!(keys.len(), 1, "expected one {name}");
    let id = app.kernel().node_by_key(keys[0]).unwrap().id;
    app.dispatch(id, event).unwrap();
}

fn sample(app: &mut App, name: &str, kind: &str, point: (i32, i32), device: &str, id: i32, buttons: u8) {
    let (x, y) = point;
    let rect = frame(app, name);
    assert!(rect.width > x as f32 && rect.height > y as f32);
    let (cx, cy) = (rect.x + x as f32, rect.y + y as f32);
    let button = if kind == "move" { -1 } else { 0 };
    let pressure = if buttons == 1 { 0.5 } else { 0.0 };
    let primary = id != 8;
    let p = PointerEvent::parse(&format!(
        "{x},{y},{button},{buttons},{pressure},{device},{id},{cx},{cy},,{primary}"
    )).unwrap();
    let e = match kind {
        "down" => Event::Pointerdown(p),
        "move" => Event::Pointermove(p),
        "up" => Event::Pointerup(p),
        "cancel" => Event::Pointercancel(p),
        _ => unreachable!(),
    };
    event(app, name, e)
}

fn press(app: &mut App, name: &str) {
    let rect = frame(app, name);
    let point = format!("{},{},,1,touch", rect.x + 10., rect.y + 10.);
    event(app, name, Event::press(&point).unwrap())
}

fn click(app: &mut App, name: &str) {
    sample(app, name, "down", (10, 10), "touch", 9, 1);
    sample(app, name, "up", (10, 10), "touch", 9, 0);
    press(app, name);
}

fn lasso(app: &mut App, kind: &str, x: i32, y: i32) {
    let buttons = u8::from(matches!(kind, "down" | "move"));
    sample(app, "lasso-input", kind, (x, y), "touch", 7, buttons)
}

fn bind(app: &mut App, tool: &str) -> Frame {
    let paper = frame(app, "folio-ink");
    let key = app.kernel().find_by_test_id("folio-ink")[0];
    let node = app.kernel().node_by_key(key).unwrap();
    let props = node.props.str(PropId::NativeViewProps).unwrap().to_owned();
    assert!(paper.width > 300. && paper.height > 240., "paper too small: {paper:?}");
    if tool == "lasso" {
        assert_eq!(frame(app, "lasso-input"), paper, "overlay must exactly cover the paper");
    } else {
        assert!(app.kernel().find_by_test_id("lasso-input").is_empty());
    }
    let fields: Json = serde_json::from_str(&props).unwrap();
    assert_eq!(fields["pageId"], app.data().page);
    assert_eq!(fields["inkTool"], tool);
    assert_eq!(fields["bookId"], app.data().book);
    assert_eq!(fields["visitId"], app.data().visit);
    let args = [Value::str(&props), Value::Number(paper.width.into()), Value::Number(paper.height.into())];
    let result = app.data().ask("bind", &args);
    assert_eq!(result["ok"], true);
    if fields["lassoDrag"].as_str().is_some_and(|s| !s.is_empty()) {
        assert_eq!(result["fixed"], json!([[18,40],[270,150]]));
        let path = fields["lassoDrag"].as_str().unwrap().split_once('/').unwrap().1;
        let expected = match path {
            "30,32 60,40" => json!([[56,36],[80,56]]),
            "30,32 65,48" => json!([[61,44],[85,64]]),
            _ => panic!("unexpected held path"),
        };
        assert_eq!(result["lifted"], expected);
        println!("Held ink {result}, original revision and history unchanged");
    }
    app.changed(ResourceChange::Source("writingState")).unwrap();
    assert_eq!(app.data().ticket.is_empty(), tool != "lasso");
    println!("Bound {tool} on one paper, {paper:?}");
    paper
}

#[test]
fn production_plan_pointer_arguments() {
    let plan = Plan::decode(&std::fs::read(env::var("PLAN").unwrap()).unwrap()).unwrap();
    let mut ui = Platform::Ios.boot(|| {
        Runner::boot(plan, Transport::start(), Kernel::with_monospace(), Default::default(), "/")
    }).unwrap();
    let (width, height) = match env::var("LAYOUT").unwrap().as_str() {
        "portrait" => (768., 1024.),
        "landscape" => (1024., 768.),
        _ => unreachable!(),
    };
    ui.set_viewport(width, height).unwrap();
    let app = &mut ui;
    let paper = bind(app, "pen");
    click(app, "lasso");
    assert_eq!(bind(app, "lasso"), paper);

    lasso(app, "down", 20, 20);
    lasso(app, "move", 70, 20);
    lasso(app, "move", 70, 65);
    sample(app, "lasso-input", "up", (20, 65), "touch", 8, 0);
    sample(app, "lasso-input", "cancel", (20, 65), "pen", 7, 0);
    assert!(app.data().events.is_empty(), "foreign pointer or device ended selection");
    lasso(app, "move", 20, 65);
    lasso(app, "up", 20, 20);
    assert_eq!(app.data().events, [("select".into(), "20,20 70,20 70,65 20,65 20,20".into())]);
    assert_eq!(app.data().selected, 2);

    lasso(app, "down", 30, 32);
    lasso(app, "move", 60, 40);
    let held = app.data().ticket.clone();
    let revision = app.data().revision.clone();
    let drag = |app: &App| {
        let key = app.kernel().find_by_test_id("folio-ink")[0];
        let props = app.kernel().node_by_key(key).unwrap().props.str(PropId::NativeViewProps).unwrap();
        serde_json::from_str::<Json>(props).unwrap()["lassoDrag"].clone()
    };
    assert_eq!(drag(app), format!("{held}/30,32 60,40"), "the outline moved without an ink preview");
    bind(app, "lasso");
    sample(app, "lasso-input", "move", (50, 55), "pen", 7, 1);
    assert_eq!(drag(app), format!("{held}/30,32 60,40"), "another device moved the ink");
    lasso(app, "move", 65, 48);
    assert_eq!(drag(app), format!("{held}/30,32 65,48"));
    bind(app, "lasso");
    assert_eq!(app.data().ticket, held);
    assert_eq!(app.data().revision, revision);
    click(app, "lasso-copy");
    click(app, "lasso-cut");
    assert_eq!(app.data().events.len(), 1, "clipboard action during drag");
    lasso(app, "up", 70, 52);
    assert_eq!(drag(app), "", "release left a preview");
    assert_eq!(app.data().events.last().unwrap(), &("move".into(), "30,32 70,52".into()));

    // Deliver delayed presses directly to disabled handlers. A platform
    // filtering them before dispatch would hide a missing contact check.
    let before = app.data().events.len();
    press(app, "pages");
    assert_eq!(app.kernel().find_by_test_id("page-list").len(), 1);
    let other = format!("open-page-{}", app.data().other);
    lasso(app, "down", 70, 52);
    lasso(app, "move", 74, 58);
    click(app, "undo");
    press(app, &other);
    assert_eq!(app.kernel().find_by_test_id("page-list").len(), 1);
    lasso(app, "up", 70, 52);
    press(app, "pages");
    assert!(app.kernel().find_by_test_id("page-list").is_empty());
    lasso(app, "down", 70, 52);
    lasso(app, "move", 74, 58);
    press(app, "pages");
    assert!(app.kernel().find_by_test_id("new-page").is_empty());
    press(app, "return-library");
    lasso(app, "up", 70, 52);
    assert!(app.kernel().find_by_test_id("page-list").is_empty());
    assert!(app.data().navigation.is_empty(), "page press escaped a held lasso");
    assert_eq!(app.data().events.len(), before, "stationary drag or held control changed history");

    // A Cut pressed before Copy rotated the ticket must not consume
    // the replacement ticket, even when the selected marks look identical.
    sample(app, "lasso-cut", "down", (10, 10), "touch", 11, 1);
    let prior = app.data().ticket.clone();
    click(app, "lasso-copy");
    assert_ne!(app.data().ticket, prior);
    sample(app, "lasso-cut", "up", (10, 10), "touch", 11, 0);
    press(app, "lasso-cut");
    assert_eq!(app.data().events.last().unwrap().0, "copy", "delayed Cut reached the writer");
    for name in ["lasso-paste", "undo", "undo", "redo", "redo"] {
        click(app, name);
    }
    let expected = ["select", "move", "copy", "paste", "undo", "undo", "redo", "redo"];
    assert_eq!(app.data().events.iter().map(|e| e.0.as_str()).collect::<Vec<_>>(), expected);

    lasso(app, "down", 21, 22);
    lasso(app, "move", 30, 32);
    lasso(app, "cancel", 30, 32);
    lasso(app, "up", 88, 111);
    // A lost primary button cancels, even if the same mouse later sends Up.
    sample(app, "lasso-input", "down", (20, 20), "mouse", 1, 1);
    sample(app, "lasso-input", "move", (70, 20), "mouse", 1, 1);
    sample(app, "lasso-input", "move", (70, 65), "mouse", 1, 0);
    sample(app, "lasso-input", "up", (20, 65), "mouse", 1, 0);
    lasso(app, "down", 20, 20);
    sample(app, "lasso-input", "down", (42, 36), "touch", 8, 1);
    lasso(app, "up", 90, 100);
    assert_eq!(app.data().events[8..].iter().map(|e| e.0.as_str()).collect::<Vec<_>>(),
               ["cancel", "cancel", "cancel"]);
    assert_eq!(app.data().selected, 0);

    click(app, "lasso-done");
    assert_eq!(bind(app, "pen"), paper);
    press(app, "pages");
    press(app, &other);
    assert!(app.kernel().find_by_test_id("new-page").is_empty());
    press(app, "return-library");
    assert_eq!(app.data().navigation, ["openPage", "returnToLibrary"], "fresh navigation swallowed");
    assert_eq!(app.data().ask("check", &[])["ok"], true);
    app.data().finish();
    // A successful test must leave PageStore's real lock available now.
    let path = std::path::PathBuf::from(env::var("BOOK").unwrap()).join("folio-pages/.writer");
    let lock = std::fs::File::open(path).unwrap();
    lock.try_lock().expect("entry replied before the first writer released the notebook");
    println!("PASS Linux Exact route, contact guards, history and unchanged neighbor");
}
