use exact_kernel::Kernel;
use exact_runner::{
    Runner, Value,
    Value::{Bool, Number},
};

#[test]
fn folio_accepts_members_in_memory() {
    let path = std::path::Path::new("app.contract").canonicalize().unwrap();
    let source = std::fs::read_to_string(&path).unwrap();
    // Exercise the proposed then hook without editing app.contract or its bridge.
    let source = format!("use SelectionReceipt from \"./feedback/selection.contract\"\n{source}");
    let candidate = source
        .replace(
            "component Folio\n",
            "component Folio\n  members \"./feedback/selection.contract\"\n",
        )
        .replace(
            "shape WriteReply\n",
            "shape WriteReply\n  selection: SelectionReceipt\n",
        )
        .replace(
            "as shape WriteReply refreshes writing",
            r#"as shape WriteReply refreshes writing then acknowledgeSelection

  action acknowledgeSelection(reply: WriteReply)
    finishSelectionFeedback(reply.selection, "test", writing.active, false)"#,
        );
    assert!(candidate.contains("then acknowledgeSelection"));
    contract::compile_path_source(&path, &candidate).unwrap();
}

fn boot(platform: &str) -> Runner<()> {
    let path = std::env::current_exe()
        .unwrap()
        .with_file_name("app.contract");
    let source = format!(
        r#"shape HostPage
  platform: string

component Folio
  state host = HostPage(platform="{platform}")
  members "./selection.contract"
  view
    text "Selection fixture"
"#
    );
    let plan = contract::compile_path_source(&path, &source).unwrap();
    let mut runner =
        Runner::boot(plan, (), Kernel::with_monospace(), Default::default(), "/").unwrap();
    assert!(runner.take_commands().is_empty());
    runner
}

fn begin(r: &mut Runner<()>, field: &str) {
    r.act(
        "beginSelectionFeedback",
        vec![s("session"), s("A"), s(field)],
    )
    .unwrap();
    assert!(r.take_commands().is_empty());
}

fn s(value: &str) -> Value {
    Value::str(value)
}

fn applied(command: f64, field: &str) -> Vec<Value> {
    // SelectionReceipt, in Contract field order.
    vec![
        s("session"),
        Number(command),
        s("A"),
        Bool(true),
        s("applied"),
        s(field),
        Bool(true),
        Bool(true),
    ]
}

fn finish(
    r: &mut Runner<()>,
    receipt: Vec<Value>,
    session: &str,
    page: &str,
    enabled: bool,
    tick: bool,
) {
    r.act(
        "finishSelectionFeedback",
        vec![Value::record(receipt), s(session), s(page), Bool(enabled)],
    )
    .unwrap();
    let commands = r.take_commands();
    assert_eq!(commands.len(), usize::from(tick), "{commands:?}");
    if tick {
        assert_eq!(commands[0].name, "haptic");
        assert_eq!(commands[0].args, [s("selection")]);
    }
}

#[test]
fn one_tick_per_committed_selection() {
    let mut r = boot("ios");
    finish(&mut r, applied(0., "color"), "session", "A", true, false);
    for (id, field) in [(1., "color"), (2., "width"), (3., "color")] {
        begin(&mut r, field);
        finish(&mut r, applied(id, field), "session", "A", true, true);
        finish(&mut r, applied(id, field), "session", "A", true, false);
    }
}

#[test]
fn stale_receipts_do_not_consume_the_new_selection() {
    let mut r = boot("ios");
    begin(&mut r, "width");
    begin(&mut r, "width");
    finish(&mut r, applied(1., "width"), "session", "A", true, false);
    let mut old = applied(2., "width");
    old[0] = s("old");
    finish(&mut r, old, "session", "A", true, false);
    finish(&mut r, applied(2., "width"), "session", "A", true, true);
}

#[test]
fn cancel_before_navigation_even_if_returning_to_a() {
    let mut r = boot("ios");
    begin(&mut r, "color");
    r.act("cancelSelectionFeedback", vec![]).unwrap();
    finish(&mut r, applied(1., "color"), "session", "A", true, false);
}

#[test]
fn non_selections_are_silent() {
    for field in [
        "picker", "preview", "retry", "refresh", "recents", "undo", "",
    ] {
        let mut r = boot("ios");
        begin(&mut r, field);
        finish(&mut r, applied(1., field), "session", "A", true, false);
    }
}

#[test]
fn silent_outcomes_are_terminal() {
    for (index, value) in [
        (2, s("B")),
        (3, Bool(false)),
        (4, s("failed")),
        (4, s("refused")),
        (4, s("no-op")),
        (4, s("")),
        (5, s("")),
        (5, s("width")),
        (6, Bool(false)),
        (7, Bool(false)),
    ] {
        let mut r = boot("ios");
        begin(&mut r, "color");
        let mut reply = applied(1., "color");
        reply[index] = value;
        finish(&mut r, reply, "session", "A", true, false);
        finish(&mut r, applied(1., "color"), "session", "A", true, false);
    }
}

#[test]
fn eligibility_is_checked_at_completion() {
    for (platform, session, page, enabled) in [
        ("ios", "session", "B", true),
        ("ios", "new", "A", true),
        ("ios", "session", "A", false),
        ("macos", "session", "A", true),
        ("web", "session", "A", true),
    ] {
        let mut r = boot(platform);
        begin(&mut r, "color");
        finish(&mut r, applied(1., "color"), session, page, enabled, false);
        finish(&mut r, applied(1., "color"), "session", "A", true, false);
    }
}
