#if canImport(SwiftUI)
    import SwiftUI
    import UniformTypeIdentifiers

    struct BoardAccess {
        let catalog: BoardCatalog
        var failedJump = false
        let jump: @MainActor (UUID, BoardLink) async -> Bool
    }

    #if os(iOS)
        final class BoardInstance: ExactNativeInstance {
            private let host: UIHostingController<BoardLibrary>

            init(
                root: URL, events: ExactNativeEvents, access: BoardAccess, initialTitle: String?, resume: UUID?,
                close: @escaping @MainActor () -> Void
            ) throws {
                host = MainActor.assumeIsolated {
                    UIHostingController(
                        rootView: BoardLibrary(root: root, access: access, resume: resume, close: { close() },
                            title: initialTitle ?? "", creating: initialTitle != nil,
                            fromLibrary: initialTitle != nil)
                    )
                }
                super.init(events: events)
            }

            override var view: ExactNativeView { MainActor.assumeIsolated { host.view } }
            override var controller: UIViewController? { host }
        }
    #endif

    private let accent = Color(cgColor: BoardRender.oxide)
    private let paper = Color(cgColor: BoardRender.chalk)

    struct BoardLibrary: View {
        let root: URL
        let access: BoardAccess
        let resume: UUID?
        let close: () -> Void
        @State private var store: BoardStore?
        @State private var entries: [(id: UUID, title: String)] = []
        @State private var unavailable = 0
        @State private var document: BoardDocument?
        @State var title: String
        @State var creating: Bool
        @State var fromLibrary: Bool
        @FocusState private var naming: Bool
        @State private var busy = false
        @State private var error = ""

        private func run(_ operation: @escaping (BoardStore) async throws -> Void) {
            guard !busy else { return }
            busy = true
            error = ""
            Task { @MainActor in
                defer { busy = false }
                do {
                    let owner = try store ?? BoardStore(root: root)
                    store = owner
                    try await operation(owner)
                } catch {
                    self.error = "Couldn’t open the board library. Check storage and try again."
                }
            }
        }

        private func refresh() {
            run { owner in (entries, unavailable) = try await owner.list() }
        }

        private var name: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }

        private func createBoard() {
            let requested = name
            guard creating, !requested.isEmpty, requested.count <= 100 else { return }
            run { owner in
                document = try await owner.create(title: requested)
                fromLibrary = false
                creating = false
                title = ""
            }
        }

        @ViewBuilder private var creationActions: some View {
            Button("Cancel") {
                if fromLibrary { close() }
                else { creating = false; title = ""; refresh() }
            }.frame(minHeight: 44).keyboardShortcut(.cancelAction)
            Button("Create board", action: createBoard)
                .frame(minHeight: 44).buttonStyle(.borderedProminent)
                .disabled(name.isEmpty || name.count > 100)
        }

        var body: some View {
            Group {
                if let document, let store {
                    BoardWorkspace(
                        store: store, editor: BoardEditor(document: document), camera: document.camera,
                        access: access
                    ) {
                        self.document = nil
                        refresh()
                    }.id(document.id)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 18) {
                            if creating {
                                Text("New board").font(.system(.largeTitle, design: .serif, weight: .bold))
                                    .accessibilityAddTraits(.isHeader)
                                Text("Library › Boards")
                                TextField("Board name", text: $title).textFieldStyle(.roundedBorder)
                                    .disabled(busy)
                                    .frame(minHeight: 44).focused($naming).submitLabel(.done)
                                    .onSubmit(createBoard).onAppear { naming = true }
                                if name.count > 100 {
                                    Text("Use 100 characters or fewer.").foregroundStyle(accent)
                                }
                                if !error.isEmpty { Text(error) }
                                ViewThatFits(in: .horizontal) {
                                    HStack { creationActions }
                                    VStack(alignment: .leading) { creationActions }
                                }
                            } else {
                                Button("‹ Library", action: close).frame(minHeight: 44)
                                Text("Boards").font(.system(.largeTitle, design: .serif, weight: .bold))
                                Button("New board") { error = ""; creating = true }.frame(minHeight: 44)
                                    .buttonStyle(.borderedProminent)
                            }
                            if !creating && error.isEmpty {
                                Text("Write freely. Use Lasso to select ink or frame an area for export.")
                                if unavailable > 0 {
                                    Text("Some boards could not be read. Their files were left untouched.")
                                }
                                ForEach(entries, id: \.id) { entry in
                                    Button {
                                        run { owner in document = try await owner.load(entry.id) }
                                    } label: {
                                        HStack {
                                            Image(systemName: "rectangle.and.pencil.and.ellipsis")
                                            Text(entry.title).font(.headline)
                                            Spacer()
                                            Text(String(entry.id.uuidString.prefix(6))).font(
                                                .caption.monospaced())
                                            Image(systemName: "chevron.right")
                                        }.padding().background(.white, in: RoundedRectangle(cornerRadius: 15))
                                    }
                                }
                            } else if !creating {
                                Text(error)
                                Button("Retry", action: refresh)
                            }
                            if busy { ProgressView() }
                        }.frame(maxWidth: 760, alignment: .leading).padding(24).frame(maxWidth: .infinity)
                    }.disabled(busy).onAppear {
                        guard !creating, store == nil else { return }
                        if let resume {
                            run { owner in
                                do { document = try await owner.load(resume) } catch {
                                    self.error = "The linked board is unavailable. Retry to list your boards."
                                }
                            }
                        } else {
                            refresh()
                        }
                    }
                }
            }.tint(accent).background(paper).preferredColorScheme(.light)
        }
    }

    private struct BoardPNG: FileDocument {
        static let readableContentTypes: [UTType] = [.png]
        let data: Data
        init(data: Data) { self.data = data }
        init(configuration: ReadConfiguration) throws { throw BoardFault.invalid }
        func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
            FileWrapper(regularFileWithContents: data)
        }
    }

    struct BoardWorkspace: View {
        typealias Tool = BoardInput.Tool
        let store: BoardStore
        @State var editor: BoardEditor
        @State var camera: BoardCamera
        var access: BoardAccess? = nil
        @State private var picking = false
        @State private var directory = false
        @State private var jumping = false
        @State private var visible = false
        let close: () -> Void
        @State var selected = Set<UUID>()
        @State var input = BoardInput()
        @State var placement: ObjectPlacement?
        @GestureState private var objectDrag: CGSize? = nil
        @State private var objectsOpen = false
        @State private var contact: BoardPrecision.Contact?
        @State private var style = BoardMark.Style()
        @State private var erasing = Set<UUID>()
        @State private var choosingWidth = false
        @State private var choosingColor = false
        @Environment(\.colorScheme) private var colorScheme
        @State private var saving = false
        @State private var dirty = false
        @State private var retry = false
        @State private var notice = ""
        @State var region: CGRect?
        @State private var export: BoardPNG?
        @State private var exporting = false
        @State private var points: [CGPoint] = []
        @State private var pinching = false
        @GestureState private var touching = false
        @GestureState private var magnification: MagnifyGesture.Value?
        private var locked: Bool { retry || exporting || jumping }
        private var active: Bool { touching || magnification != nil }

        // Match the notebook WriterPalette's chalk, raised paper, ink,
        // selected fill, oxide and hairline in both appearances.
        private func chromeColor(_ light: UInt32, _ dark: UInt32) -> Color {
            let rgb = colorScheme == .dark ? dark : light
            return Color(red: Double((rgb >> 16) & 255) / 255,
                         green: Double((rgb >> 8) & 255) / 255,
                         blue: Double(rgb & 255) / 255)
        }
        private var chromePaper: Color { chromeColor(0xf8f5ed, 0x211f1c) }
        private var chromeRaised: Color { chromeColor(0xfffefa, 0x302d29) }
        private var chromeInk: Color { chromeColor(0x292722, 0xfaf6ed) }
        private var chromeAccent: Color { chromeColor(0x913b26, 0xffb499) }
        private var chromeSelected: Color { chromeColor(0xeee6d7, 0x3d352c) }
        private var chromeRule: Color { chromeColor(0xd9d2c6, 0x625a51) }

        private func persist() {
            dirty = true
            guard !saving else { return }
            saving = true
            notice = ""
            Task { @MainActor in
                defer { saving = false }
                do {
                    while dirty {
                        dirty = false
                        let result = try await store.save(editor.document, camera: camera)
                        try editor.acknowledge(result)
                    }
                    retry = false
                } catch {
                    dirty = true
                    retry = true
                    notice = "Board not saved. Keep this board open."
                }
            }
        }

        private func zoom(_ factor: CGFloat, size: CGSize) {
            camera.zoom(by: factor, at: CGPoint(x: size.width / 2, y: size.height / 2), size: size)
            persist()
        }

        private func clearSelection() {
            selected = []
            region = nil
        }

        private func bounds(_ marks: [BoardMark], _ ids: Set<UUID>) -> CGRect {
            marks.reduce(CGRect.null) { ids.contains($1.id) ? $0.union($1.bounds) : $0 }
        }

        private func corners(_ box: CGRect) -> [CGPoint] {
            [box.origin, CGPoint(x: box.maxX, y: box.minY),
             CGPoint(x: box.minX, y: box.maxY), CGPoint(x: box.maxX, y: box.maxY)]
        }

        private func handleBox(_ box: CGRect, scale: CGFloat) -> CGRect {
            // Keep a center drag area between the four touch targets, even on a hairline.
            box.insetBy(dx: -max(0, 24 / scale - box.width / 2),
                        dy: -max(0, 24 / scale - box.height / 2))
        }

        private func adjustment(_ p: CGPoint) -> (moving: Bool, anchor: CGPoint?) {
            guard let region, !selected.isEmpty else { return (false, nil) }
            let handles = corners(handleBox(region, scale: camera.scale))
            func distance(_ i: Int) -> CGFloat {
                hypot(handles[i].x - p.x, handles[i].y - p.y) * camera.scale
            }
            if let i = handles.indices.min(by: { distance($0) < distance($1) }),
               distance(i) <= 22 {
                return (true, corners(region)[3-i])
            }
            return (region.contains(p), nil)
        }

        private func sweep(_ a: CGPoint, _ b: CGPoint, size: CGSize) -> Set<UUID> {
            editor.document.erased(from: camera.world(a, size), to: camera.world(b, size),
                                   radius: 9 / camera.scale)
        }

        private func finish(_ values: [CGPoint], size: CGSize) {
            guard let start = values.first, let end = values.last else { return }
            let a = camera.world(start, size)
            let b = camera.world(end, size)
            notice = ""
            do {
                switch input.tool {
                case .pan:
                    camera.pan(CGPoint(x: end.x - start.x, y: end.y - start.y))
                case .draw:
                    guard let stroke = draft(values, size) else {
                        notice =
                            input.precision.mode == .adjust
                            ? "Drag a line endpoint to adjust it." : "Drag to draw a longer line."
                        return
                    }
                    try editor.applyStroke(stroke)
                case .erase:
                    let ids = erasing.union(sweep(values.dropLast().last ?? start, end, size: size))
                    guard !ids.isEmpty else { return }
                    try editor.editSelection(ids, from: a, to: b, erase: true)
                case .lasso:
                    let drag = adjustment(a)
                    if drag.moving {
                        guard a != b else { return }
                        try editor.editSelection(selected, from: a, to: b, anchor: drag.anchor)
                        region = bounds(editor.document.marks, selected)
                    } else {
                        let path = values.map { camera.world($0, size) }
                        let box = path.reduce(CGRect.null) { $0.union(CGRect(origin: $1, size: .zero)) }
                        if max(box.width, box.height) * camera.scale < 8 {
                            selected = editor.document.hit(a, tolerance: 9 / camera.scale)
                                .map { editor.document.expanded([$0]) } ?? []
                            region = selected.isEmpty ? nil : bounds(editor.document.marks, selected)
                        } else {
                            selected = editor.document.enclosed(by: path)
                            region = selected.isEmpty ? (min(box.width, box.height) > 0 ? box : nil)
                                : bounds(editor.document.marks, selected)
                        }
                        return
                    }
                }
                persist()
            } catch {
                notice = "Board limit reached. Move closer to the origin or start another board."
            }
        }

        private func draft(_ samples: [CGPoint], _ size: CGSize) -> BoardMark? {
            var mark = input.precision.preview(
                samples.map { camera.world($0, size) }, color: .ink, scale: camera.scale,
                marks: editor.document.marks)
            if input.precision.mode != .adjust { mark?.style = style }
            return mark
        }

        private func drawing(_ size: CGSize) -> some Gesture {
            DragGesture(minimumDistance: 0).updating($touching) { _, state, _ in state = true }
                .onChanged { value in
                    guard !pinching && magnification == nil else { return }
                    if points.isEmpty {
                        contact = BoardPrecision.Contact(camera: camera, size: size, tool: input.precision)
                    }
                    if input.tool == .erase {
                        erasing.formUnion(sweep(points.last ?? value.startLocation, value.location, size: size))
                    }
                    if input.tool == .pan || input.precision.mode != .freehand || points.isEmpty {
                        points = [value.startLocation]
                    }
                    points.append(value.location)
                }
                .onEnded { value in
                    defer { contact = nil; erasing = [] }
                    guard
                        contact?.admits(input.precision, camera, size) == true
                    else {
                        points = []
                        return
                    }
                    let samples = (points.isEmpty ? [value.startLocation] : points) + [value.location]
                    points = []
                    guard !locked && !pinching && magnification == nil else { return }
                    finish(samples, size: size)
                }
        }

        private func pinch(_ size: CGSize) -> some Gesture {
            MagnifyGesture().updating($magnification) { value, state, _ in state = value }
                .onChanged { _ in
                    contact = nil
                    erasing = []
                    pinching = true
                    points = []
                }
                .onEnded { value in
                    guard !locked else { return }
                    camera.zoom(by: value.magnification, at: value.startLocation, size: size)
                    persist()
                }
        }

        private func paint(_ context: CGContext, size: CGSize) {
            var outline: [CGPoint] = []
            var view = camera
            var marks = editor.document.marks
            var box = placement == nil ? region : nil
            if let pinch = magnification {
                view.zoom(by: pinch.magnification, at: pinch.startLocation, size: size)
            } else if touching, let start = points.first, let end = points.last {
                let a = camera.world(start, size)
                let b = camera.world(end, size)
                switch input.tool {
                case .pan: view.pan(CGPoint(x: end.x - start.x, y: end.y - start.y))
                case .draw:
                    if input.precision.mode == .freehand
                        || contact?.admits(input.precision, camera, size) == true,
                        let stroke = draft(points, size)
                    {
                        if input.precision.mode == .adjust,
                            let index = marks.firstIndex(where: { $0.id == stroke.id })
                        {
                            marks[index] = stroke
                        } else {
                            marks.append(stroke)
                        }
                    }
                case .erase:
                    marks.removeAll { erasing.contains($0.id) }
                case .lasso:
                    let drag = adjustment(a)
                    if drag.moving {
                        marks = editor.document.transformed(selected, from: a, to: b, anchor: drag.anchor)
                        box = bounds(marks, selected)
                    } else {
                        box = nil
                        outline = points.map { camera.world($0, size) }
                    }
                }
            }
            let origin = view.screen(.zero, size)
            var stride = view.scale * 24
            while stride < 16 { stride *= 2 }
            while stride > 40 { stride /= 2 }
            context.setFillColor(CGColor(gray: 0.6, alpha: 0.35))
            for x in Swift.stride(
                from: origin.x.truncatingRemainder(dividingBy: stride), to: size.width, by: stride)
            {
                for y in Swift.stride(
                    from: origin.y.truncatingRemainder(dividingBy: stride), to: size.height, by: stride)
                {
                    context.fill(CGRect(x: x, y: y, width: 1.5, height: 1.5))
                }
            }
            context.translateBy(x: origin.x, y: origin.y)
            context.scaleBy(x: view.scale, y: view.scale)
            context.setLineWidth(1 / view.scale)
            context.setStrokeColor(BoardRender.oxide.copy(alpha: 0.55)!)
            for link in editor.document.cards { context.stroke(link.region) }
            BoardRender.draw(marks, in: context, minimum: 1 / view.scale)
            if placement == nil && input.precision.mode == .adjust {
                context.setLineWidth(2 / view.scale)
                context.setFillColor(BoardRender.chalk)
                context.setStrokeColor(BoardRender.oxide)
                for line in marks where line.isSegment {
                    for endpoint in line.points {
                        let ring = CGRect(origin: endpoint, size: .zero).insetBy(
                            dx: -5 / view.scale, dy: -5 / view.scale)
                        context.fillEllipse(in: ring)
                        context.strokeEllipse(in: ring)
                    }
                }
            }
            if !outline.isEmpty {
                context.setStrokeColor(BoardRender.oxide)
                context.setLineWidth(2 / view.scale)
                context.setLineDash(phase: 0, lengths: [6 / view.scale, 4 / view.scale])
                context.beginPath()
                context.addLines(between: outline)
                context.closePath()
                context.strokePath()
            }
            if let box {
                let box = selected.isEmpty ? box : handleBox(box, scale: view.scale)
                context.setStrokeColor(BoardRender.oxide)
                context.setLineWidth(2 / view.scale)
                context.setLineDash(phase: 0, lengths: [6 / view.scale, 4 / view.scale])
                context.stroke(box)
                if !selected.isEmpty {
                    context.setLineDash(phase: 0, lengths: [])
                    context.setFillColor(BoardRender.chalk)
                    for p in corners(box) {
                        let ring = CGRect(origin: p, size: .zero).insetBy(dx: -5/view.scale, dy: -5/view.scale)
                        context.fillEllipse(in: ring)
                        context.strokeEllipse(in: ring)
                    }
                }
            }
        }

        private func map(_ size: CGSize) -> some View {
            let mini = CGSize(width: size.width < 408 ? 44 : 108, height: 54)
            let viewport = CGRect(
                origin: camera.world(.zero, size),
                size: CGSize(width: size.width / camera.scale, height: size.height / camera.scale))
            let transform = BoardCamera.overview(editor.document.bounds.union(viewport), mini)
            return Canvas { context, _ in
                context.withCGContext { ctx in
                    let origin = transform.screen(.zero, mini)
                    ctx.setStrokeColor(BoardRender.oxide)
                    ctx.stroke(transform.project(viewport, mini))
                    ctx.translateBy(x: origin.x, y: origin.y)
                    ctx.scaleBy(x: transform.scale, y: transform.scale)
                    BoardRender.draw(editor.document.marks, in: ctx, minimum: 1 / transform.scale)
                }
            }.frame(width: mini.width, height: mini.height)
                .background(.white, in: RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
                .onTapGesture { p in
                    guard !locked && !active else { return }
                    camera.jump(transform.world(p, mini))
                    persist()
                }.accessibilityLabel("Board overview")
        }

        private func toolButton(_ tool: Tool, icon: String, compact: Bool, nib: BoardMark.Nib? = nil, width: CGFloat? = nil, icons: Bool = true) -> some View {
            let title = nib?.rawValue.capitalized ?? tool.rawValue
            let current = input.tool == tool && (nib == nil || style.nib == nib)
            return Button {
                clearSelection()
                input.tool = tool
                if let nib { style.nib = nib }
                notice = ""
            } label: {
                HStack(spacing: 4) {
                    if icons { Image(systemName: icon).font(.system(size: width == nil ? 15 : 22)) }
                    if !compact { Text(title).font(.system(size: 16, weight: .semibold)).fixedSize() }
                }.padding(.horizontal, width == nil && !compact ? 8 : 0).frame(width: width, height: 44)
                    .frame(minWidth: 44, minHeight: 44)
                    .foregroundStyle(current ? chromeAccent : chromeInk)
                    .background(current ? chromeSelected : .clear, in: RoundedRectangle(cornerRadius: 10))
                    .overlay {
                        RoundedRectangle(cornerRadius: 10)
                            .strokeBorder(current ? chromeAccent : .clear, lineWidth: 2)
                    }
            }.accessibilityLabel(title).accessibilityAddTraits(current ? .isSelected : [])
        }

        private let colors: [(name: String, rgb: UInt32)] = [
            ("Graphite", 0x23272c), ("Blue", 0x1e52ad), ("Red", 0xad3946), ("Green", 0x317158),
            ("Ochre", 0xa46225), ("Purple", 0x6341a4), ("Slate", 0x697683), ("Coral", 0xcd675f),
            ("Gold", 0xc3892e), ("Teal", 0x338e83), ("Sky", 0x4d81c3), ("Plum", 0x964264)
        ]

        private var widths: some View {
            VStack(spacing: 10) {
                Text("Pen & width").font(.headline)
                HStack(spacing: 6) {
                    ForEach(BoardMark.Nib.allCases, id: \.self) { nib in
                        Button {
                            style.nib = nib
                            input.tool = .draw
                        } label: {
                            VStack(spacing: 4) {
                                Image(systemName: nib == .pen ? "pencil.tip" : nib == .pencil ? "pencil" : "highlighter")
                                Text(nib.rawValue.capitalized).font(.caption.weight(.semibold))
                            }.frame(minWidth: 64, minHeight: 54)
                                .foregroundStyle(style.nib == nib ? chromeAccent : chromeInk)
                                .background(style.nib == nib ? chromeSelected : chromeRaised, in: RoundedRectangle(cornerRadius: 10))
                        }.accessibilityAddTraits(style.nib == nib ? .isSelected : [])
                    }
                }
                Text(String(format: "%.2f pt", Double(style.width))).monospacedDigit()
                HStack {
                    Button("Fine") { style.size = 2.1 }.frame(minHeight: 44)
                    Button("Medium") { style.size = 3.35 }.frame(minHeight: 44)
                    Button("Bold") { style.size = 6.2 }.frame(minHeight: 44)
                }
                Slider(value: $style.size, in: 1...10, step: 0.05)
                    .accessibilityLabel("Pen size")
                    .accessibilityValue(String(format: "%.2f points", Double(style.width)))
                Button("Done") { choosingWidth = false }.frame(minHeight: 44)
            }.padding().frame(width: 260)
        }

        // Mirror the notebook's responsive palette dimensions. A tool's slot
        // remains fixed when another tool changes the contextual actions.
        private func strip(available: CGFloat) -> some View {
            let names = available >= 456
            let icons = !names || available >= 672
            let compact = available < 760
            let colorLabel = available >= 848
            let styleLabel = available >= 920
            let widthValue = available >= 760
            let colorWidth: CGFloat = colorLabel ? 120 : 50
            let styleWidth: CGFloat = styleLabel ? 184 : widthValue ? 124 : 50
            let rightWidth: CGFloat = compact ? (available < 360 ? 184 : 196)
                : 4 * 44 + 6 * 4 + 1 + colorWidth + styleWidth
            let gap: CGFloat = min(4, max(0, available * 0.1 - 32))
            func buttonWidth(_ text: CGFloat) -> CGFloat {
                names ? text + (icons ? 28 : 0) : (available < 375 ? 44 : 48)
            }
            return HStack(spacing: gap) {
                toolButton(.draw, icon: style.nib == .pen ? "pencil.tip" : style.nib == .pencil ? "pencil" : "highlighter",
                           compact: !names, nib: style.nib, width: buttonWidth(58), icons: icons)
                toolButton(.erase, icon: "eraser", compact: !names, width: buttonWidth(80), icons: icons)
                toolButton(.lasso, icon: "lasso", compact: !names, width: buttonWidth(72), icons: icons)
                Rectangle().fill(chromeRule).frame(width: 1, height: 24)
                HStack(spacing: 4) {
                    if input.tool == .lasso {
                        Button("Done") {
                            clearSelection()
                            input.tool = .draw
                        }.font(.callout.weight(.semibold)).frame(minWidth: 44, minHeight: 44)
                            .foregroundStyle(chromeAccent)
                    } else if input.tool == .erase {
                        Text("Stroke").font(.callout.weight(.semibold)).frame(minWidth: 88, minHeight: 44)
                            .foregroundStyle(chromeAccent).accessibilityLabel("Stroke eraser")
                    } else {
                        if !compact {
                            ForEach(Array(colors.prefix(3)), id: \.rgb) { tone in
                                Button {
                                    style.rgb = tone.rgb
                                    input.tool = .draw
                                    clearSelection()
                                } label: {
                                    Circle().fill(Color(cgColor: BoardRender.tone(.init(rgb: tone.rgb))))
                                        .frame(width: 18, height: 18)
                                        .padding(4)
                                        .overlay {
                                            Circle().strokeBorder(style.rgb == tone.rgb ? chromeAccent : .clear, lineWidth: 2)
                                        }
                                        .frame(width: 44, height: 44)
                                }.accessibilityLabel(tone.name + " ink")
                                    .accessibilityAddTraits(style.rgb == tone.rgb ? .isSelected : [])
                            }
                        }
                        Button { choosingColor = true } label: {
                            HStack(spacing: 4) {
                                Circle().fill(Color(cgColor: BoardRender.tone(.init(rgb: style.rgb))))
                                    .frame(width: 20, height: 20)
                                if colorLabel { Text("Color").font(.callout.weight(.semibold)) }
                                Image(systemName: "chevron.down").font(.system(size: 10))
                            }.frame(width: colorWidth, height: 44)
                        }.accessibilityLabel("Color palette")
                            .accessibilityValue(colors.first { $0.rgb == style.rgb }?.name ?? "Ink")
                            .popover(isPresented: $choosingColor) {
                                LazyVGrid(columns: Array(repeating: GridItem(.fixed(44)), count: 4)) {
                                    ForEach(colors, id: \.rgb) { tone in
                                        Button {
                                            style.rgb = tone.rgb
                                            input.tool = .draw
                                            clearSelection()
                                            choosingColor = false
                                        } label: {
                                            Circle().fill(Color(cgColor: BoardRender.tone(.init(rgb: tone.rgb))))
                                                .frame(width: 26, height: 26)
                                                .overlay {
                                                    if style.rgb == tone.rgb {
                                                        Image(systemName: "checkmark").foregroundStyle(.white)
                                                    }
                                                }.frame(width: 44, height: 44)
                                        }.accessibilityLabel(tone.name + " ink")
                                            .accessibilityAddTraits(style.rgb == tone.rgb ? .isSelected : [])
                                    }
                                }.padding().frame(width: 240)
                            }
                        Rectangle().fill(chromeRule).frame(width: 1, height: 24)
                        Button {
                            input.tool = .draw
                            clearSelection()
                            choosingWidth = true
                        } label: {
                            HStack(spacing: 5) {
                                if styleLabel { Text("Style").font(.callout.weight(.semibold)) }
                                Capsule().fill(chromeInk).frame(width: 20, height: style.width)
                                if widthValue {
                                    Text(String(format: "%.2f pt", Double(style.width))).font(.callout.weight(.semibold))
                                        .monospacedDigit()
                                }
                                Image(systemName: "chevron.down").font(.system(size: 10))
                            }.frame(width: styleWidth, height: 44)
                        }.accessibilityLabel("Width settings")
                            .accessibilityValue(String(format: "%.2f points", Double(style.width)))
                            .popover(isPresented: $choosingWidth) { widths }
                        Button {
                            choosePrecision(input.precision.mode == .freehand ? .line : .freehand)
                        } label: {
                            Image(systemName: "ruler").font(.system(size: 22)).rotationEffect(.degrees(-45)).frame(width: 44, height: 44)
                                .foregroundStyle(input.precision.mode == .freehand ? chromeInk : chromeAccent)
                                .background(input.precision.mode == .freehand ? .clear : chromeSelected,
                                            in: RoundedRectangle(cornerRadius: 10))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 10)
                                        .strokeBorder(input.precision.mode == .freehand ? .clear : chromeAccent, lineWidth: 2)
                                }
                        }.accessibilityLabel("Ruler")
                            .accessibilityAddTraits(input.precision.mode == .freehand ? [] : .isSelected)
                            .accessibilityHint("Draw straight lines or adjust their endpoints")
                    }
                }.frame(width: rightWidth)
            }.foregroundStyle(chromeInk)
                .padding(.horizontal, min(12, max(0, available * 0.1 - 32)))
                .padding(.vertical, 6)
                .background(chromeRaised, in: RoundedRectangle(cornerRadius: 16))
                .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(chromeRule, lineWidth: 1) }
                .shadow(color: .black.opacity(0.08), radius: 3, x: 0, y: 2)
        }

        private func choosePrecision(_ next: BoardPrecision.Mode) {
            guard !active && !locked else { return }
            input.choose(next)
            clearSelection()
            notice = ""
        }

        private func modeButton(_ title: String, _ mode: BoardPrecision.Mode, selected: Bool) -> some View {
            Button {
                choosePrecision(mode)
            } label: {
                Text(title).padding(.horizontal, 6).frame(minWidth: 44, minHeight: 44)
                    .foregroundStyle(selected ? Color.white : Color.primary)
                    .background(selected ? accent : .clear, in: RoundedRectangle(cornerRadius: 12))
            }.accessibilityAddTraits(selected ? .isSelected : [])
        }

        private var guideButtons: some View {
            HStack(spacing: 4) {
                modeButton("Freehand", .freehand, selected: false)
                modeButton("Line", .line, selected: input.precision.mode == .line)
                modeButton("Adjust", .adjust, selected: input.precision.mode == .adjust)
                Divider()
                Button {
                    input.precision.snap.toggle()
                } label: {
                    Text("15° snap").padding(.horizontal, 6).frame(minWidth: 44, minHeight: 44)
                        .foregroundStyle(input.precision.snap ? Color.white : Color.primary)
                        .background(
                            input.precision.snap ? Color(cgColor: BoardRender.teal) : .clear,
                            in: RoundedRectangle(cornerRadius: 12))
                }.accessibilityLabel("Snap to 15 degrees")
                    .accessibilityValue(input.precision.snap ? "On" : "Off")
            }.font(.subheadline.weight(.medium)).fixedSize(horizontal: true, vertical: false)
        }

        private var guide: some View {
            ViewThatFits(in: .horizontal) {
                guideButtons
                ScrollView(.horizontal, showsIndicators: true) { guideButtons }
            }.disabled(locked || active)
        }

        private var tools: some View {
            GeometryReader { proxy in
                strip(available: proxy.size.width)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }.disabled(locked || active)
        }

        private func navigation(_ size: CGSize, compact: Bool) -> some View {
            HStack(spacing: compact ? 0 : 8) {
                Button {
                    zoom(0.75, size: size)
                } label: {
                    Image(systemName: "minus").frame(width: 44, height: 44)
                }
                .accessibilityLabel("Zoom out")
                if !compact {
                    Text(camera.scale, format: .percent.precision(.fractionLength(0...1))).monospacedDigit()
                }
                Button {
                    zoom(4 / 3, size: size)
                } label: {
                    Image(systemName: "plus").frame(width: 44, height: 44)
                }
                .accessibilityLabel("Zoom in")
                Button(compact ? "Fit" : "Fit all") {
                    camera.fit(editor.document.bounds, size)
                    persist()
                }.frame(minWidth: 44, minHeight: 44)
                Button {
                    camera = BoardCamera()
                    persist()
                } label: {
                    Image(systemName: "scope").frame(width: 44, height: 44)
                }.accessibilityLabel("Origin")
            }
        }

        private func controls(_ size: CGSize) -> some View {
            HStack(spacing: size.width < 368 ? 0 : 4) {
                toolButton(.pan, icon: "hand.raised", compact: size.width < 640)
                ViewThatFits(in: .horizontal) {
                    navigation(size, compact: false)
                    navigation(size, compact: true)
                    ScrollView(.horizontal, showsIndicators: false) { navigation(size, compact: false) }
                }
                Spacer(minLength: 0)
                Button {
                    objectsOpen = true
                } label: {
                    if size.width >= 640 {
                        Label("Objects", systemImage: "square.stack.3d.up").padding(.horizontal, 8).frame(
                            minHeight: 44)
                    } else {
                        Image(systemName: "square.stack.3d.up").frame(width: 44, height: 44)
                    }
                }.accessibilityLabel("Objects").accessibilityHint("Place an object or save selected ink")
                    .disabled(saving || dirty)
                map(size)
            }.padding(.horizontal, size.width < 368 ? 4 : 10)
                .foregroundStyle(chromeInk).background(chromePaper).disabled(locked || active)
        }

        private func follow(_ link: BoardLink, _ access: BoardAccess) {
            guard !active && !locked && !saving && !dirty, access.catalog.available(link),
                editor.document.cards.contains(link)
            else { return }
            directory = false
            jumping = true
            notice = ""
            let snapshot = editor.document
            Task { @MainActor in
                defer { jumping = false }
                guard let current = try? await store.load(snapshot.id), current == snapshot,
                    visible, !Task.isCancelled, await access.jump(snapshot.id, link)
                else {
                    notice = "Couldn’t open this link. Check the board and notebook in Library."
                    return
                }
            }
        }

        private func card(_ link: BoardLink, _ access: BoardAccess) -> some View {
            Button {
                follow(link, access)
            } label: {
                Label(access.catalog.label(link), systemImage: "link")
                    .font(.callout.weight(.medium)).lineLimit(1).padding(.horizontal, 10)
                    .frame(minHeight: 44).background(.white, in: RoundedRectangle(cornerRadius: 10))
                    .foregroundStyle(access.catalog.available(link) ? accent : Color.secondary)
            }.disabled(!access.catalog.available(link) || locked || saving || dirty)
        }

        @ViewBuilder private func badges(_ size: CGSize) -> some View {
            if let access, !active && input.tool == .pan {
                ForEach(editor.document.cards) { link in
                    let box = camera.project(link.region, size)
                    if box.intersects(CGRect(origin: .zero, size: size)) {
                        let width = min(size.width, min(210, max(130, box.width)))
                        card(link, access).frame(width: width, alignment: .leading)
                            .position(
                                x: min(size.width - width / 2, max(width / 2, box.minX + width / 2)),
                                y: min(size.height - 22, max(22, box.minY - 22)))
                    }
                }
            }
        }

        private func linkSheet(_ access: BoardAccess, size: CGSize) -> some View {
            NavigationStack {
                List {
                    if picking, let region {
                        ForEach(access.catalog.books) { book in
                            DisclosureGroup(book.title) {
                                ForEach(Array(book.pages.enumerated()), id: \.element) { i, page in
                                    Button("Page " + String(i + 1)) {
                                        guard picking && !locked && !active else { return }
                                        picking = false
                                        do {
                                            try editor.attach(
                                                BoardLink(book: book.id, page: page, region: region))
                                            clearSelection()
                                            input.tool = .pan
                                            persist()
                                        } catch {
                                            notice = "Couldn’t link this region. Check its size and location."
                                        }
                                    }
                                }
                            }.disabled(!book.reachable)
                        }
                    } else {
                        ForEach(editor.document.cards) { link in
                            VStack(alignment: .leading) {
                                card(link, access).buttonStyle(.plain)
                                HStack {
                                    Button("Locate") {
                                        directory = false
                                        input.tool = .pan
                                        clearSelection()
                                        camera.fit(link.region, size, margin: 48)
                                        persist()
                                    }
                                    Spacer()
                                    Button("Unlink", role: .destructive) {
                                        directory = false
                                        do {
                                            try editor.detach(link.id)
                                            persist()
                                        } catch { notice = "Couldn’t remove this link." }
                                    }
                                }.buttonStyle(.borderless).frame(minHeight: 44)
                            }
                        }
                    }
                }.navigationTitle(picking ? "Link region to page" : "Linked pages")
                    .toolbar {
                        Button("Done") {
                            picking = false
                            directory = false
                        }
                    }
            }.tint(accent)
        }

        private func ghost(_ draft: ObjectPlacement, _ size: CGSize) -> some View {
            func move(_ next: CGPoint) {
                placement?.center = next
                notice = ""
            }
            return PlacementPreview(
                camera: camera, size: size, placement: draft, move: move, drag: objectDrag
            )
            .gesture(
                DragGesture(minimumDistance: 0).updating($objectDrag) { value, state, _ in
                    state = value.translation
                }.onEnded { value in
                    move(draft.position(value.translation, camera: camera, size: size))
                }
            )
            .onChange(of: size, initial: true) {
                placement?.center = draft.position(.zero, camera: camera, size: size)
            }
        }

        private func selectionAlignment(_ size: CGSize) -> Alignment {
            guard let region else { return .top }
            return camera.project(region, size).midY < size.height / 2 ? .bottom : .top
        }

        private var selectionDocument: BoardDocument {
            var copy = editor.document
            if !selected.isEmpty { copy.marks.removeAll { !selected.contains($0.id) } }
            return copy
        }

        private func placementBar() -> some View {
            HStack {
                Button("Cancel") {
                    placement = nil
                    notice = ""
                }.frame(minHeight: 44)
                Spacer()
                Text("Drag to position").font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("Place") {
                    guard let current = placement, objectDrag == nil, !locked && !saving && !dirty else {
                        return
                    }
                    do {
                        try current.commit(to: &editor, drag: objectDrag)
                        placement = nil
                        clearSelection()
                        input.tool = .lasso
                        selected = Set(editor.document.marks.suffix(current.object.marks.count).map(\.id))
                        region = bounds(editor.document.marks, selected)
                        persist()
                    } catch { notice = "Object exceeds Board limits. Move it inward or cancel." }
                }.buttonStyle(.borderedProminent).frame(minHeight: 44).disabled(objectDrag != nil)
            }.padding(.horizontal, 12).disabled(locked)
        }

        var body: some View {
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    Button(action: close) {
                        Image(systemName: "books.vertical").font(.system(size: 22))
                            .frame(width: 44, height: 44)
                    }.accessibilityLabel("Boards").disabled(saving || dirty)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(editor.document.title).font(.system(.headline, design: .serif)).lineLimit(1)
                        Text("Infinite board").font(.caption.weight(.medium)).lineLimit(1)
                    }.padding(.leading, 8).frame(maxWidth: .infinity, alignment: .leading)
                    if !editor.document.cards.isEmpty && access != nil {
                        Button {
                            directory = true
                        } label: {
                            Image(systemName: "link").frame(width: 44, height: 44)
                        }.accessibilityLabel("Linked pages").disabled(saving || dirty)
                    }
                    Button {
                        clearSelection()
                        editor.undo()
                        persist()
                    } label: {
                        Image(systemName: "arrow.uturn.backward").frame(width: 44, height: 44)
                    }.disabled(!editor.canUndo).accessibilityLabel("Undo")
                    Button {
                        clearSelection()
                        editor.redo()
                        persist()
                    } label: {
                        Image(systemName: "arrow.uturn.forward").frame(width: 44, height: 44)
                    }.disabled(!editor.canRedo).accessibilityLabel("Redo")
                }.padding(.horizontal, 6).padding(.top, 6)
                    .foregroundStyle(chromeInk).background(chromePaper)
                    .disabled(locked || active || placement != nil)
                if placement != nil {
                    placementBar().frame(height: 74).background(chromePaper)
                } else {
                    tools.frame(height: 74).background(chromePaper)
                }
                if !notice.isEmpty {
                    HStack {
                        Text(notice).font(.callout)
                        if retry { Button("Retry", action: persist).disabled(saving) }
                    }.padding(8)
                }
                Divider()
                GeometryReader { proxy in
                    let size = CGSize(width: proxy.size.width, height: max(1, proxy.size.height - 60))
                    VStack(spacing: 0) {
                        Canvas { ctx, extent in
                            ctx.withCGContext { paint($0, size: extent) }
                        }.frame(width: size.width, height: size.height)
                            .contentShape(Rectangle())
                            .accessibilityLabel("Board canvas")
                            .accessibilityHint(input.tool == .lasso ? "Circle ink, drag the selection or resize from a corner." : "Pinch to zoom.")
                            .gesture(drawing(size))
                            .simultaneousGesture(pinch(size))
                            .allowsHitTesting(!locked && placement == nil)
                            .onChange(of: touching) {
                                if !touching {
                                    contact = nil
                                    erasing = []
                                    points = []
                                    if magnification == nil { pinching = false }
                                }
                            }
                            .onChange(of: magnification != nil) { if !active { pinching = false } }
                            .overlay {
                                if let placement {
                                    ghost(placement, size)
                                } else {
                                    badges(size)
                                }
                            }
                            .overlay(alignment: .top) {
                                if placement == nil && input.precision.mode != .freehand {
                                    guide.frame(height: 54)
                                        .background(chromeRaised, in: RoundedRectangle(cornerRadius: 14))
                                        .padding(8)
                                }
                            }
                            .sheet(isPresented: $objectsOpen) {
                                BoardObjects(store: store, board: selectionDocument, frame: region) { item in
                                    guard !locked && !saving && !dirty && !active else { return }
                                    objectsOpen = false
                                    notice = ""
                                    placement = ObjectPlacement(object: item, center: camera.center)
                                }
                            }
                            .overlay(alignment: .bottom) {
                                if placement == nil && input.precision.mode != .freehand {
                                    Group {
                                        if touching, contact?.admits(input.precision, camera, size) == true,
                                            let line = draft(points, size), line.isSegment
                                        {
                                            let d = line.points
                                            let angle =
                                                atan2(d[0].y - d[1].y, d[1].x - d[0].x) * 180 / CGFloat.pi
                                            Text(String(format: "%.1f°", Double(angle))).monospacedDigit()
                                        } else {
                                            Text(
                                                input.precision.mode == .adjust
                                                    ? "Drag a line endpoint" : "Drag to draw a line")
                                        }
                                    }.font(.caption.weight(.medium)).padding(8)
                                        .background(.regularMaterial, in: Capsule()).padding(8)
                                        .allowsHitTesting(false)
                                }
                            }
                            .sheet(isPresented: $picking) { if let access { linkSheet(access, size: size) } }
                            .sheet(isPresented: $directory) {
                                if let access { linkSheet(access, size: size) }
                            }
                            .overlay(alignment: selectionAlignment(size)) {
                                if let region, !active && placement == nil {
                                    let layout =
                                        size.width < 550
                                        ? AnyLayout(VStackLayout(spacing: 2))
                                        : AnyLayout(HStackLayout(spacing: 16))
                                    layout {
                                        HStack(spacing: 16) {
                                            Button("Cancel") { clearSelection() }.frame(minHeight: 44)
                                            Button("Save object") { objectsOpen = true }.disabled(saving || dirty || selected.isEmpty)
                                                .frame(minHeight: 44)
                                        }
                                        HStack(spacing: 16) {
                                            if access != nil {
                                                Button("Link region") { picking = true }.disabled(
                                                    saving || dirty)
                                            }
                                            Button("Export PNG") {
                                                do {
                                                    export = BoardPNG(
                                                        data: try BoardRender.png(
                                                            selectionDocument.marks, region: region))
                                                    exporting = true
                                                } catch { notice = "Couldn’t render the selection." }
                                            }.buttonStyle(.borderedProminent)
                                        }.frame(minHeight: 44)
                                    }.padding(8).background(
                                        .regularMaterial, in: RoundedRectangle(cornerRadius: 14)
                                    )
                                    .disabled(locked)
                                }
                            }
                        Divider()
                        controls(size).frame(height: 59).disabled(placement != nil)
                    }
                }
            }
            .onAppear {
                visible = true
                if access?.failedJump == true {
                    notice = "Couldn’t open that saved page. The board is unchanged."
                }
            }
            .onDisappear { visible = false }
            .buttonStyle(.plain)
            .background(paper)
            .fileExporter(
                isPresented: $exporting, document: export, contentType: .png, defaultFilename: "Board selection"
            ) { result in
                export = nil
                if case .failure = result { notice = "PNG export did not finish." }
            }
        }
    }
#endif
