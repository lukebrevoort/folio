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
            .compute_layout(root, Offer::definite(width, 640.))
            .unwrap();
        let node = |r: &Runner<()>, id: &str| {
            let keys = r.kernel().find_by_test_id(id);
            assert_eq!(keys.len(), 1);
            r.kernel().node_by_key(keys[0]).unwrap().id
        };
        for (id, label) in [
            ("library-query", "Search library titles"),
            ("result-one", "Open Café, Pinned · Page 3 · Notes"),
        ] {
            let n = r.kernel().node(node(&r, id)).unwrap();
            assert_eq!(n.props.str(PropId::AccessibilityLabel), Some(label));
            let f = n.frame;
            assert!(
                f.width >= 44. && f.height >= 44. && f.x >= 0. && f.x + f.width <= width,
                "{f:?}"
            );
        }
        for (q, status) in [("busy", "search-busy"), ("none", "search-empty")] {
            r.dispatch(node(&r, "library-query"), Event::Input(q.into()))
                .unwrap();
            node(&r, status);
            assert!(r.kernel().find_by_test_id("result-one").is_empty());
        }
        r.dispatch(node(&r, "library-query"), Event::Input("cafe".into()))
            .unwrap();
        r.dispatch(node(&r, "result-one"), Event::Press).unwrap();
        assert_eq!(
            r.kernel()
                .node(node(&r, "receipt"))
                .unwrap()
                .props
                .str(PropId::Text),
            Some("one")
        );
        println!("PASS {width} labels, targets, busy, empty and selection");
    }
}
