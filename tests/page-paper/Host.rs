// Replay the patched production plan with a synthetic writer and a
// deliberately delayed event from the previous paper menu.
use exact_kernel::Kernel;
use exact_runner::{DataError, DataSource, Event, Runner, Value, page::Platform};
use std::cell::Cell;
use std::rc::Rc;

fn s(value: &str) -> Value {
    Value::str(value)
}
struct Host(Rc<Cell<usize>>);

impl DataSource for Host {
    fn query(&mut self, name: &str, args: &[Value]) -> Result<Value, DataError> {
        use Value::{Bool, Number};
        let i = self.0.get();
        match name {
            "writingState" => Ok(Value::record(vec![
                Bool(true),
                Bool(true),
                Number(0.),
                s(""),
                Value::list(vec![Value::record(vec![s("A"), s("Page 1")])]),
                s("A"),
                s(["blank", "grid", "ruled"][i]),
                s(&format!("token-{i}")),
                Value::record(vec![
                    s("#23272c"),
                    Number(3.),
                    Value::list(vec![]),
                    Value::list(vec![]),
                ]),
                Bool(false),
                Bool(false),
                Bool(false),
                Bool(false),
                s("session"),
                Number(5.),
            ])),
            "zoomState" => Ok(Value::record(vec![s("zoom"), Number(1.), Bool(false)])),
            "savePaper" => {
                assert_eq!(
                    args,
                    [s("A"), s(&format!("token-{i}")), s(["grid", "ruled"][i])]
                );
                self.0.set(i + 1);
                Ok(Value::record(vec![Bool(true), s("")]))
            }
            _ => Err(DataError::UnknownSource(name.into())),
        }
    }
}

fn main() {
    let plan =
        contract::compile_path(&std::env::current_dir().unwrap().join("app.contract")).unwrap();
    let calls = Rc::new(Cell::new(0));
    let mut app = Platform::Ios.boot(|| {
        Runner::boot(
            plan,
            Host(calls.clone()),
            Kernel::with_monospace(),
            Default::default(),
            "/",
        )
        .unwrap()
    });
    let node = |r: &Runner<Host>, id: &str| {
        r.kernel()
            .node_by_key(r.kernel().find_first_by_test_id(id).expect(id))
            .unwrap()
            .id
    };
    let canvas = node(&app, "folio-ink");
    for (index, id) in ["paper-grid", "paper-ruled"].iter().enumerate() {
        // Presentation is native. Dispatch the actual choice handlers directly.
        node(&app, "paper-menu-button");
        let stale = node(&app, "paper-dot-grid");
        app.dispatch(node(&app, id), Event::Press).unwrap();
        assert_eq!(calls.get(), index + 1);
        let _ = app.dispatch(stale, Event::Press);
        assert_eq!(calls.get(), index + 1);
        assert_eq!(node(&app, "folio-ink"), canvas);
    }
    println!(
        "PASS production paper menu, two fresh sessions, two stale presses ignored, stable ink node"
    );
}
