// Portable Contract replay. Dispatch by ID tests actions and computed layout.
// It bypasses host scrolling, physical hit testing and accessibility services.
use exact_kernel::{Kernel, PropId};
use exact_plan::Plan;
use exact_runner::{Event, Runner};
fn main() {
    let bytes = std::fs::read("app.plan").unwrap();
    let tests: serde_json::Value =
        serde_json::from_slice(&std::fs::read("tests.json").unwrap()).unwrap();
    let (mut taps, mut checks) = (0, 0);
    for t in tests["tests"].as_array().unwrap() {
        let mut r = Runner::boot(
            Plan::decode(&bytes).unwrap(),
            (),
            Kernel::with_monospace(),
            Default::default(),
            "/",
        )
        .unwrap();
        for step in t["steps"].as_array().unwrap() {
            let target = step["target"].as_str().unwrap_or("");
            let root = r.roots()[0];
            let size = &t["steps"][0];
            assert_eq!(size["op"], "size");
            r.kernel_mut()
                .compute_layout(
                    root,
                    exact_kernel::Offer::definite(
                        size["width"].as_f64().unwrap() as _,
                        size["height"].as_f64().unwrap() as _,
                    ),
                )
                .unwrap();
            if step["op"] == "size" {
                r.set_viewport(
                    step["width"].as_f64().unwrap() as _,
                    step["height"].as_f64().unwrap() as _,
                )
                .unwrap();
                continue;
            }
            let frame = |id: &str| {
                r.kernel()
                    .laid_out_frame(r.kernel().find_first_by_test_id(id).expect(id))
                    .expect(id)
                    .0
            };
            let width = size["width"].as_f64().unwrap() as f32;
            let height = size["height"].as_f64().unwrap() as f32;
            if step["op"] == "tap" {
                let f = frame(target);
                assert!(
                    f.width >= 44. && f.height >= 44. && f.x >= 0. && f.x + f.width <= width + 0.1,
                    "{target} {f:?}"
                );
                if target.starts_with("tile-") {
                    let port = frame("page-scroll");
                    let grid = frame("page-grid");
                    assert!(
                        port.height >= f.height
                            && f.y >= grid.y
                            && f.y + f.height <= grid.y + grid.height + 0.1,
                        "{target} {f:?} {port:?} {grid:?}"
                    );
                    if target == "tile-sheet-149" {
                        let mut last = None;
                        for n in 100..150 {
                            let tile = frame(&format!("tile-sheet-{n}"));
                            let label = frame(&format!("label-sheet-{n}"));
                            assert!(
                                tile.x >= 0.
                                    && tile.width >= 44.
                                    && tile.height >= 44.
                                    && tile.x + tile.width <= width + 0.1
                            );
                            assert!(
                                label.width > 0.
                                    && label.height > 0.
                                    && label.x >= tile.x
                                    && label.x + label.width <= tile.x + tile.width + 0.1
                            );
                            if let Some((x, y)) = last {
                                assert!(tile.y > y || (tile.y == y && tile.x > x));
                            }
                            last = Some((tile.x, tile.y));
                        }
                        println!(
                            "Checked 50 ordered tiles at {width}x{height}, scroll height {}, tile height {}, grid height {}",
                            port.height, f.height, grid.height
                        );
                    }
                } else {
                    assert!(
                        f.y >= 0. && f.y + f.height <= height + 0.1,
                        "{target} {f:?}"
                    );
                }
            }
            let node = r
                .kernel()
                .find_first_by_test_id(target)
                .and_then(|key| r.kernel().node_by_key(key));
            match step["op"].as_str().unwrap() {
                "tap" => {
                    let id = node.expect(target).id;
                    r.dispatch(id, Event::Press).unwrap();
                    taps += 1;
                }
                "expect-text" => {
                    assert_eq!(
                        node.expect(target).props.str(PropId::Text),
                        step["value"].as_str(),
                        "{step}"
                    );
                    checks += 1;
                }
                "expect-tree" => {
                    assert_eq!(Some(node.is_some()), step["present"].as_bool(), "{step}");
                    checks += 1;
                }
                _ => panic!("{step}"),
            }
        }
        println!("passed {}", t["name"]);
    }
    println!("{taps} presses {checks} assertions");
}
