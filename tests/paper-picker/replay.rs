// Inspect the compiled Exact tree, including every choice after each step.
use exact_kernel::{Kernel, Offer, PropId};
use exact_plan::Plan;
use exact_runner::{Event, Runner};

fn main() {
    let bytes = std::fs::read("app.plan").unwrap();
    let tests: serde_json::Value =
        serde_json::from_slice(&std::fs::read("tests.json").unwrap()).unwrap();
    let mut snapshots = 0;
    for test in tests["tests"].as_array().unwrap() {
        let mut r = Runner::boot(
            Plan::decode(&bytes).unwrap(),
            (),
            Kernel::with_monospace(),
            Default::default(),
            "/",
        )
        .unwrap();
        let steps = test["steps"].as_array().unwrap();
        let w = steps[0]["width"].as_f64().unwrap() as f32;
        let h = steps[0]["height"].as_f64().unwrap() as f32;
        r.set_viewport(w.into(), h.into()).unwrap();
        let key = |r: &Runner<()>, id: &str| r.kernel().find_first_by_test_id(id).expect(id);
        let ids = ["blank", "ruled", "grid", "dot-grid"];
        let buttons = ids.map(|id| key(&r, &format!("paper-{id}")));
        let watched = r.kernel().node_by_key(buttons[2]).unwrap().id;
        r.kernel_mut().watch_focus(Some(watched), false, None);
        let mut locked = false;
        for step in steps {
            let target = step["target"].as_str().unwrap_or("");
            match step["op"].as_str().unwrap() {
                "size" => (),
                "tap" => {
                    let id = r.kernel().node_by_key(key(&r, target)).unwrap().id;
                    r.dispatch(id, Event::Press).unwrap();
                    if target == "lock" {
                        locked = !locked;
                        if locked {
                            // Force an event even though a host should suppress it.
                            let id = r.kernel().node_by_key(buttons[0]).unwrap().id;
                            r.dispatch(id, Event::Press).unwrap();
                        }
                    }
                }
                "expect-text" => {
                    let n = r.kernel().node_by_key(key(&r, target)).unwrap();
                    assert_eq!(n.props.str(PropId::Text), step["value"].as_str(), "{step}");
                }
                _ => panic!("{step}"),
            }
            let root = r.roots()[0];
            r.kernel_mut()
                .compute_layout(root, Offer::definite(w, h))
                .unwrap();
            let k = r.kernel();
            assert!(!k.has_removed_focus());
            let receipt = k
                .node_by_key(key(&r, "receipt"))
                .unwrap()
                .props
                .str(PropId::Text)
                .unwrap();
            let raw = receipt.split(' ').next().unwrap();
            let selected = if raw == "unknown" { "blank" } else { raw };
            let group = key(&r, "paper-picker");
            assert_eq!(
                k.node_by_key(group)
                    .unwrap()
                    .props
                    .str(PropId::AccessibilityLabel),
                Some("Page paper")
            );
            let frames = buttons.map(|key| k.laid_out_frame(key).unwrap().0);
            let cols = if w < 300. { 2 } else { 4 };
            for (i, id) in ids.iter().enumerate() {
                assert_eq!(buttons[i], key(&r, &format!("paper-{id}")));
                let props = &k.node_by_key(buttons[i]).unwrap().props;
                let label = ["Blank paper", "Ruled paper", "Grid paper", "Dot grid paper"][i];
                assert_eq!(props.str(PropId::AccessibilityLabel), Some(label));
                assert_eq!(
                    props.str(PropId::AccessibilityPressed),
                    Some(if *id == selected { "true" } else { "false" })
                );
                assert_eq!(props.bool(PropId::Disabled).unwrap_or(false), locked);
                let f = frames[i];
                assert!(
                    f.width >= 44.
                        && f.height >= 44.
                        && f.x >= 0.
                        && f.y >= 0.
                        && f.x + f.width <= w
                        && f.y + f.height <= h,
                    "{w} {f:?}"
                );
                let caption = k.laid_out_frame(key(&r, &format!("label-{id}"))).unwrap().0;
                assert!(
                    caption.width > 0.
                        && caption.x >= f.x
                        && caption.x + caption.width <= f.x + f.width
                        && caption.y >= f.y
                        && caption.y + caption.height <= f.y + f.height,
                    "{caption:?} {f:?}"
                );
                if i % cols != 0 {
                    let prev = frames[i - 1];
                    assert!(prev.y == f.y && prev.x + prev.width <= f.x, "{frames:?}");
                }
                if i >= cols {
                    assert!(
                        frames[i - cols].y + frames[i - cols].height <= f.y,
                        "{frames:?}"
                    );
                }
            }
            if step["op"] == "size" {
                println!("{w} × {h}: {frames:?}");
            }
            snapshots += 1;
        }
        println!("passed {}", test["name"]);
    }
    assert_eq!(tests["tests"].as_array().unwrap().len(), 4);
    println!("{snapshots} accessibility and layout snapshots");
}
