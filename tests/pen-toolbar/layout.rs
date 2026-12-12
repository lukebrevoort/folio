// Exercise the production toolbar in the synthetic stroke fixture.
use exact_kernel::{Kernel, Offer, PropId};
use exact_plan::{Plan, Value};
use exact_runner::{Event, Runner};

fn main() {
    let bytes = std::fs::read("app.plan").unwrap();
    for (w, h) in [(320., 667.), (768., 1024.), (1194., 834.)] {
        let mut r = Runner::boot(
            Plan::decode(&bytes).unwrap(),
            (),
            Kernel::with_monospace(),
            Default::default(),
            "/",
        )
        .unwrap();
        r.set_viewport(w as _, h as _).unwrap();
        let mut baseline = None;
        let mut ink = None;
        let targets = [
            "favorite-23272c",
            "favorite-1e52ad",
            "favorite-ad3946",
            "favorite-317158",
            "palette-toggle",
            "preset-fine",
            "preset-medium",
            "preset-bold",
            "width-toggle",
        ];
        for (tap, selected) in [
            ("write-stroke", 6),
            ("pen-favorite-1e52ad", 6),
            ("pen-preset-fine", 5),
            ("write-stroke", 5),
            ("pen-preset-bold", 7),
            ("write-stroke", 7),
            ("pen-preset-medium", 6),
        ] {
            let id = r.kernel().find_first_by_test_id(tap).unwrap();
            r.dispatch(r.kernel().node_by_key(id).unwrap().id, Event::Press)
                .unwrap();
            let root = r.roots()[0];
            r.kernel_mut()
                .compute_layout(root, Offer::definite(w, h))
                .unwrap();
            let node = |name: &str| {
                r.kernel()
                    .node_by_key(r.kernel().find_first_by_test_id(name).expect(name))
                    .unwrap()
            };
            let sample = node("pen-sample-fine").style.background_color.unwrap();
            assert_eq!(*ink.get_or_insert(sample), sample);
            let bar = node("pen-toolbar").frame;
            let frames = targets.map(|key| node(&format!("pen-{key}")).frame);
            if baseline.is_none() {
                println!("{w}x{h} bar {} first preset {:?}", bar.height, frames[5]);
                baseline = Some(frames);
            }
            assert_eq!(baseline, Some(frames));
            assert_eq!(bar.height, if w == 320. { 96. } else { 44. });
            for (i, f) in frames.iter().enumerate() {
                assert!(
                    f.width >= 44.
                        && f.height >= 44.
                        && f.x >= 0.
                        && f.x + f.width <= w
                        && f.y >= bar.y
                        && f.y + f.height <= bar.y + bar.height,
                    "{f:?}"
                );
                for g in &frames[..i] {
                    assert!(
                        f.x >= g.x + g.width
                            || g.x >= f.x + f.width
                            || f.y >= g.y + g.height
                            || g.y >= f.y + f.height
                    );
                }
                if (5..8).contains(&i) {
                    let preset = node(&format!("pen-{}", targets[i]));
                    assert_eq!(
                        preset.props.str(PropId::AccessibilityPressed),
                        Some(if i == selected { "true" } else { "false" })
                    );
                    assert_eq!(
                        preset.style.border_width_top,
                        if i == selected { 2. } else { 0. }
                    );
                }
            }
        }
        assert_eq!(r.slot("color"), Some(&Value::str("#1e52ad")));
        for (i, expected) in ["#23272c / 3.35", "#1e52ad / 2.10", "#1e52ad / 6.20"]
            .iter()
            .enumerate()
        {
            let key = r
                .kernel()
                .find_first_by_test_id(&format!("stroke-{i}"))
                .unwrap();
            assert_eq!(
                r.kernel().node_by_key(key).unwrap().props.str(PropId::Text),
                Some(*expected)
            );
        }
        // White custom ink and an intermediate width should leave all
        // preset strokes visible and none of the preset buttons selected.
        r.act("chooseColor", vec![Value::str("#ffffff")]).unwrap();
        r.act("chooseWidth", vec![Value::Number(4.5)]).unwrap();
        for name in ["fine", "medium", "bold"] {
            let get = |key: &str| {
                r.kernel()
                    .node_by_key(r.kernel().find_first_by_test_id(key).unwrap())
                    .unwrap()
            };
            let preset = get(&format!("pen-preset-{name}"));
            assert_eq!(
                preset.props.str(PropId::AccessibilityPressed),
                Some("false")
            );
            assert_eq!(preset.style.border_width_top, 0.);
            assert_eq!(
                get(&format!("pen-sample-{name}")).style.background_color,
                ink
            );
        }
    }
}
