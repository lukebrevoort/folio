// Run the authored app with the pinned Linux build of Exact's Apple batch
// emitter. Inject only the result of writingState. No UIKit or JS runtime.
use exact_apple::Host;
use exact_js_value::{Shape, from_json_text};
use exact_kernel::{MonospaceMeasurer, NodeType, PropId};
use exact_runner::{DataError, DataSource, Value};
use std::{io::Read, path::Path};

struct Source {
    state: Value,
    ready: bool,
}
impl DataSource for Source {
    fn ready(&self) -> bool {
        self.ready
    }
    fn activate(&mut self) -> Result<(), DataError> {
        self.ready = true;
        Ok(())
    }
    fn query(&mut self, source: &str, args: &[Value]) -> Result<Value, DataError> {
        assert!(self.ready);
        assert_eq!(source, "writingState");
        assert_eq!(args, &[Value::str("ios")]);
        Ok(self.state.clone())
    }
}

fn main() {
    let path = std::env::args().nth(1).unwrap();
    let plan = contract::compile_path(Path::new(&path)).unwrap();
    let writing = plan
        .resources
        .iter()
        .find(|r| plan.str(r.name) == "writing")
        .unwrap();
    let shape = Shape::from_plan(&plan, writing.ty).unwrap();
    let mut input = String::new();
    std::io::stdin().read_to_string(&mut input).unwrap();
    let state = from_json_text(&input, &shape).unwrap();
    let (mut host, _) = Host::boot(
        &plan.encode(),
        Source {
            state,
            ready: false,
        },
        Box::new(MonospaceMeasurer::default()),
        820.,
        1100.,
    )
    .unwrap();
    assert!(
        host.runner()
            .kernel()
            .find_by_test_id("folio-ink")
            .is_empty()
    );
    let batch = host.activate_data();
    let kernel = host.runner().kernel();
    let keys = kernel.find_by_test_id("folio-ink");
    assert_eq!(keys.len(), 1);
    let node = kernel.node_by_key(keys[0]).unwrap();
    assert_eq!(node.node_type, NodeType::NativeView);
    assert!(node.frame.width > 0. && node.frame.height > 0.);
    assert_eq!(
        node.props.str(PropId::NativeViewModuleName),
        Some("folio-ink")
    );
    let blocked = std::env::args().nth(2).unwrap() == "blocked";
    for id in ["pages", "back-library"] {
        let keys = kernel.find_by_test_id(id);
        assert_eq!(keys.len(), 1);
        assert_eq!(
            kernel
                .node_by_key(keys[0])
                .unwrap()
                .props
                .bool(PropId::Disabled)
                .unwrap_or(false),
            blocked,
            "{id}"
        );
    }
    println!("{}", node.id);
    println!("{}", batch);
}
