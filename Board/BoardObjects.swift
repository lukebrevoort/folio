#if canImport(SwiftUI)
    import SwiftUI

    struct ObjectTile: View {
        let item: BoardObject
        var body: some View {
            HStack(spacing: 12) {
                Canvas { context, size in
                    var camera = BoardCamera()
                    camera.fit(item.bounds, size, margin: 8)
                    context.withCGContext { ctx in
                        let offset = camera.screen(.zero, size)
                        ctx.translateBy(x: offset.x, y: offset.y)
                        ctx.scaleBy(x: camera.scale, y: camera.scale)
                        BoardRender.draw(item.marks, in: ctx, minimum: 1 / camera.scale)
                    }
                }.frame(width: 86, height: 60)
                    .background(Color(cgColor: BoardRender.chalk), in: RoundedRectangle(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.title).font(.headline).foregroundStyle(.primary).lineLimit(2)
                    Text(item.marks.count == 1 ? "1 stroke" : "\(item.marks.count) strokes")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }.accessibilityElement(children: .combine)
        }
    }

    struct BoardObjects: View {
        let store: BoardStore
        let board: BoardDocument
        let frame: CGRect?
        let choose: (BoardObject) -> Void
        @Environment(\.dismiss) private var dismiss
        @State private var items = [BoardObject]()
        @State private var unavailable = 0
        @State private var name = ""
        @State private var busy = true
        @State private var status = ""
        @State private var saved = false
        private var title: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

        private func save(_ frame: CGRect) {
            guard !busy && !saved && !title.isEmpty else { return }
            busy = true
            Task { @MainActor in
                defer { busy = false }
                do {
                    let item = try BoardObject(capturing: board, in: frame, title: title)
                    try await store.saveObject(item)
                    items.insert(item, at: 0)
                    saved = true
                    status = "Saved to Objects. Choose it below to place a copy."
                } catch { status = "Couldn’t save the object. Check storage and try again." }
            }
        }

        var body: some View {
            NavigationStack {
                List {
                    if let frame, !saved {
                        Section("Selected ink") {
                            if let selection = try? BoardObject(
                                capturing: board, in: frame, title: "Selection")
                            {
                                ObjectTile(item: selection)
                                Button("Duplicate on board") { choose(selection) }
                                TextField("Object name", text: $name)
                                Button("Save to Objects") { save(frame) }
                                    .disabled(title.isEmpty || title.count > 60 || title.utf8.count > 256)
                            } else {
                                Text(
                                    "Select whole strokes or an entire group. Choose up to 256 strokes and 12,000 points."
                                )
                            }
                        }
                    }
                    if !status.isEmpty { Text(status).accessibilityLabel(status) }
                    Section("Saved objects") {
                        if unavailable > 0 {
                            Text("Some objects couldn’t be read. Their files were left unchanged.")
                        }
                        if items.isEmpty && !busy {
                            Text("Circle ink with Lasso, then choose Save object to save your first symbol.")
                        }
                        ForEach(items) { item in
                            Button {
                                choose(item)
                            } label: {
                                HStack {
                                    ObjectTile(item: item)
                                    Image(systemName: "plus.circle").font(.title3)
                                }.contentShape(Rectangle())
                            }.accessibilityLabel("Place \(item.title), \(item.marks.count) strokes")
                        }
                    }
                }.buttonStyle(.automatic).disabled(busy)
                    .navigationTitle("Objects")
                    .toolbar { Button("Done") { dismiss() }.disabled(busy) }
                    .interactiveDismissDisabled(busy)
                    .task {
                        busy = true
                        defer { busy = false }
                        do { (items, unavailable) = try await store.objects() } catch {
                            status = "Couldn’t load Objects. Close and try again."
                        }
                    }
            }.tint(Color(cgColor: BoardRender.oxide))
        }
    }

    /// The ghost owns a temporary center. Only the toolbar's Place button commits ink.
    struct ObjectPlacement {
        let object: BoardObject
        var center: CGPoint

        func position(_ delta: CGSize, camera: BoardCamera, size: CGSize) -> CGPoint {
            let start = camera.screen(center, size)
            return camera.world(
                CGPoint(
                    x: min(size.width, max(0, start.x + delta.width)),
                    y: min(size.height, max(0, start.y + delta.height))), size)
        }

        func commit(to editor: inout BoardEditor, drag: CGSize?) throws {
            guard drag == nil else { throw BoardFault.invalid }
            try editor.place(object, at: center)
        }
    }

    struct PlacementPreview: View {
        let camera: BoardCamera
        let size: CGSize
        let placement: ObjectPlacement
        let move: (CGPoint) -> Void
        let drag: CGSize?

        private func point(_ delta: CGSize) -> CGPoint {
            placement.position(delta, camera: camera, size: size)
        }
        var body: some View {
            Canvas { ctx, extent in
                let marks = placement.object.preview(at: drag.map(point) ?? placement.center)
                let box = marks.reduce(CGRect.null) { $0.union($1.bounds) }
                ctx.withCGContext { context in
                    let origin = camera.screen(.zero, extent)
                    context.translateBy(x: origin.x, y: origin.y)
                    context.scaleBy(x: camera.scale, y: camera.scale)
                    let frame = box.insetBy(dx: -8 / camera.scale, dy: -8 / camera.scale)
                    context.setFillColor(BoardRender.teal.copy(alpha: 0.09)!)
                    context.fill(frame)
                    context.setStrokeColor(BoardRender.teal)
                    context.setLineWidth(1.5 / camera.scale)
                    context.setLineDash(phase: 0, lengths: [5 / camera.scale, 4 / camera.scale])
                    context.stroke(frame)
                    context.setLineDash(phase: 0, lengths: [])
                    BoardRender.draw(marks, in: context, minimum: 1 / camera.scale)
                }
            }.contentShape(Rectangle())
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Object position")
                .accessibilityAction(named: "Move up") { move(point(CGSize(width: 0, height: -16))) }
                .accessibilityAction(named: "Move down") { move(point(CGSize(width: 0, height: 16))) }
                .accessibilityAdjustableAction { direction in
                    move(point(CGSize(width: direction == .increment ? 16 : -16, height: 0)))
                }
        }
    }
#endif
