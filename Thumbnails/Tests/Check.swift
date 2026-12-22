import Foundation

// Linux fixture archive only. The production decoder is PencilKit.
struct Mark: Codable {
    let x, y: Int
    let color: String
}

func classify(_ request: ThumbnailRequest, _ data: Data) throws -> String {
    let (frame,scale) = try request.fit(ink: .null)
    precondition(frame.width * scale <= 160 && frame.height * scale <= 200)
    if let sheet = request.sheet {
        precondition(sheet.id == request.page && sheet.sourceIndex == 1 && request.source == Data([42]))
    }
    let marks = try JSONDecoder().decode([Mark].self, from: data)
    guard let m = marks.first else { return "blank" }
    let x = CGFloat(m.x) * scale, y = CGFloat(m.y) * scale
    return m.color + (x < frame.midX * scale && y < frame.midY * scale ? " upper left" : " lower right")
}

@main struct Check {
    @MainActor static func main() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent("book")
        let writer = try InkNotebook(directory: root)
        let blue = try JSONEncoder().encode([Mark(x:100,y:140,color:"blue")])
        let red = try JSONEncoder().encode([Mark(x:900,y:1100,color:"red")])
        let empty = Data("[]".utf8)
        var ids = [UUID]()
        for bytes in [blue,red,empty] {
            try await writer.create(blank: empty)
            let page = writer.active!
            ids.append(page)
            if let edit = writer.pages.replace(bytes,on:page) {
                let ok = try await writer.pages.persist(edit)
                precondition(ok)
            }
        }
        let turns = try OriginalPageTurns(originalID:WriterNavigation.originalID(writer),writer:writer)
        let book = try ThumbnailBook(ordinary:turns,paper:CGSize(width:1000,height:1250))
        let slot = ThumbnailSlot()
        var current: ThumbnailBook? = book
        var result: String?
        func show(_ id: UUID) async {
            await slot.show(id,current:{current},draw:{try classify($0,$1)},display:{result=$0})?.value
        }
        func files() throws -> [Data] {
            try (["folio-notebook.plist"]+ids.map{"folio-pages/"+$0.uuidString+".folio-page"}+["source.pdf"])
                .map { try Data(contentsOf:root.appendingPathComponent($0)) }
        }
        let source = Data([42])
        try source.write(to:root.appendingPathComponent("source.pdf"))
        let before = try files()
        for (id,expected) in zip(ids,["blue upper left","red lower right","blank"]) {
            await show(id)
            precondition(result==expected)
        }
        await show(UUID())
        precondition(result==nil)
        let box = CGRect(x:0,y:0,width:1250,height:1000)
        let geo = try PDFGeometry(media:box,crop:box,rotation:90)
        let pdf = ThumbnailBook(imported:PDFNotebook(package:UUID(),writer:writer,source:source,
            pages:ids.enumerated().map{.init(id:$0.element,sourceIndex:$0.offset,geometry:geo)}))
        current=pdf
        await show(ids[1])
        precondition(result=="red lower right")
        let stale = slot.show(ids[1],current:{current},draw:{try classify($0,$1)},display:{result=$0})
        current=book
        await stale?.value
        precondition(result==nil)
        let recycled = slot.show(ids[0],current:{current},draw:{try classify($0,$1)},display:{result=$0})
        await show(ids[2])
        await recycled?.value
        precondition(result=="blank")
        let after = try files()
        precondition(before==after)
        print("PASS committed blue/high-left, red/low-right, blank, unknown, PDF mapping, switch, reuse, five files unchanged")
        let started = DispatchSemaphore(value:0), resume = DispatchSemaphore(value:0)
        let old = slot.show(ids[0],current:{current},draw:{ req,bytes in
            started.signal()
            precondition(resume.wait(timeout:.now()+5) == .success)
            return try classify(req,bytes)
        },display:{result=$0})
        let ready = await Task.detached { started.wait(timeout:.now()+5) == .success }.value
        precondition(ready)
        let edit = writer.pages.replace(red,on:ids[0])!
        precondition(book.request(ids[0])==nil)
        let ok = try await writer.pages.persist(edit)
        precondition(ok)
        resume.signal()
        await old?.value
        precondition(result==nil)
        await show(ids[0])
        precondition(result=="red lower right")
        writer.renewPaperSession()
        await show(ids[0])
        precondition(result==nil)
        let final = try files()
        precondition(before.indices.filter{before[$0] != final[$0]} == [1])
        print("PASS pending, delayed revision refusal, fresh replacement, retired session, only fixture edit changed")
    }
}
