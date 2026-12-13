use exact_kernel::{Kernel, PropId};
use exact_runner::{Event, Runner, Value};

fn boot() -> Runner<()> {
    let path = std::env::current_exe()
        .unwrap()
        .with_file_name("app.contract");
    Runner::boot(
        contract::compile_path(&path).unwrap(),
        (),
        Kernel::with_monospace(),
        Default::default(),
        "/",
    )
    .unwrap()
}

fn text(r: &Runner<()>, id: &str, prop: PropId) -> Option<String> {
    let key = r.kernel().find_first_by_test_id(id).expect(id);
    r.kernel()
        .node_by_key(key)
        .unwrap()
        .props
        .str(prop)
        .map(str::to_owned)
}

fn absent(r: &Runner<()>, id: &str) {
    assert!(r.kernel().find_first_by_test_id(id).is_none(), "{id}");
}

fn read_only(r: &Runner<()>) {
    for id in ["plus", "add", "import", "export", "delete"] {
        absent(r, id);
    }
}

#[test]
fn ordered_identity_and_current_marker() {
    let r = boot();
    read_only(&r);
    for (index, id) in ["tile-page-Z", "tile-page-A", "tile-page-K"]
        .iter()
        .enumerate()
    {
        let label = format!(
            "Open page {} of 3{}",
            index + 1,
            if index == 1 { ", current page" } else { "" }
        );
        assert_eq!(text(&r, id, PropId::AccessibilityLabel), Some(label));
        assert_eq!(
            text(&r, id, PropId::AccessibilityCurrent).as_deref(),
            Some(if index == 1 { "page" } else { "false" })
        );
        assert_eq!(text(&r, id, PropId::AccessibilityPressed), None);
    }
}

#[test]
fn one_open_from_each_tile_even_if_event_is_replayed() {
    for id in ["page-Z", "page-A", "page-K"] {
        let mut r = boot();
        let key = r
            .kernel()
            .find_first_by_test_id(&format!("tile-{id}"))
            .unwrap();
        let tile = r.kernel().node_by_key(key).unwrap().id;
        r.dispatch(tile, Event::Press).unwrap();
        assert!(r.kernel().find_first_by_test_id("page-grid").is_some());
        assert!(r.kernel().find_first_by_test_id("pages-sent").is_some());
        let _ = r.dispatch(tile, Event::Press);
        assert_eq!(text(&r, "requests", PropId::Text).as_deref(), Some(id));
        read_only(&r);
    }
}

fn assert_refused(change: &str, reason: &str) {
    let mut r = boot();
    let tile = r
        .kernel()
        .node_by_key(r.kernel().find_first_by_test_id("tile-page-K").unwrap())
        .unwrap()
        .id;
    r.act("update", vec![Value::str(change)]).unwrap();
    assert!(
        r.kernel().find_first_by_test_id(reason).is_some(),
        "{change}"
    );
    assert_eq!(
        r.kernel().find_first_by_test_id("page-grid").is_some(),
        change == "pending"
    );
    let _ = r.dispatch(tile, Event::Press);
    assert!(
        text(&r, "requests", PropId::Text)
            .unwrap_or_default()
            .is_empty(),
        "{change}"
    );
    assert_eq!(
        r.kernel().find_first_by_test_id("pages-sent").is_some(),
        change == "pending"
    );
    read_only(&r);
}

#[test]
fn different_notebook_or_revision_rejects_an_old_tile() {
    for change in ["book", "revision", "session"] {
        assert_refused(change, "pages-stale");
    }
}

#[test]
fn changed_source_or_order_rejects_an_old_tile() {
    for change in ["current", "recovery", "removed", "reordered"] {
        assert_refused(change, "pages-stale");
    }
}

#[test]
fn blocked_writer_rejects_an_old_tile() {
    assert_refused("pending", "pages-sent");
    for change in ["offline", "library", "dirty", "failed"] {
        assert_refused(change, "pages-blocked");
    }
}

#[test]
fn selection_is_local_and_cannot_mutate_or_open() {
    let mut r = boot();
    for (key, label) in [
        ("select", "0 selected"),
        ("tile-page-K", "1 selected"),
        ("tile-page-A", "2 selected"),
        ("toggle-all", "3 selected"),
        ("toggle-all", "0 selected"),
        ("done", "Pages"),
    ] {
        let button = r.kernel().find_first_by_test_id(key).expect(key);
        r.dispatch(r.kernel().node_by_key(button).unwrap().id, Event::Press)
            .unwrap();
        assert_eq!(
            text(&r, "pages-heading", PropId::Text).as_deref(),
            Some(label)
        );
        assert!(
            text(&r, "requests", PropId::Text)
                .unwrap_or_default()
                .is_empty()
        );
        read_only(&r);
    }
}
