use exact_kernel::{Kernel, Offer, PropId};
use exact_runner::{Event, Runner};

fn main() {
    let path = std::env::current_exe()
        .unwrap()
        .with_file_name("app.contract");
    let plan = contract::compile_path(&path).unwrap();
    for width in [320., 768., 1194.] {
        let mut r = Runner::boot(
            plan.clone(),
            (),
            Kernel::with_monospace(),
            Default::default(),
            "/",
        )
        .unwrap();
        let root = r.roots()[0];
        r.kernel_mut()
            .compute_layout(root, Offer::definite(width, 768.))
            .unwrap();
        let node = |r: &Runner<()>, id: &str| {
            let keys = r.kernel().find_by_test_id(id);
            assert_eq!(keys.len(), 1, "{id}");
            r.kernel().node_by_key(keys[0]).unwrap().id
        };
        let press = |r: &mut Runner<()>, id: &str| {
            r.dispatch(node(r, id), Event::Press).unwrap();
        };
        let input = |r: &mut Runner<()>, value: &str| {
            r.dispatch(node(r, "query"), Event::Input(value.into()))
                .unwrap();
        };
        let read = |r: &Runner<()>, id: &str| {
            r.kernel()
                .node(node(r, id))
                .unwrap()
                .props
                .str(PropId::Text)
                .unwrap()
                .to_owned()
        };
        for large in [false, true] {
            if large {
                press(&mut r, "scale");
            }
            r.kernel_mut()
                .compute_layout(root, Offer::definite(width, 768.))
                .unwrap();
            for id in [
                "headline",
                "browse",
                "query",
                "section",
                "hit-pin",
                "title-pin",
                "detail-pin",
                "hit-recent",
                "title-recent",
                "detail-recent",
            ] {
                let n = r.kernel().node(node(&r, id)).unwrap();
                let f = n.frame;
                println!(
                    "{width} {large} {id} {} {} {} {} {}",
                    f.x,
                    f.y,
                    f.width,
                    f.height,
                    n.props.str(PropId::Text).unwrap_or("")
                );
                assert!(
                    f.width > 0. && f.height > 0. && f.x >= 0. && f.x + f.width <= width + 0.01,
                    "{id} {f:?}"
                );
                if id.starts_with("hit") || id == "browse" || id == "query" {
                    assert!(f.width >= 44. && f.height >= 44.);
                }
            }
        }
        assert_eq!(
            r.kernel()
                .node(node(&r, "hit-pin"))
                .unwrap()
                .props
                .str(PropId::AccessibilityLabel),
            Some("Open Tide pools, Pinned · Page 2 · Field notes")
        );
        press(&mut r, "lock");
        node(&r, "locked");
        press(&mut r, "hit-pin");
        press(&mut r, "browse");
        node(&r, "locked");
        assert!(r.kernel().find_by_test_id("opened").is_empty());
        press(&mut r, "lock");
        press(&mut r, "browse");
        node(&r, "library");
        press(&mut r, "find");
        input(&mut r, "late");
        node(&r, "waiting");
        assert!(r.kernel().find_by_test_id("hit-pin").is_empty());
        input(&mut r, "missing");
        assert_eq!(read(&r, "empty"), "No matching titles");
        input(&mut r, "Tide");
        assert!(r.kernel().find_by_test_id("hit-recent").is_empty());
        press(&mut r, "hit-pin");
        assert_eq!(read(&r, "selected"), "ED236735-B06F-47CA-89A9-370805EAAB4D");
        press(&mut r, "return");
        input(&mut r, "");
        press(&mut r, "hit-recent");
        assert_eq!(read(&r, "selected"), "B7897238-692A-4996-A7CE-F717CDBA2238");
        assert_eq!(read(&r, "dispatch-count"), "2");
        press(&mut r, "return");
        press(&mut r, "clear");
        assert_eq!(read(&r, "empty"), "No pinned or recent pages");
        println!("PASS {width} sizes, browse, save, stale, empty, pin, recent");
    }
}
