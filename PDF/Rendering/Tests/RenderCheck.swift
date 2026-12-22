import Foundation
#if canImport(PDFKit)
import CoreGraphics
#endif

private func check(_ condition: Bool, line: UInt = #line) {
    precondition(condition, "Underlay check failed at line \(line)")
}

private struct Probe: Encodable {
    let sheet: Int
    let step: String
    let size: CGSize
    let paper, visible: CGRect
    let point: CGPoint
    let hit: Bool
}

@MainActor
private final class RefuseFirstDecode {
    private var first = true

    func decode(_ data: Data) throws {
        if first {
            first = false
            throw PDFImportError.unavailable
        }
        check(data.isEmpty)
    }
}

@main @MainActor
private struct RenderCheck {
    private static func exercise(_ model: PDFUnderlay, _ binding: PDFUnderlay.Binding) -> [Probe] {
        let page = binding.page
        let second = page.sourceIndex == 1
        let pdf = second ? CGPoint(x: 281, y: 384) : CGPoint(x: 49, y: 351)
        let mark = second ? CGPoint(x: 364, y: 271) : CGPoint(x: 39, y: 49)
        var probes: [Probe] = []
        for size in [CGSize(width: 820, height: 1180), CGSize(width: 1180, height: 820),
                     CGSize(width: 320, height: 568)] {
            var viewport = PaperViewport(pageID: page.id, paper: page.geometry.paperSize, size: size)!
            func record(_ step: String) -> PDFUnderlay.Placement {
                let plan = model.place(binding, in: viewport)!
                check(model.accepts(plan, live: viewport))
                let scale = plan.frame.scale
                // Independent lower-left mapping for the fixture's two raw PDF boxes.
                func map(_ p: CGPoint) -> CGPoint {
                    second ? CGPoint(x: (p.y - 20) * scale, y: (320 - p.x) * scale)
                           : CGPoint(x: (p.x - 10) * scale, y: (p.y - 20) * scale)
                }
                check(plan.matchesQuartz(map))
                check(!plan.matchesQuartz { p in CGPoint(x: p.x * scale, y: p.y * scale) })
                check(!plan.matchesQuartz { p in CGPoint(x: map(p).y, y: plan.paperRect.width - map(p).x) })
                let view = plan.viewPoint(forPDF: pdf)
                let hit = plan.paperPoint(at: view)
                if let ink = hit {
                    check(abs(ink.x - mark.x) < 0.0001 && abs(ink.y - mark.y) < 0.0001)
                }
                // Resize preserves the center at relative zoom. A corner can leave the viewport.
                if step == "away" { check(hit == nil) }
                if step != "away" && step != "resize" { check(hit != nil) }
                if !plan.visibleRect.contains(CGPoint.zero) { check(plan.paperPoint(at: .zero) == nil) }
                probes.append(.init(sheet: page.sourceIndex, step: step, size: plan.frame.size,
                                    paper: plan.paperRect, visible: plan.visibleRect, point: view, hit: hit != nil))
                return plan
            }
            // A subpixel offset is different for painting. It is only
            // normalized once the idle canvas is known to be fitted.
            let real = viewport.frame
            let extent = CGSize(width: real.scale * real.paper.width, height: real.scale * real.paper.height)
            let rounded = CGPoint(x: real.offset.x + 0.25, y: real.offset.y)
            let observed = viewport.measured(size: size, scale: real.scale, offset: rounded)!
            check(observed.frame.offset == rounded)
            check(observed.fittedForTurn(minimum: real.scale, content: extent)?.frame == real)
            check(observed.fittedForTurn(minimum: real.scale, content: .zero) == nil)
            check(observed.fittedForTurn(minimum: real.scale * 0.95, content: extent) == nil)
            check(viewport.measured(size: .zero, scale: real.scale, offset: .zero) == nil)
            check(viewport.measured(size: size, scale: real.scale, offset: CGPoint(x: 9000, y: 9000)) == nil)
            check(viewport.measured(size: size, scale: .infinity, offset: .zero) == nil)
            let actual = model.place(binding, in: observed)!
            check(!model.accepts(actual, live: viewport))
            check(model.accepts(actual, live: observed))
            let fit = record("fit")
            let zoom = 2 * viewport.fitScale
            let offset = CGPoint(x: mark.x * zoom - size.width / 2, y: mark.y * zoom - size.height / 2)
            let token = viewport.begin()
            viewport.sample(token, scale: zoom, offset: offset)
            viewport.end(token, cancelled: false)
            let enlarged = record("zoom")
            check(!model.accepts(fit, live: viewport))
            viewport.resize(to: CGSize(width: size.height, height: size.width))
            let rotated = record("resize")
            check(!model.accepts(enlarged, live: viewport))
            let scale = viewport.frame.scale
            let center = CGPoint(x: mark.x * scale - size.height / 2, y: mark.y * scale - size.width / 2)
            let reveal = viewport.begin()
            viewport.sample(reveal, scale: scale, offset: center)
            viewport.end(reveal, cancelled: false)
            _ = record("reveal")
            let pan = viewport.begin()
            viewport.sample(pan, scale: 4 * viewport.fitScale,
                            offset: second ? .zero : CGPoint(x: 10_000, y: 10_000))
            viewport.end(pan, cancelled: false)
            _ = record("away")
            check(!model.accepts(rotated, live: viewport))
            viewport.resize(to: size)
            viewport.reset()
            let fresh = model.place(binding, in: viewport)!
            check(fresh != fit && fresh.frame == fit.frame && !model.accepts(fit, live: viewport) && model.accepts(fresh, live: viewport))
        }
        return probes
    }

    #if canImport(PDFKit) && canImport(CoreGraphics)
    /// Future Apple check. Draw a single fitted sheet in a disposable top-left context.
    private static func checkNative(_ notebook: PDFNotebook, page: PDFNotebook.Page) throws {
        let renderer = try PDFKitRenderer(notebook)
        let model = renderer.underlay
        let binding = model.bind(book: notebook.package, pageID: page.id, visit: notebook.writer.paperSession)!
        let size = page.geometry.paperSize
        let viewport = PaperViewport(pageID: page.id, paper: size, size: size)!
        let layout = model.place(binding, in: viewport)!
        let width = Int(size.width), height = Int(size.height)
        let bitmap = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                bytesPerRow: 4 * width, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: bitmap)!
        context.translateBy(x: 0, y: size.height)
        context.scaleBy(x: 1, y: -1)
        let original = context.ctm
        try renderer.draw(layout, live: viewport, in: context)
        check(context.ctm == original)
        let bytes = Data(bytes: context.data!, count: 4 * width * height)
        let first = page.sourceIndex == 0
        let offset = first ? (49 * width + 39) * 4 : (271 * width + 364) * 4
        check(bytes[offset + (first ? 0 : 2)] > 200 && bytes[offset + 1] < 70)
        check(bytes[offset + (first ? 2 : 0)] < 70 && bytes[offset + 3] == 255)
        model.detach(binding)
        do { try renderer.draw(layout, live: viewport, in: context); fatalError("Drew a retired background") }
        catch PDFImportError.mismatch {}
    }
    #endif

    static func main() async throws {
        let directory = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
        let store = PDFImports(root: directory.appendingPathComponent("imports"), reader: testReader)
        let receiptURL = directory.appendingPathComponent("receipt.json")
        if CommandLine.arguments[1] == "publish" {
            let receipt = try await store.publish(from: directory.appendingPathComponent("lecture.pdf"))
            try JSONEncoder().encode(receipt).write(to: receiptURL)
            return
        }
        let receipt = try JSONDecoder().decode(PDFReceipt.self, from: Data(contentsOf: receiptURL))
        let book = try await store.reopen(receipt)
        let writer = book.writer
        let first = book.pages[0], second = book.pages[1]
        check(writer.active == first.id)
        let model = PDFUnderlay(book)
        let turns = PDFPageTurns(book, settled: { true }, decode: RefuseFirstDecode().decode)
        let visit = writer.paperSession
        let a = model.bind(book: book.package, pageID: first.id, visit: visit)!
        let frame = PaperViewport(pageID: first.id, paper: first.geometry.paperSize,
                                  size: CGSize(width: 820, height: 1180))!
        let fit = model.place(a, in: frame)!
        check(model.bind(book: UUID(), pageID: first.id, visit: visit) == nil)
        check(model.bind(book: book.package, pageID: second.id, visit: visit) == nil)
        check(model.bind(book: book.package, pageID: first.id, visit: UUID()) == nil)
        check(model.accepts(fit, live: frame))
        let wrong = PaperViewport(pageID: first.id, paper: second.geometry.paperSize, size: frame.frame.size)!
        check(model.place(a, in: wrong) == nil && !model.accepts(fit, live: frame))
        let old = model.place(a, in: frame)!
        let replacement = model.bind(book: book.package, pageID: first.id, visit: visit)!
        let current = model.place(replacement, in: frame)!
        model.detach(a)
        check(model.place(a, in: frame) == nil && !model.accepts(old, live: frame))
        check(model.accepts(current, live: frame))
        print("PASS wrong book, page, visit, paper size and stale canvas rejected")

        var landscape = frame
        landscape.resize(to: CGSize(width: 1180, height: 820))
        let rotated = model.place(replacement, in: landscape)!
        check(model.accepts(rotated, live: landscape))
        let late = model.place(replacement, in: frame)!
        check(!model.accepts(late, live: landscape))
        let refreshed = model.place(replacement, in: landscape)!
        let otherID = PaperViewport(pageID: second.id, paper: landscape.frame.paper, size: landscape.frame.size)!
        check(!model.accepts(refreshed, live: otherID))
        check(model.accepts(refreshed, live: landscape))
        print("PASS reissued portrait after rotation refused, current landscape admitted")

        var probes = exercise(model, replacement)
        let held = model.place(replacement, in: frame)!
        guard case .page(let one)? = turns.committedLocation else { fatalError("Page one unavailable") }
        check(await turns.routes.openPage(second.id, from: one) == .refused)
        check(writer.active == first.id && model.accepts(held, live: frame))
        #if canImport(PDFKit) && canImport(CoreGraphics)
        try checkNative(book, page: first)
        #endif
        check(await turns.routes.openPage(second.id, from: one) == .selected)
        check(!model.accepts(held, live: frame))
        let b = model.bind(book: book.package, pageID: second.id, visit: writer.paperSession)!
        probes += exercise(model, b)
        #if canImport(PDFKit) && canImport(CoreGraphics)
        try checkNative(book, page: second)
        print("PASS Apple PDFKit and Quartz fitted marker pixels on both pages")
        #endif
        guard case .page(let two)? = turns.committedLocation else { fatalError("Page two unavailable") }
        check(await turns.routes.openPage(first.id, from: two) == .selected)
        check(model.bind(book: book.package, pageID: first.id, visit: visit) == nil)
        let back = model.bind(book: book.package, pageID: first.id, visit: writer.paperSession)!
        let latest = model.place(back, in: frame)!
        check(!model.accepts(held, live: frame) && model.accepts(latest, live: frame))
        model.detach(back)
        check(!model.accepts(latest, live: frame))
        print("PASS refusal retains original, fresh selection works, reversal and detach retire old placements")
        try JSONEncoder().encode(probes).write(to: directory.appendingPathComponent("probes.json"))
    }
}
