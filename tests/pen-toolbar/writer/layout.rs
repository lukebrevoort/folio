// Replay the generated Exact plan. These are authored UI events, not PencilKit.
use exact_kernel::{Frame, Kernel, NodeRef, Offer, PropId};
use exact_plan::{Plan, Value};
use exact_runner::{Event, MouseEvent, PointerEvent, Runner};

const KEYS: [(&str, &str); 9] = [
    ("undo", "Undo"),
    ("redo", "Redo"),
    ("pen", "Pen"),
    ("eraser", "Eraser"),
    ("pen-favorite-23272c", "Graphite ink"),
    ("pen-favorite-1e52ad", "Blue ink"),
    ("pen-favorite-ad3946", "Red ink"),
    ("pen-palette-toggle", "Color palette, Graphite ink"),
    ("pen-width-toggle", "Width settings, 3.35 points"),
];

fn node<'a>(r: &'a Runner<()>, id: &str) -> NodeRef<'a> {
    let k = r.kernel();
    let keys = k.find_by_test_id(id);
    assert_eq!(keys.len(), 1, "{id}");
    k.node_by_key(keys[0]).unwrap()
}

fn send(r: &mut Runner<()>, id: &str, e: Event) {
    r.dispatch(node(r, id).id, e).unwrap();
}

fn key(r: &mut Runner<()>, k: &str) {
    r.act("keys", vec![Value::str(k)]).unwrap();
}

fn frame(r: &Runner<()>, id: &str) -> Frame {
    r.kernel().laid_out_frame(node(r, id).key).expect(id).0
}

fn layout(r: &mut Runner<()>, w: f32, h: f32, pending: bool) -> Vec<Frame> {
    let root = r.roots()[0];
    r.kernel_mut().compute_layout(root, Offer::definite(w, h)).unwrap();
    let paper = frame(r, "paper");
    let gutter = frame(r, "writer-gutter");
    let palette = frame(r, "writer-palette");
    assert_eq!(gutter.height, 74.);
    assert!(palette.y >= gutter.y + 8. && palette.y + palette.height <= paper.y - 8., "{palette:?} {paper:?}");
    assert!(palette.x >= 0. && palette.x + palette.width <= w, "{palette:?}");
    assert_eq!(paper.width, w);
    assert!(paper.height > h * 0.6);
    let mut frames: Vec<Frame> = vec![];
    for (id, label) in KEYS {
        if w < 600. && id.starts_with("pen-favorite-") { continue; }
        let n = node(r, id);
        assert_eq!(n.props.str(PropId::AccessibilityLabel), Some(label), "{id}");
        assert_eq!(n.props.bool(PropId::Disabled).unwrap_or(false), pending || id == "redo", "{id}");
        if id == "pen" || id == "eraser" {
            let selected = id == "pen";
            assert_eq!(
                n.props.str(PropId::AccessibilityPressed),
                Some(if selected { "true" } else { "false" })
            );
            assert_eq!(n.style.border_width_top, if selected { 2. } else { 0. });
        }
        let f = frame(r, id);
        assert!(f.width >= 44. && f.height >= 44. && f.x >= 0. && f.x + f.width <= w
            && f.y >= 0. && f.y + f.height <= paper.y, "{id} {f:?}");
        for g in &frames {
            assert!(f.x >= g.x + g.width || g.x >= f.x + f.width || f.y >= g.y + g.height || g.y >= f.y + f.height, "{id} {f:?} {g:?}");
        }
        frames.push(f);
    }
    frames.extend([palette, gutter, paper, frame(r,"status")]);
    frames
}

fn contacts(r: &mut Runner<()>, w: f32) {
    let ptr = |id: u8, buttons: u8| PointerEvent::parse(&format!("12,12,0,{buttons},0.5,touch,{id},12,12")).unwrap();
    let press = || Event::PressWith(MouseEvent::parse("12,12,,1,touch").unwrap());
    let eraser = "eraser";
    // A stale detached accessible activation, a click alone, cancel followed
    // by a late up, and the wrong pointer must all leave the Pen active.
    let stale = node(r, eraser).id;
    key(r, "F4");
    assert_ne!(node(r, eraser).id, stale);
    let _ = r.dispatch(stale, Event::Press);
    send(r, eraser, press());
    send(r, eraser, Event::Pointerdown(ptr(1, 1)));
    send(r, eraser, Event::Pointercancel(ptr(1, 0)));
    send(r, eraser, Event::Pointerup(ptr(1, 0)));
    send(r, eraser, press());
    send(r, eraser, Event::Pointerdown(ptr(2, 1)));
    send(r, eraser, Event::Pointerup(ptr(3, 0)));
    send(r, eraser, press());
    // A secondary touch and two device types with the same numeric ID.
    let secondary = PointerEvent::parse("12,12,0,1,0.5,touch,7,12,12,,false").unwrap();
    send(r, eraser, Event::Pointerdown(secondary));
    send(r, eraser, Event::Pointerup(ptr(7, 0)));
    send(r, eraser, press());
    let pen_down = || PointerEvent::parse("12,12,0,1,0.5,pen,6,12,12").unwrap();
    let pen_up = || PointerEvent::parse("12,12,0,0,0,pen,6,12,12").unwrap();
    send(r, eraser, Event::Pointerdown(pen_down()));
    send(r, eraser, Event::Pointerup(ptr(6, 0)));
    send(r, eraser, press());
    send(r, eraser, Event::Pointerdown(pen_down()));
    send(r, eraser, Event::Pointerup(pen_up()));
    send(r, eraser, press());
    send(r, eraser, Event::Pointerdown(ptr(4, 1)));
    send(r, eraser, Event::Pointerup(ptr(4, 0)));
    send(r, if w < 600. { "pen-palette-toggle" } else { "pen-favorite-1e52ad" }, press());
    key(r, "F2");
    key(r, "F3");
    key(r, "F1");
    send(r, eraser, press());
    assert_eq!(r.slot("changes"), Some(&Value::Number(0.)));
    send(r, eraser, Event::Pointerdown(ptr(5, 1)));
    send(r, eraser, Event::Pointerup(ptr(5, 0)));
    send(r, eraser, press());
    assert_eq!(r.slot("erasing"), Some(&Value::Bool(true)));
    send(r, "pen", Event::Press);
    assert_eq!(r.slot("erasing"), Some(&Value::Bool(false)));
    send(r, "undo", Event::Press);
    assert_eq!(r.slot("strokes"), Some(&Value::Number(0.)));
    send(r, "redo", Event::Press);
    assert_eq!(r.slot("strokes"), Some(&Value::Number(1.)));
    assert_eq!(r.slot("changes"), Some(&Value::Number(4.)));
    send(r, eraser, Event::Pointerdown(pen_down()));
    send(r, eraser, Event::Pointerup(pen_up()));
    let pen_press = || Event::PressWith(MouseEvent::parse("12,12,,1,pen").unwrap());
    send(r, eraser, pen_press());
    assert_eq!(r.slot("erasing"), Some(&Value::Bool(true)));
    send(r, "pen", pen_press());
    assert_eq!(r.slot("changes"), Some(&Value::Number(5.)));
}

fn abandoned_mouse(bytes: &[u8]) {
    let mut r = Runner::boot(Plan::decode(bytes).unwrap(), (), Kernel::with_monospace(), Default::default(), "/").unwrap();
    let id = "eraser";
    let mouse = || Event::Pointerdown(PointerEvent::parse("12,12,0,1,0.5,mouse,1,12,12").unwrap());
    let lift = || Event::Pointerup(PointerEvent::parse("12,12,0,0,0,mouse,1,12,12").unwrap());
    let click = || Event::PressWith(MouseEvent::parse("12,12,,1,mouse").unwrap());

    // A second device or ID is an overlap, even with its own matching lift.
    for (kind, pointer) in [("touch", 1), ("mouse", 2)] {
        send(&mut r, id, mouse());
        let sample = |buttons| PointerEvent::parse(&format!("12,12,0,{buttons},0,{kind},{pointer},12,12")).unwrap();
        send(&mut r, id, Event::Pointerdown(sample(1)));
        send(&mut r, id, Event::Pointerup(sample(0)));
        send(&mut r, id, Event::PressWith(MouseEvent::parse(&format!("12,12,,1,{kind}")).unwrap()));
        assert_eq!(r.slot("changes"), Some(&Value::Number(0.)), "{kind} {pointer}");
    }

    // A second down cannot make a lift valid across refusal and recovery.
    send(&mut r, id, mouse());
    send(&mut r, id, mouse());
    for state in ["F2", "F3", "F1"] { key(&mut r, state); }
    send(&mut r, id, lift());
    send(&mut r, id, click());
    assert_eq!(r.slot("changes"), Some(&Value::Number(0.)), "stale click");

    // Lose the original terminal event without blur or a scope change.
    // No host capture or stale-ID cleanup runs in this direct event trace.
    send(&mut r, id, mouse());
    send(&mut r, id, mouse());
    send(&mut r, id, lift());
    send(&mut r, id, click());
    assert_eq!(r.slot("changes"), Some(&Value::Number(1.)), "first fresh click");
    assert_eq!(r.slot("erasing"), Some(&Value::Bool(true)));
    send(&mut r, id, click());
    assert_eq!(r.slot("changes"), Some(&Value::Number(1.)), "duplicate click");
}

fn main() {
    let bytes = std::fs::read("app.plan").unwrap();
    abandoned_mouse(&bytes);
    for (w,h) in [(320.,667.), (507.,768.), (768.,1024.), (834.,1194.), (1194.,834.), (1366.,1024.)] {
        for rtl in [false,true] {
            let mut r = Runner::boot(Plan::decode(&bytes).unwrap(), (), Kernel::with_monospace(), Default::default(), "/").unwrap();
            r.set_viewport(w as _,h as _).unwrap();
            if rtl { key(&mut r,"F6"); }
            let baseline = layout(&mut r,w,h,false);
            for state in ["F2","F3","F1"] {
                key(&mut r,state);
                let blocked = state != "F1";
                assert_eq!(baseline,layout(&mut r,w,h,blocked));
                if blocked {
                    for (id,_) in KEYS {
                        if w >= 600. || !id.starts_with("pen-favorite-") { send(&mut r,id,Event::Press); }
                    }
                    assert_eq!(r.slot("changes"),Some(&Value::Number(0.)));
                }
            }
            contacts(&mut r, w);
            println!("{w}x{h} rtl={rtl} toolbar and contacts ok");
        }
    }
}
