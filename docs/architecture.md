# Architecture and dependencies

The map describes the intended boundaries. Standalone prototypes need a separate integration check before they count as an Exact host.

```mermaid
flowchart TD
    A["Folio Contract UI"] --> B["Pinned Exact compiler"]
    B --> C["Compiled plan"]
    C --> D["Exact iPad host"]
    D --> E["Swift and PencilKit ink surface"]
    E --> F["Offline page identity and editable ink storage"]
```

| Boundary | Dependency and verification |
| --- | --- |
| Contract source to plan | Pinned Exact and Rust. Compile with the locked dependency graph on Linux. |
| Plan to native surface | Exact's iPad host, UIKit and Swift. Build and mount on a development Mac with a compatible iOS Simulator SDK. |
| Native ink to offline storage | PencilKit and Folio's storage boundary. Verify edits, page identity and recovery with synthetic data. Use a physical iPad for Apple Pencil input and relaunch checks. |
| Beta delivery | Verify the signed candidate on the dedicated release Mac before internal TestFlight delivery. |

See [verification](verification.md) for the toolchain pin, commands and evidence needed at each boundary.
