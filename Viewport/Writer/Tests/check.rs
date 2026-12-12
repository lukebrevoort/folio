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
