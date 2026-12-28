import Foundation

func checkGeometry() throws {
    let media = CGRect(x: -40, y: -30, width: 320, height: 460)
    let crop = CGRect(x: -60, y: 20, width: 310, height: 380)
    let pdf = CGPoint(x: -15, y: 60)
    for (rotation, x, y) in [(0, 25, 340), (90, 40, 25), (180, 265, 40), (-90, 340, 265)] {
        let geometry = try PDFGeometry(media: media, crop: crop, rotation: rotation)
        precondition(geometry.crop == CGRect(x: -40, y: 20, width: 290, height: 380))
        let mark = CGPoint(x: x, y: y)
        precondition(geometry.paperPoint(pdf) == mark && geometry.pdfPoint(mark) == pdf)
        var viewport = PaperViewport(pageID: UUID(), paper: geometry.paperSize,
                                     size: CGSize(width: 820, height: 1180))!
        let token = viewport.begin()
        viewport.sample(token, scale: viewport.fitScale * 2, offset: CGPoint(x: 210, y: 300))
        viewport.end(token, cancelled: false)
        viewport.resize(to: CGSize(width: 1180, height: 820))
        let frame = viewport.frame
        let recovered = geometry.pdfPoint(frame.paperPoint(frame.viewPoint(mark)))
        precondition(abs(recovered.x - pdf.x) < 0.0001 && abs(recovered.y - pdf.y) < 0.0001)
    }
    precondition((try? PDFGeometry(media: media, crop: crop, rotation: 0, userUnit: 2)) == nil)
    precondition((try? PDFGeometry(media: media, crop: media.offsetBy(dx: 500, dy: 0), rotation: 0)) == nil)
    print("PASS clipped offset crop, four rotations, 2x zoom and resize")
}
