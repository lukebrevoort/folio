// The host presents the popover. Resolve the Exact invoker and dispatch
// the real choice handlers directly, including presses a host should block.
use exact_kernel::{Frame, Invocation, Kernel, NodeRef, Offer, PropId};
use exact_plan::Plan;
use exact_runner::{Event, Runner};

mod contrast;

const CONTROLS: [&str; 3] = ["paper-menu-button", "ink-step-back", "ink-step-forward"];

fn node<'a>(k: &'a Kernel, id: &str) -> NodeRef<'a> {
    let keys = k.find_by_test_id(id);
    assert_eq!(keys.len(), 1, "{id}");
    k.node_by_key(keys[0]).unwrap()
}

fn press(r: &mut Runner<()>, id: &str) {
    r.dispatch(node(r.kernel(), id).id, Event::Press).unwrap();
}

fn layout(r: &mut Runner<()>, w: f32) {
    r.set_viewport(w.into(), 640.).unwrap();
    let root = r.roots()[0];
    r.kernel_mut()
        .compute_layout(root, Offer::definite(w, 640.))
        .unwrap();
}

fn target(k: &Kernel, id: &str, name: &str, disabled: bool, w: f32) -> Frame {
    let n = node(k, id);
    assert_eq!(n.props.str(PropId::AccessibilityLabel), Some(name), "{id}");
    assert_eq!(
        n.props.bool(PropId::Disabled).unwrap_or(false),
        disabled,
        "{id}"
    );
    assert_eq!(k.focus_lost(n.id, false, &[]), disabled, "{id}");
    let f = k.laid_out_frame(n.key).expect(id).0;
    assert!(
        f.width >= 44.
            && f.height >= 44.
            && f.x >= 0.
            && f.x + f.width <= w
            && f.y >= 0.
            && f.y + f.height <= 640.,
        "{id} at {w}: {f:?}"
    );
    f
}

fn row(k: &Kernel, paper: Frame, blocked: [bool; 3], w: f32) -> [Frame; 3] {
    let undo = target(k, CONTROLS[1], "Undo", blocked[1], w);
    let redo = target(k, CONTROLS[2], "Redo", blocked[2], w);
    assert!(
        undo.y == redo.y && undo.x + undo.width <= redo.x,
        "{undo:?} {redo:?}"
    );
    let beside = undo.x >= paper.x + paper.width
        && undo.y < paper.y + paper.height
        && paper.y < undo.y + undo.height;
    assert!(
        beside || undo.y >= paper.y + paper.height,
        "{paper:?} {undo:?}"
    );
    [paper, undo, redo]
}

fn controls(k: &Kernel, paper: &str, blocked: [bool; 3], w: f32) -> [Frame; 3] {
    let b = target(k, CONTROLS[0], &format!("Paper, {paper}"), blocked[0], w);
    let frames = row(k, b, blocked, w);
    let button = node(k, CONTROLS[0]);
    let menu = node(k, "paper-menu");
    let open = Invocation::of(k, &button).expect("Paper opens a menu");
    assert!(open.opens_popover() && open.target == menu.key);
    assert!(
        Invocation::of(k, &node(k, "paper-done"))
            .unwrap()
            .closes(&menu, false)
    );
    assert_eq!(
        button.props.str(PropId::AccessibilityHasPopup),
        Some("dialog")
    );
    let title = node(k, "paper-menu-current");
    assert_eq!(title.parent, Some(button.id));
    assert_eq!(
        title.props.str(PropId::Text),
        Some(if paper == "Dot grid" { "Dots" } else { paper })
    );
    // The sheet, caption and chevron must all fit inside the closed trigger.
    let mut right = b.x;
    for child in button.child_nodes() {
        let f = inside(child, b);
        assert!(f.x >= right);
        right = f.x + f.width;
    }
    // Distinguish the actual miniature by its horizontal, vertical and square marks.
    let sheet = button.child_nodes().next().unwrap();
    let mut guides = [false; 3];
    let mut positions = Vec::new();
    for mark in sheet.child_nodes() {
        let f = k.laid_out_frame(mark.key).unwrap().0;
        assert!(f.width > 0. && f.height > 0.);
        assert!(
            !positions.contains(&(f.x, f.y)),
            "coincident marks on {paper}"
        );
        positions.push((f.x, f.y));
        guides[0] |= f.width > f.height;
        guides[1] |= f.width < f.height;
        guides[2] |= f.width == f.height;
    }
    if paper == "Dot grid" {
        assert_eq!(positions.len(), 12);
    }
    assert_eq!(
        guides,
        [
            matches!(paper, "Ruled" | "Grid"),
            paper == "Grid",
            paper == "Dot grid"
        ],
        "closed thumbnail for {paper}"
    );
    let selected_id = paper.to_lowercase().replace(' ', "-");
    for id in ["blank", "ruled", "grid", "dot-grid"] {
        let choice = node(k, &format!("paper-{id}"));
        let selected = id == selected_id;
        if selected {
            let spoken = format!("{paper} paper");
            assert_eq!(
                choice.props.str(PropId::AccessibilityLabel),
                Some(spoken.as_str())
            );
            let option = node(k, &format!("label-{id}"));
            assert_eq!(
                option.props.str(PropId::Text),
                title.props.str(PropId::Text)
            );
        }
        assert_eq!(
            choice.props.str(PropId::AccessibilityPressed),
            Some(if selected { "true" } else { "false" }),
            "{id}"
        );
        assert_eq!(
            choice.props.bool(PropId::Disabled).unwrap_or(false),
            blocked[0],
            "{id}"
        );
    }
    frames
}

// Monospace layout uses fractional points. Check the actual text extent as
// well as the frame, since the original Done target fit but its text did not.
const EPS: f32 = 0.001;
fn inside(n: NodeRef<'_>, parent: Frame) -> Frame {
    let f = n.frame;
    assert!(
        f.width > 0.
            && f.height > 0.
            && f.x + EPS >= parent.x
            && f.y + EPS >= parent.y
            && f.x + f.width <= parent.x + parent.width + EPS
            && f.y + f.height <= parent.y + parent.height + EPS
            && n.content.0 <= f.width + EPS
            && n.content.1 <= f.height + EPS,
        "{:?} {:?} content {:?} in {f:?}, parent {parent:?}",
        n.props.str(PropId::TestId),
        n.props.str(PropId::Text),
        n.content
    );
    f
}

fn dialog(r: &mut Runner<()>, w: f32, font: f32) {
    let menu = node(r.kernel(), "paper-menu").id;
    let (width, height) = r.kernel().host_block_size(menu).unwrap();
    // Simulate a host reporting the measured block below the Paper button.
    // Exact lays out the contents in the block's local coordinate system.
    let source = node(r.kernel(), CONTROLS[0]).frame;
    let x = (w - width) / 2.;
    let y = source.y + source.height + 8.;
    assert!(
        x >= 8. && y + height <= 640.,
        "dialog {width} × {height} at ({x}, {y})"
    );
    r.top_layer_frames(
        &[(
            menu,
            [x.into(), y.into(), width.into(), height.into()],
            None,
        )],
        None,
    );
    let k = r.kernel();
    let panel = node(k, "paper-menu");
    let header = panel.child_nodes().next().unwrap();
    let title = header.child_nodes().next().unwrap();
    let done = node(k, "paper-done");
    let caption = done.child_nodes().next().unwrap();
    assert_eq!(title.props.str(PropId::Text), Some("Page paper"));
    assert_eq!(caption.props.str(PropId::Text), Some("Done"));
    assert_eq!(caption.text_style().font_size, font);
    assert_eq!(title.text_style().font_size, font);
    assert!(!k.css_hidden(caption.id, &[menu]));
    inside(caption, done.frame);
    let close = inside(done, header.frame);
    let heading = inside(title, header.frame);
    assert!((close.x + close.width - header.frame.x - header.frame.width).abs() < EPS);
    if font <= 32. {
        assert!(heading.height <= 1.5 * font);
        assert!(heading.x + heading.width <= close.x + EPS && heading.y < close.y + close.height);
    } else {
        assert!(heading.y + heading.height <= close.y + EPS);
    }
    inside(header, panel.frame);
    inside(
        panel,
        Frame {
            width,
            height,
            ..Frame::default()
        },
    );
    let picker = inside(node(k, "paper-picker"), panel.frame);
    assert!(picker.y + EPS >= header.frame.y + header.frame.height);
    let columns = if font == 16. { 4 } else { 2 };
    let focusable = |child: NodeRef<'_>| {
        assert!(child.frame.width >= 44. && child.frame.height >= 44.);
        assert!(!k.focus_lost(child.id, false, &[menu]));
    };
    focusable(done);
    let mut choices: Vec<Frame> = Vec::new();
    for id in ["blank", "ruled", "grid", "dot-grid"] {
        let choice = node(k, &format!("paper-{id}"));
        let label = node(k, &format!("label-{id}"));
        focusable(choice);
        let f = inside(choice, picker);
        inside(label, f);
        let underline = inside(choice.child_nodes().next_back().unwrap(), f);
        assert!(underline.width >= 18. && underline.height >= 3.);
        assert!((label.text_style().font_size - (font * 0.8125).min(40.)).abs() < EPS);
        let i = choices.len();
        if i % columns != 0 {
            let left = choices[i - 1];
            assert!(left.y == f.y && left.x + left.width <= f.x);
        }
        if i >= columns {
            let above = choices[i - columns];
            assert!(
                above.x == f.x && above.y + above.height <= f.y,
                "{font} pt, expected two columns. Above {above:?}, next {f:?}"
            );
        }
        choices.push(f);
    }
    contrast::check(k);
    if w == 320. {
        println!(
            "dialog root={font}, block={width}x{height}, Done width={}, label width={}, option {}x{}, columns={columns}",
            close.width, caption.content.0, choices[0].width, choices[0].height
        );
    }
    r.top_layer_frames(&[], None);
}

fn unavailable(k: &Kernel, w: f32) {
    assert!(k.find_first_by_test_id(CONTROLS[0]).is_none());
    assert!(k.find_first_by_test_id("paper-menu").is_none());
    let status = node(k, "paper-unavailable");
    assert_eq!(status.props.str(PropId::Text), Some("Paper unavailable"));
    let f = inside(
        status,
        Frame {
            width: w,
            height: 640.,
            ..Frame::default()
        },
    );
    row(k, f, [true, false, true], w);
}

// The regular dialog test assumes the host has room below the trigger.
// At maximum type, rotate a short viewport and inspect the scrollable contents.
fn resized_dialog(plan: &Plan, first: &str) {
    use exact_kernel::Direction;
    use exact_runner::time::{Launch, launching_with};

    let caption = |label: NodeRef<'_>, parent| {
        let text = inside(label, parent);
        assert!(
            text.height <= 2.5 * label.text_style().font_size,
            "unexpected line break for {:?}: {text:?}",
            label.props.str(PropId::TestId)
        );
    };
    for direction in [Direction::Ltr, Direction::Rtl] {
        let launch = Launch {
            direction: Some(direction),
            ..Launch::NONE
        };
        let mut r = launching_with(launch, || {
            Runner::boot(
                plan.clone(),
                (),
                Kernel::with_monospace(),
                Default::default(),
                "/",
            )
            .unwrap()
        });
        r.set_root_font_size(53.).unwrap();
        for (w, h) in [
            (568., 320.),
            (320., 568.),
            (834., 1194.),
            (1194., 834.),
            (568., 320.),
        ] {
            r.set_viewport(w.into(), h.into()).unwrap();
            let root = r.roots()[0];
            r.kernel_mut()
                .compute_layout(root, Offer::definite(w, h))
                .unwrap();
            let k = r.kernel();
            let button = node(k, CONTROLS[0]);
            inside(
                button,
                Frame {
                    width: w,
                    height: h,
                    ..Frame::default()
                },
            );
            let current = node(k, "paper-menu-current");
            assert_eq!(current.props.str(PropId::Text), Some(first));
            caption(current, button.frame);
            let menu = node(k, "paper-menu").id;
            let (width, height) = k.host_block_size(menu).unwrap();
            assert!(
                width <= w - 16. + EPS && height <= h - 16. + EPS,
                "popup {width}x{height} outside {w}x{h} inset"
            );
            let bounds = [0., 0., width.into(), height.into()];
            r.top_layer_frames(&[(menu, bounds, None)], None);
            let k = r.kernel();
            let panel = k.node(menu).unwrap();
            let scroll = k.scrollers().contains(&panel.key);
            println!(
                "{direction:?} {first} {w}x{h}: popup {width}x{height} content {:?} scroll={scroll}",
                panel.content
            );
            assert!(panel.content.0 <= width + EPS, "horizontal overflow");
            assert!(
                panel.content.1 <= height + EPS || scroll,
                "unreachable paper choices"
            );
            let content = Frame {
                width,
                height: panel.content.1.max(height),
                ..Frame::default()
            };
            let header = inside(panel.child_nodes().next().unwrap(), content);
            let done = node(k, "paper-done");
            inside(done, header);
            inside(done.child_nodes().next().unwrap(), done.frame);
            let picker = inside(node(k, "paper-picker"), content);
            assert!(header.y + header.height <= picker.y + EPS);
            assert_eq!(node(k, "label-blank").props.str(PropId::Text), Some(first));
            let mut choices: Vec<Frame> = Vec::new();
            for id in ["blank", "ruled", "grid", "dot-grid"] {
                let choice = node(k, &format!("paper-{id}"));
                let f = inside(choice, picker);
                assert!(f.width >= 44. && f.height >= 44.);
                caption(node(k, &format!("label-{id}")), f);
                for other in &choices {
                    assert!(
                        other.x + other.width <= f.x + EPS
                            || f.x + f.width <= other.x + EPS
                            || other.y + other.height <= f.y + EPS,
                        "overlap {id}"
                    );
                }
                choices.push(f);
            }
            r.top_layer_frames(&[], None);
        }
    }
}

fn main() {
    let plan = Plan::decode(&std::fs::read("app.plan").unwrap()).unwrap();
    resized_dialog(&plan, "Blank");
    let expanded = Plan::decode(&std::fs::read("expanded.plan").unwrap()).unwrap();
    resized_dialog(&expanded, "Unlined paper");
    let mut r = Runner::boot(plan, (), Kernel::with_monospace(), Default::default(), "/").unwrap();
    let history = [CONTROLS[1], CONTROLS[2]].map(|id| node(r.kernel(), id).key);
    // Each array marks the disabled controls in Paper, Undo, Redo order.
    let undo = [false, false, true];
    for font in [16., 20., 24., 32., 33., 42., 48., 53.] {
        r.kernel_mut().set_root_font_size(font).unwrap();
        if font == 32. {
            // Enter the host's large-text mode once as the root size increases.
            press(&mut r, "scale");
        }
        // Exact resolves the new root size on the next commit, even at an unchanged viewport.
        press(&mut r, "normal");
        let keys = CONTROLS.map(|id| node(r.kernel(), id).key);
        for w in [320., 375., 768., 1194., 320.] {
            layout(&mut r, w);
            let k = r.kernel();
            let frames = controls(k, "Blank", undo, w);
            assert_eq!(keys, CONTROLS.map(|id| node(k, id).key));
            for id in ["caption-undo", "caption-redo"] {
                assert_eq!(k.find_first_by_test_id(id).is_none(), font >= 32.);
            }
            // The reference measurer advances 0.6 em per character. Blank is five.
            let caption = node(k, "paper-menu-current").frame;
            assert!(
                caption.height >= font && caption.width >= 5. * 0.6 * 0.875 * font,
                "{font}: {caption:?}"
            );
            let below = frames[1].y >= frames[0].y + frames[0].height;
            assert_eq!(
                below,
                w == 320. && font >= 42.,
                "root {font} at {w}: {frames:?}"
            );
            dialog(&mut r, w, font);
            press(&mut r, "no-page");
            layout(&mut r, w);
            assert_eq!(
                controls(r.kernel(), "Blank", [true, false, true], w),
                frames
            );
            contrast::check(r.kernel());
            press(&mut r, "normal");
        }
        let frames = CONTROLS.map(|id| node(r.kernel(), id).frame);
        println!("320 pt, root {font}, targets {frames:?}");
        press(&mut r, "missing");
        for w in [320., 375., 768., 1194., 320.] {
            layout(&mut r, w);
            unavailable(r.kernel(), w);
            assert_eq!(
                history,
                [CONTROLS[1], CONTROLS[2]].map(|id| node(r.kernel(), id).key)
            );
        }
    }
    press(&mut r, "normal");
    layout(&mut r, 320.);
    let keys = CONTROLS.map(|id| node(r.kernel(), id).key);
    let stable = controls(r.kernel(), "Blank", undo, 320.);
    let locked_undo = [true, false, true];
    let locked_both = [true, false, false];
    let locked_redo = [true, true, false];
    let mut step = |event: &str, paper: &str, disabled: [bool; 3], receipt: &str| {
        press(&mut r, event);
        layout(&mut r, 320.);
        let k = r.kernel();
        assert_eq!(
            node(k, "receipt").props.str(PropId::Text),
            Some(receipt),
            "{event}"
        );
        assert_eq!(keys, CONTROLS.map(|id| node(k, id).key));
        assert_eq!(controls(k, paper, disabled, 320.), stable, "{event}");
        contrast::check(k);
    };

    // Exact callback arguments, owner refusal, accepted choices and no duplicate writes.
    step("paper-blank", "Blank", undo, "0:|2:");
    step("refuse", "Blank", undo, "0:|2:");
    step("paper-grid", "Blank", undo, "1:A/one/grid|2:");
    step("normal", "Blank", undo, "1:A/one/grid|2:");
    step("paper-ruled", "Ruled", undo, "2:A/one/ruled|2:");
    step("paper-grid", "Grid", undo, "3:A/one/grid|2:");
    step("paper-dot-grid", "Dot grid", undo, "4:A/one/dot-grid|2:");
    step("paper-dot-grid", "Dot grid", undo, "4:A/one/dot-grid|2:");

    // Paper guards leave independent history controls available.
    let [_, back, forward] = CONTROLS;
    step(forward, "Dot grid", undo, "4:A/one/dot-grid|2:");
    for mode in ["blocked", "no-page", "no-session"] {
        step(mode, "Dot grid", locked_undo, "4:A/one/dot-grid|2:");
        step(
            "paper-blank",
            "Dot grid",
            locked_undo,
            "4:A/one/dot-grid|2:",
        );
    }
    step(back, "Dot grid", locked_both, "4:A/one/dot-grid|1:U");
    step(back, "Dot grid", locked_redo, "4:A/one/dot-grid|0:UU");
    step(back, "Dot grid", locked_redo, "4:A/one/dot-grid|0:UU");
    step(forward, "Dot grid", locked_both, "4:A/one/dot-grid|1:UUR");
    step(forward, "Dot grid", locked_undo, "4:A/one/dot-grid|2:UURR");

    // Unknown means visually Blank with no implicit write. Missing metadata has no menu.
    step("unknown", "Blank", undo, "4:A/one/dot-grid|2:UURR");
    step("paper-blank", "Blank", undo, "4:A/one/dot-grid|2:UURR");
    step("paper-grid", "Grid", undo, "5:A/one/grid|2:UURR");
    step("paper-blank", "Blank", undo, "6:A/one/blank|2:UURR");
    press(&mut r, "missing");
    layout(&mut r, 320.);
    unavailable(r.kernel(), 320.);
    press(&mut r, back);
    assert_eq!(
        node(r.kernel(), "receipt").props.str(PropId::Text),
        Some("6:A/one/blank|1:UURRU")
    );
    println!("PASS dialog bounds, paper choices, disabled guards, independent Undo and Redo");
}
