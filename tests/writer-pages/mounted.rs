// Exercise Folio's actual root and coordinator hook with synthetic host replies.
use exact_kernel::{Kernel, PropId};
use exact_runner::{Answer, DataError, DataSource, Event, Outcome, Request, Runner, Store, Value};

#[derive(Default)]
struct Notebook {
    attempts: usize,
    opens: usize,
    active: Option<&'static str>,
    hold: bool,
    hold_refresh: bool,
    replaced: bool,
    unsaved: bool,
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
                        Value::record(vec![s("K"), s("Page 3")]),
                    ]),
                    s(self.active.unwrap_or("A")),
                    Value::record(vec![
                        s("#23272c"),
                        Number(3.35),
                        Value::list(vec![]),
                        Value::list(vec![]),
                    ]),
                    Bool(self.unsaved),
                    Bool(self.unsaved),
                    Bool(false),
                    Bool(false),
                    s(if self.replaced { "next" } else { "session" }),
                    Number(5. + self.opens as f64),
                ]))
            }
            "openOrganizerPage" => {
                assert_eq!(args, &[s("session"), Number(5.), s("A"), s("Z")]);
                self.attempts += 1;
                self.active = Some("Z");
                self.opens += 1;
                Ok(Value::record(vec![Bool(true), s("")]))
            }
            _ => panic!("unexpected {source}"),
        }
    }

    // Hold replies in the portable runner. No network or file operations occur.
    fn answer(&mut self, _: &mut Store, source: &str, args: &[Value]) -> Result<Answer, DataError> {
        if self.hold && source == "openOrganizerPage" {
            assert_eq!(
                &args[..3],
                &[Value::str("session"), Value::Number(5.), Value::str("A")]
            );
            self.attempts += 1;
            return Ok(Answer::Later(Request::storage(vec![])));
        }
        if self.hold_refresh && source == "writingState" {
            self.hold_refresh = false;
            return Ok(Answer::Later(Request::storage(vec![])));
        }
        self.query(source, args).map(Answer::Now)
    }

    fn parse(
        &mut self,
        _: &mut Store,
        source: &str,
        args: &[Value],
        outcome: Outcome,
    ) -> Result<Answer, DataError> {
        let Outcome::Storage(bytes) = outcome else {
            panic!("unexpected outcome")
        };
        if source == "writingState" {
            assert_eq!(bytes, b"refresh");
            return self.query(source, args).map(Answer::Now);
        }
        assert_eq!(source, "openOrganizerPage");
        let (ok, reason) = match bytes.as_slice() {
            b"refuse" => (false, "Index refused."),
            b"unsaved" => {
                self.unsaved = true;
                (false, "Retry the unsaved ink before leaving this page.")
            }
            b"empty" => (false, ""),
            b"offline" => return Err(DataError::Unavailable("offline".into())),
            b"wrong" => {
                self.active = Some("K");
                self.opens += 1;
                (true, "")
            }
            b"unchanged" => (true, ""),
            b"other-session" => {
                self.active = Some("Z");
                self.opens += 1;
                self.replaced = true;
                (true, "")
            }
            b"not-acknowledged" => {
                self.active = Some("Z");
                self.opens += 1;
                (false, "Request expired.")
            }
            b"already-applied" => (true, ""),
            b"Z" | b"K" | b"A" => {
                let target = match bytes.as_slice() {
                    b"K" => "K",
                    b"A" => "A",
                    _ => "Z",
                };
                assert_eq!(args[3], Value::str(target));
                self.active = Some(target);
                self.opens += 1;
                (true, "")
            }
            _ => panic!("unexpected response"),
        };
        Ok(Answer::Now(Value::record(vec![
            Value::Bool(ok),
            Value::str(reason),
        ])))
    }
}

fn boot() -> Runner<Notebook> {
    let path = std::env::current_exe()
        .unwrap()
        .with_file_name("app.contract");
    Runner::boot(
        contract::compile_path(&path).unwrap(),
        Notebook::default(),
        Kernel::with_monospace(),
        Default::default(),
        "/",
    )
    .unwrap()
}

fn press(r: &mut Runner<Notebook>, id: &str) {
    let key = r.kernel().find_first_by_test_id(id).expect(id);
    r.dispatch(r.kernel().node_by_key(key).unwrap().id, Event::Press)
        .unwrap();
    r.advance(0.).unwrap();
    assert!(has(r, "folio-ink"));
}

fn has(r: &Runner<Notebook>, id: &str) -> bool {
    r.kernel().find_first_by_test_id(id).is_some()
}

fn prop(r: &Runner<Notebook>, id: &str, prop: PropId) -> String {
    let key = r.kernel().find_first_by_test_id(id).expect(id);
    r.kernel()
        .node_by_key(key)
        .unwrap()
        .props
        .str(prop)
        .unwrap()
        .to_owned()
}

fn ticket(r: &mut Runner<Notebook>) -> u64 {
    let requests = r.take_requests();
    assert_eq!(requests.len(), 1);
    requests[0].ticket
}

fn reply(r: &mut Runner<Notebook>, ticket: u64, body: &str) {
    assert!(
        r.fulfill(ticket, Outcome::Storage(body.as_bytes().to_vec()))
            .unwrap()
            .is_some()
    );
    r.advance(0.).unwrap();
}

#[test]
fn mounted_writer() {
    let mut r = boot();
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
    assert_eq!(prop(&r, "tile-Z", PropId::AccessibilityCurrent), "page");
}

fn start() -> (Runner<Notebook>, u64) {
    let mut r = boot();
    r.data().hold = true;
    press(&mut r, "pages");
    press(&mut r, "tile-Z");
    let first = ticket(&mut r);
    (r, first)
}

#[test]
fn refusal_keeps_grid_and_allows_another_selection() {
    let mut r = boot();
    r.data().hold = true;
    let launcher = |r: &Runner<Notebook>| {
        let key = r.kernel().find_first_by_test_id("pages").unwrap();
        r.kernel().node_by_key(key).unwrap().id
    };
    let initial = launcher(&r);
    press(&mut r, "pages");
    press(&mut r, "tile-Z");
    let pending = launcher(&r);
    let first = ticket(&mut r);
    reply(&mut r, first, "refuse");
    assert_eq!(r.data().opens, 0);
    assert!(has(&r, "page-grid"), "refused jump dismissed Pages");
    assert_eq!(prop(&r, "tile-A", PropId::AccessibilityCurrent), "page");
    let error = prop(&r, "page-open-error", PropId::Text);
    assert!(
        error.contains("Index refused.") && error.contains("try again"),
        "{error}"
    );
    press(&mut r, "tile-K");
    let retry = ticket(&mut r);
    assert!(!has(&r, "page-open-error"));
    reply(&mut r, retry, "K");
    assert_eq!((r.data().attempts, r.data().opens), (2, 1));
    assert!(!has(&r, "page-list"));
    for old in [initial, pending] {
        let _ = r.dispatch(old, Event::Press);
        r.advance(0.).unwrap();
        assert!(!has(&r, "page-list"), "stale launcher reopened Pages");
    }
    press(&mut r, "pages");
    assert_eq!(prop(&r, "tile-K", PropId::AccessibilityCurrent), "page");
    assert!(!has(&r, "page-open-error"));
}

#[test]
fn repeated_refusals_and_late_answers_cannot_steal_the_retry() {
    let (mut r, mut current) = start();
    let mut old = Vec::new();
    for i in 0..32 {
        assert!(has(&r, "page-grid"), "dismissed before acknowledgement");
        for id in ["tile-K", "tile-Z", "select", "close-pages", "pages"] {
            press(&mut r, id);
        }
        assert!(r.take_requests().is_empty());
        assert_eq!(r.data().attempts, i + 1);
        assert!(!has(&r, "done"), "pending jump entered multi-select");
        for &stale in &old {
            for body in ["Z", "refuse"] {
                assert!(
                    r.fulfill(stale, Outcome::Storage(body.as_bytes().to_vec()))
                        .unwrap()
                        .is_none()
                );
            }
        }
        assert!(has(&r, "page-grid"));
        assert!(!has(&r, "page-open-error"));
        assert_eq!(r.data().opens, 0);
        reply(&mut r, current, ["refuse", "empty", "offline"][i % 3]);
        assert!(has(&r, "page-grid"));
        assert!(prop(&r, "page-open-error", PropId::Text).contains("try again"));
        assert_eq!(prop(&r, "tile-A", PropId::AccessibilityCurrent), "page");
        old.push(current);
        press(&mut r, "tile-Z");
        current = ticket(&mut r);
    }
    r.data().hold_refresh = true;
    reply(&mut r, current, "Z");
    let refresh = ticket(&mut r);
    assert!(
        has(&r, "page-grid"),
        "closed before current page was confirmed"
    );
    press(&mut r, "tile-K");
    assert!(r.take_requests().is_empty());
    reply(&mut r, refresh, "refresh");
    assert!(!has(&r, "page-list"));
    assert_eq!((r.data().attempts, r.data().opens), (33, 1));
    for stale in old {
        assert!(
            r.fulfill(stale, Outcome::Storage(b"refuse".to_vec()))
                .unwrap()
                .is_none()
        );
    }
    press(&mut r, "pages");
    assert_eq!(prop(&r, "tile-Z", PropId::AccessibilityCurrent), "page");
    assert!(!has(&r, "page-open-error"));
}

#[test]
fn success_must_match_the_requested_page_and_advance_revision() {
    for outcome in ["unchanged", "wrong", "other-session", "not-acknowledged"] {
        let (mut r, first) = start();
        reply(&mut r, first, outcome);
        assert!(has(&r, "page-list"), "{outcome}");
        assert!(has(&r, "page-open-error"), "{outcome}");
    }
}

#[test]
fn the_writer_refresh_alone_is_not_an_acknowledgement() {
    let (mut r, first) = start();
    r.data().active = Some("Z");
    r.data().opens = 1;
    r.act("refreshWriting", vec![]).unwrap();
    r.advance(0.).unwrap();
    assert!(
        has(&r, "page-grid"),
        "early refresh removed the pending grid"
    );
    assert!(!has(&r, "page-open-error"));
    reply(&mut r, first, "already-applied");
    assert!(!has(&r, "page-list"));
}

#[test]
fn current_page_still_needs_a_new_revision() {
    for outcome in ["unchanged", "A"] {
        let mut r = boot();
        r.data().hold = true;
        press(&mut r, "pages");
        press(&mut r, "tile-A");
        let request = ticket(&mut r);
        reply(&mut r, request, outcome);
        assert_eq!(has(&r, "page-list"), outcome == "unchanged");
    }
}

#[test]
fn queued_before_refusal_is_not_retried_automatically() {
    let mut r = boot();
    r.data().hold = true;
    press(&mut r, "pages");
    let containers = ["page-list", "page-scroll", "page-grid"].map(|name| {
        let key = r.kernel().find_first_by_test_id(name).expect(name);
        (name, r.kernel().node_by_key(key).unwrap().id)
    });
    let controls = |r: &Runner<Notebook>| {
        ["pages", "close-pages", "select", "tile-Z", "tile-K"].map(|name| {
            let key = r.kernel().find_first_by_test_id(name).expect(name);
            r.kernel().node_by_key(key).unwrap().id
        })
    };
    let before = controls(&r);
    press(&mut r, "tile-Z");
    let first = ticket(&mut r);
    let pending = controls(&r);
    reply(&mut r, first, "refuse");
    for (name, prior) in containers {
        let key = r.kernel().find_first_by_test_id(name).expect(name);
        assert_eq!(r.kernel().node_by_key(key).unwrap().id, prior);
    }
    for id in before.into_iter().chain(pending) {
        let _ = r.dispatch(id, Event::Press);
        r.advance(0.).unwrap();
        assert!(has(&r, "page-grid"), "queued press closed the sheet");
        assert!(!has(&r, "done"), "queued press entered multi-selection");
    }
    assert_eq!(
        r.data().attempts,
        1,
        "old tile replay sent an implicit retry"
    );
    press(&mut r, "tile-Z");
    assert_eq!(r.data().attempts, 2);
}

#[test]
fn unavailable_after_specific_refusal() {
    let (mut r, first) = start();
    reply(&mut r, first, "refuse");
    press(&mut r, "tile-Z");
    let retry = ticket(&mut r);
    reply(&mut r, retry, "offline");
    assert!(!prop(&r, "page-open-error", PropId::Text).contains("Index refused."));
}

#[test]
fn duplicate_after_acknowledgement_and_reopen() {
    let mut r = boot();
    r.data().hold = true;
    press(&mut r, "pages");
    let id = r
        .kernel()
        .node_by_key(r.kernel().find_first_by_test_id("tile-Z").unwrap())
        .unwrap()
        .id;
    r.dispatch(id, Event::Press).unwrap();
    let first = ticket(&mut r);
    reply(&mut r, first, "Z");
    press(&mut r, "pages");
    let _ = r.dispatch(id, Event::Press);
    assert_eq!(r.data().attempts, 1);
}

#[test]
fn unsaved_ink_keeps_the_grid_but_blocks_navigation() {
    let (mut r, first) = start();
    reply(&mut r, first, "unsaved");
    assert!(has(&r, "page-grid"));
    assert!(prop(&r, "page-open-error", PropId::Text).contains("Retry save"));
    press(&mut r, "tile-K");
    assert!(r.take_requests().is_empty());
    assert_eq!(r.data().attempts, 1);
    press(&mut r, "close-pages");
    assert!(has(&r, "retry-save"));
}

#[test]
fn delayed_selection_never_opens_a_page_after_done() {
    let mut r = boot();
    r.data().hold = true;
    press(&mut r, "pages");
    let button = |r: &Runner<Notebook>, name: &str| {
        let key = r.kernel().find_first_by_test_id(name).expect(name);
        r.kernel().node_by_key(key).unwrap().id
    };
    let containers = ["page-list", "page-scroll", "page-grid"].map(|id| (id, button(&r, id)));
    let mut retired = Vec::new();
    let mut last_selection = None;
    for turn in 0..32 {
        let select = button(&r, "select");
        press(&mut r, "select");
        if let Some(previous) = last_selection {
            for stale in previous {
                let _ = r.dispatch(stale, Event::Press);
                r.advance(0.).unwrap();
            }
        }
        assert_eq!(prop(&r, "pages-heading", PropId::Text), "0 selected");
        let tile = ["tile-Z", "tile-A", "tile-K"][turn % 3];
        let selecting = button(&r, tile);
        press(&mut r, tile);
        assert_eq!(prop(&r, "pages-heading", PropId::Text), "1 selected");
        assert_eq!(button(&r, tile), selecting);
        retired.push(selecting);
        last_selection = Some([selecting, button(&r, "toggle-all"), button(&r, "done")]);
        press(&mut r, "done");
        let _ = r.dispatch(select, Event::Press);
        r.advance(0.).unwrap();
        assert_eq!(prop(&r, "pages-heading", PropId::Text), "Pages");
        for &stale in &retired {
            let _ = r.dispatch(stale, Event::Press);
            r.advance(0.).unwrap();
            assert_eq!(r.data().attempts, 0, "selection press escaped after Done");
            assert!(r.take_requests().is_empty());
        }
        for (id, node) in containers {
            assert_eq!(button(&r, id), node);
        }
        assert_eq!(prop(&r, "tile-A", PropId::AccessibilityCurrent), "page");
    }

    // The same visible page must still be reachable through its new control.
    press(&mut r, "tile-Z");
    let first = ticket(&mut r);
    reply(&mut r, first, "refuse");
    assert!(has(&r, "page-open-error"));
    press(&mut r, "tile-K");
    let retry = ticket(&mut r);
    reply(&mut r, retry, "K");
    assert_eq!((r.data().attempts, r.data().opens), (2, 1));
    assert!(!has(&r, "page-list"));
    press(&mut r, "pages");
    assert_eq!(prop(&r, "tile-K", PropId::AccessibilityCurrent), "page");
}

#[test]
fn delayed_browse_press_cannot_select_or_cross_a_mode_round_trip() {
    let mut r = boot();
    r.data().hold = true;
    press(&mut r, "pages");
    let key = r.kernel().find_first_by_test_id("tile-Z").unwrap();
    let browse = r.kernel().node_by_key(key).unwrap().id;
    press(&mut r, "select");
    let _ = r.dispatch(browse, Event::Press);
    r.advance(0.).unwrap();
    assert_eq!(prop(&r, "pages-heading", PropId::Text), "0 selected");
    press(&mut r, "done");
    let _ = r.dispatch(browse, Event::Press);
    r.advance(0.).unwrap();
    assert_eq!(r.data().attempts, 0);
    assert!(r.take_requests().is_empty());
    press(&mut r, "tile-Z");
    let fresh = ticket(&mut r);
    reply(&mut r, fresh, "Z");
    assert_eq!((r.data().attempts, r.data().opens), (1, 1));
    assert!(!has(&r, "page-list"));
}
