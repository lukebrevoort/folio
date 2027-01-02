// Run the primary plan with its real TypeScript and writer. The Linux
// painter draws Exact nodes only. It never substitutes pixels for UIKit.
use exact_kernel::{Frame, Kernel, Offer, PropId};
use exact_painted::{
    paint::{Painter, Presented, Scene},
    raster::Raster,
    text::{Measurer, TextEngine},
};
use exact_plan::{Plan, Value};
use exact_runner::{DataError, DataSource, Event, PointerEvent, ResourceChange, Runner, page::Platform};
use serde_json::{Value as Json, json};
use std::env;
use std::io::{BufRead, BufReader, Write};
use std::path::PathBuf;
use std::process::{Child, ChildStdin, ChildStdout, Command, Stdio};

fn arg(v: &Value) -> Json {
    match v {
        Value::Number(n) => json!(n),
        Value::List(items) => Json::Array(items.iter().map(arg).collect()),
        _ => json!(v.as_str().unwrap()),
    }
}

fn val(j: &Json) -> Value {
    match j {
        Json::String(s) => Value::str(s),
        Json::Bool(b) => Value::Bool(*b),
        Json::Number(n) => Value::Number(n.as_f64().unwrap()),
        Json::Array(a) => Value::list(a.iter().map(val).collect()),
        _ => panic!("expected a scalar or list"),
    }
}

fn field(j: &Json, name: &str) -> Value {
    if matches!(name, "recent" | "parentID" | "recoveryBook") {
        assert!(j.get(name).is_some());
        return if j[name].is_null() { Value::NONE } else { Value::some(val(&j[name])) };
    }
    match name {
        "paperArea" => record(&j[name], "left top width height"),
        "selection" => record(&j[name], "ticket count canPaste left top right bottom pasted"),
        "shelf" => record(&j[name], "visit items positions recent recoveryBook"),
        "tool" => record(&j[name], "color width custom recents"),
        "pages" | "positions" | "items" => {
            let fields = match name {
                "pages" => "id title",
                "positions" => "notebookID pageID reachable",
                _ => "id parentID title kind pageIDs",
            };
            Value::list(j[name].as_array().unwrap().iter().map(|item| record(item, fields)).collect())
        }
        _ => val(&j[name]),
    }
}

fn record(reply: &Json, fields: &str) -> Value {
    Value::record(fields.split_whitespace().map(|name| field(reply, name)).collect())
}

struct Writer {
    child: Child,
    input: Option<ChildStdin>,
    output: BufReader<ChildStdout>,
    state: Json,
    imports: Vec<bool>,
}

impl Writer {
    fn start() -> Self {
        let mut child = Command::new("bun")
            .arg("PDF/Integration/Tests/route.mjs")
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .spawn()
            .unwrap();
        Self {
            input: child.stdin.take(),
            output: BufReader::new(child.stdout.take().unwrap()),
            child,
            state: Json::Null,
            imports: vec![],
        }
    }

    fn ask(&mut self, request: Json) -> Json {
        let pipe = self.input.as_mut().unwrap();
        writeln!(pipe, "{request}").unwrap();
        pipe.flush().unwrap();
        let mut line = String::new();
        assert!(self.output.read_line(&mut line).unwrap() > 0);
        serde_json::from_str(&line).unwrap()
    }

    fn stop(&mut self) {
        drop(self.input.take());
        assert!(self.child.wait().unwrap().success());
    }
}

impl DataSource for Writer {
    fn query(&mut self, source: &str, args: &[Value]) -> Result<Value, DataError> {
        let args: Vec<_> = args.iter().map(arg).collect();
        let reply = self.ask(json!([source, args]));
        if source == "writingState" {
            assert_eq!(reply["ready"], true);
            self.state = reply;
            return Ok(record(
                &self.state,
                "selection ready inLibrary boardReturn canFile thumbnailSession paperStyle paperTicket paperChoosing exportTicket
                notebookTicket insertTicket insertTitle inserting pdfSheet pdfChoosing pdfSelection swipeAvailable fixedPages
                pageTicket pageSelecting pageRecovery selectedPages pageTrash paperArea fingerMode
                fingerTicket eraserMode eraserTicket fitTicket shelf book visit revision canvasMounted visibleStrokeCount error pages active
                tool dirty failed canUndo canRedo undoTicket redoTicket bookTitle",
            ));
        }
        if source == "importPDF" {
            assert_eq!(args, [self.state["shelf"]["visit"].clone()]);
            self.imports.push(reply["ok"].as_bool().unwrap());
        } else {
            assert_eq!(source, "write");
            assert_eq!(reply["ok"], true, "{reply}");
        }
        Ok(record(&reply, "ok error"))
    }
}

type App = Runner<Writer>;

fn frame(app: &mut App, name: &str) -> Frame {
    let root = app.roots()[0];
    let size = app.viewport();
    app.kernel_mut().compute_layout(root, Offer::definite(size.width as f32, size.height as f32)).unwrap();
    let keys = app.kernel().find_by_test_id(name);
    assert_eq!(keys.len(), 1, "{name}");
    let found = app.kernel().node_by_key(keys[0]).unwrap().frame;
    assert!(found.width > 0. && found.height > 0., "{name} has zero size");
    found
}

fn tap(app: &mut App, name: &str) {
    let hit = frame(app, name);
    assert!(hit.width >= 44. && hit.height >= 44., "{name} {hit:?}");
    let key = app.kernel().find_by_test_id(name)[0];
    let id = app.kernel().node_by_key(key).unwrap().id;
    let where_ = format!("{},{},,1,touch", hit.x + 10., hit.y + 10.);
    app.dispatch(id, Event::press(&where_).unwrap()).unwrap();
}

fn tool_key(app: &mut App, name: &str) {
    let rect = frame(app, name);
    for pressed in [true, false] {
        let key = app.kernel().find_by_test_id(name)[0];
        let id = app.kernel().node_by_key(key).unwrap().id;
        let p = PointerEvent::parse(&format!(
            "10,10,0,{},{},touch,9,{},{},,true",
            u8::from(pressed),
            if pressed { 0.5 } else { 0.0 },
            rect.x + 10.,
            rect.y + 10.
        ))
        .unwrap();
        app.dispatch(id, if pressed { Event::Pointerdown(p) } else { Event::Pointerup(p) }).unwrap();
    }
    tap(app, name);
}

fn fixture(app: &mut App, packet: Json) -> Json {
    let result = app.data().ask(json!(["fixture", packet]));
    app.changed(ResourceChange::Source("writingState")).unwrap();
    result
}

fn mount(app: &mut App, marks: Json) -> Json {
    frame(app, "folio-ink");
    let key = app.kernel().find_by_test_id("folio-ink")[0];
    let props: Json = serde_json::from_str(
        app.kernel().node_by_key(key).unwrap().props.str(PropId::NativeViewProps).unwrap(),
    )
    .unwrap();
    for (name, field) in [("pageId", "active"), ("bookId", "book"), ("visitId", "visit")] {
        assert_eq!(props[name], app.data().state[field]);
    }
    assert_eq!(fixture(app, json!({"fixture":"props", "props":props}))["ok"], true);
    assert_eq!(app.data().state["canvasMounted"], true);
    if app.data().state["fixedPages"] == true {
        let frame = frame(app, "folio-ink");
        let report = fixture(app, json!({"fixture":"render", "width":frame.width, "height":frame.height}));
        assert_eq!(report["visible"], true, "{report}");
    }
    let writing = props["inkTool"] != "lasso";
    assert_eq!(fixture(app, json!({"fixture":"inspect"})), json!({"drawing":marks, "input":writing}));
    app.data().state.clone()
}

fn library(app: &mut App) -> Json {
    tap(app, "return-library");
    assert_eq!(app.data().state["inLibrary"], true);
    assert_eq!(fixture(app, json!({"fixture":"detach"}))["ok"], true);
    frame(app, "library-title");
    app.data().state["shelf"].clone()
}

fn shot(app: &mut App, painter: &mut Painter, name: &str) {
    frame(app, "folio");
    let kernel = app.kernel();
    let size = app.viewport();
    let scene = Scene {
        kernel,
        roots: &app.roots(),
        // There is no top-layer invocation in this route. A raw Scene
        // must exclude closed popovers just as the platform presenter does.
        hidden: &|id| kernel.node(id).unwrap().props.str(PropId::Popover).is_some(),
        presented: &|id| Presented::from_node(&kernel.node(id).unwrap()),
        transformed_presented: &Default::default(),
        paths: &|_| None,
        filters: &|_| None,
        clips: &|_| None,
        scroll: &Default::default(),
        page: (0., 0.),
        images: &Default::default(),
        focus: None,
        selection: None,
        caret_upstream: false,
        pointer: None,
        controls: &Default::default(),
        chosen: &Default::default(),
        menu: None,
    };
    let out = PathBuf::from(env::var("OUT").unwrap()).join(format!("{name}.png"));
    let frame = painter.paint(&scene, (size.width as f32, size.height as f32)).unwrap();
    frame.pixmap.save_png(out).unwrap();
}

fn boot() -> (App, Painter) {
    let plan = Plan::decode(&std::fs::read(env::var("PLAN").unwrap()).unwrap()).unwrap();
    let text = TextEngine::shared();
    let kernel = Kernel::new(Box::new(Measurer(text.clone())));
    let mut app =
        Platform::Ios.boot(|| Runner::boot(plan, Writer::start(), kernel, Default::default(), "/")).unwrap();
    app.set_viewport(1032., 1376.).unwrap();
    (app, Painter::new(text, 1., Box::new(Raster::new())))
}

fn check_area(app: &mut App, mark: i32, width: f32, height: f32) {
    // The real selection layer must match the fitted page, excluding the
    // margins. First and second source pages have different aspect ratios.
    tool_key(app, "lasso");
    let selection = mount(app, json!([mark]));
    assert_ne!(selection["selection"]["ticket"], "");
    let panel = frame(app, "folio-ink");
    let overlay = frame(app, "lasso-input");
    let fit = (panel.width / width).min(panel.height / height);
    assert!(
        (overlay.width - width * fit).abs() < 1. && (overlay.height - height * fit).abs() < 1.,
        "wrong selection area {overlay:?} in {panel:?}"
    );
    assert!((overlay.x - panel.x - (panel.width - overlay.width) / 2.).abs() < 1.);
    assert!((overlay.y - panel.y - (panel.height - overlay.height) / 2.).abs() < 1.);
    println!("PASS app selection fits paper {overlay:?} inside {panel:?}");
    tool_key(app, "lasso");
    assert!(mount(app, json!([mark]))["selection"]["ticket"] == "");
}

#[test]
fn library_to_pdf_to_continue() {
    let root = PathBuf::from(env::var("BOOK").unwrap());
    assert!(root.join(".synthetic-test").is_file());
    let (mut app, mut painter) = boot();
    let original = mount(&mut app, json!([]));
    let shelf = library(&mut app);
    assert_eq!(shelf["recent"], original["book"]);
    shot(&mut app, &mut painter, "01-library");
    tap(&mut app, "library-import-pdf");
    assert_eq!(app.data().imports, [true]);
    assert_eq!(app.data().state["shelf"], shelf);
    assert!(!root.join("folio-pdfs/library.plist").exists());
    std::fs::rename(root.join("cancel"), root.join("cancelled")).unwrap();
    tap(&mut app, "library-import-pdf");
    assert_eq!(app.data().imports, [true, false]);
    assert_eq!(app.data().state["shelf"], shelf);
    let message = frame(&mut app, "operation-error");
    let button = frame(&mut app, "library-import-pdf");
    let target = frame(&mut app, "library-continue");
    assert!(
        message.y >= button.y + button.height && message.y + message.height <= target.y,
        "Import error must remain near its action and above Continue: {message:?}, {button:?}, {target:?}"
    );
    shot(&mut app, &mut painter, "02-refused");
    std::fs::rename(root.join("cancelled"), root.join("cancel")).unwrap();
    tap(&mut app, "library-import-pdf");
    assert!(app.kernel().find_by_test_id("operation-error").is_empty());
    assert_eq!(app.data().state["shelf"], shelf);
    std::fs::rename(root.join("cancel"), root.join("cancelled")).unwrap();
    println!("PASS primary Library import, cancellation and refusal with same Continue");
    std::fs::rename(root.join("fixture.pdf"), root.join("Lecture.pdf")).unwrap();
    tap(&mut app, "library-import-pdf");
    assert_eq!(app.data().imports, [true, false, true, true]);
    let first = mount(&mut app, json!([]));
    assert_ne!(first["book"], original["book"]);
    assert_eq!(first["active"], first["pages"][0]["id"]);
    assert_eq!(first["pages"].as_array().unwrap().len(), 2);
    assert_eq!(first["fixedPages"], true);
    let package = root.join("folio-pdfs").join(first["book"].as_str().unwrap());
    let source = std::fs::read(package.join("source.pdf")).unwrap();
    assert_eq!(source, std::fs::read(root.join("Lecture.pdf")).unwrap());
    std::fs::rename(root.join("Lecture.pdf"), root.join("absent.pdf")).unwrap();
    let a = package.join("folio-pages").join(format!("{}.folio-page", first["active"].as_str().unwrap()));
    assert_eq!(fixture(&mut app, json!({"fixture":"stroke","value":11,"x":39,"y":49}))["ok"], true);
    let neighbor = std::fs::read(&a).unwrap();
    check_area(&mut app, 11, 280., 380.);
    assert_eq!(std::fs::read(&a).unwrap(), neighbor);
    tap(&mut app, "pages");
    let second_id = first["pages"][1]["id"].as_str().unwrap();
    tap(&mut app, &format!("open-page-{second_id}"));
    let second = mount(&mut app, json!([]));
    assert_eq!(second["active"], second_id);
    assert_eq!(second["book"], first["book"]);
    assert_eq!(fixture(&mut app, json!({"fixture":"stroke","value":22,"x":364,"y":271}))["ok"], true);
    check_area(&mut app, 22, 420., 310.);
    app.set_viewport(1376., 1032.).unwrap();
    check_area(&mut app, 22, 420., 310.);
    app.set_viewport(1032., 1376.).unwrap();
    assert_eq!(mount(&mut app, json!([22]))["active"], second_id);
    assert_eq!(fixture(&mut app, json!({"fixture":"gesture","mode":"duplicate"}))["ok"], true);
    assert_eq!(app.data().state["pages"], first["pages"]);
    assert_eq!(app.data().state["active"], second_id);
    assert!(app.kernel().find_by_test_id("new-page").is_empty());
    tap(&mut app, "pages");
    frame(&mut app, "current-page-mark");
    shot(&mut app, &mut painter, "03-page-two-controls");
    let saved = library(&mut app);
    assert_eq!(saved["recent"], first["book"]);
    assert_eq!(saved["positions"][1]["pageID"], second_id);
    shot(&mut app, &mut painter, "04-continue");
    app.set_viewport(1376., 1032.).unwrap();
    shot(&mut app, &mut painter, "05-landscape");
    frame(&mut app, "library-import-pdf");
    app.set_viewport(375., 812.).unwrap();
    shot(&mut app, &mut painter, "06-compact");
    frame(&mut app, "library-import-pdf");
    println!("PASS saved two-page document, actual page card, synthetic marks and final swipe refusal");
    app.data().stop();
    drop(app);
    let (mut cold, _) = boot();
    let state = mount(&mut cold, json!([22]));
    assert_eq!(state["book"], first["book"]);
    assert_eq!(state["active"], second_id);
    assert_ne!(state["visit"], second["visit"]);
    library(&mut cold);
    tap(&mut cold, "library-continue");
    assert_eq!(mount(&mut cold, json!([22]))["active"], second_id);
    assert_eq!(fixture(&mut cold, json!({"fixture":"stroke","value":23,"x":355,"y":251}))["ok"], true);
    assert_eq!(std::fs::read(&a).unwrap(), neighbor);
    assert_eq!(std::fs::read(package.join("source.pdf")).unwrap(), source);
    assert!(!root.join("Lecture.pdf").exists());
    cold.data().stop();
    drop(cold);
    let (mut final_app, _) = boot();
    assert_eq!(mount(&mut final_app, json!([22, 23]))["active"], second_id);
    final_app.data().stop();
    drop(final_app);
    // Loss of the app-owned copy is distinct from loss of the original.
    let index = root.join("folio-pdfs/library.plist");
    let before = std::fs::read(&index).unwrap();
    std::fs::rename(package.join("source.pdf"), root.join("unavailable.pdf")).unwrap();
    let (mut recovery, mut painter) = boot();
    frame(&mut recovery, "library-title");
    frame(&mut recovery, "operation-error");
    assert!(recovery.kernel().find_by_test_id("library-continue").is_empty());
    assert!(recovery.kernel().find_by_test_id("folio-ink").is_empty());
    assert_eq!(std::fs::read(&index).unwrap(), before);
    shot(&mut recovery, &mut painter, "07-missing-copy");
    tap(&mut recovery, &format!("library-open-{}", original["book"].as_str().unwrap()));
    assert_eq!(mount(&mut recovery, json!([]))["book"], original["book"]);
    recovery.data().stop();
    println!(
        "PASS unavailable app copy leaves explicit Library recovery and an unchanged index until selection"
    );
    println!("PASS two fresh writer processes, Continue, second edit and byte-identical source and neighbor");
}
