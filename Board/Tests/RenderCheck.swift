import CoreGraphics
import Foundation
import ImageIO

@main struct RenderCheck {
    static func main() throws {
        let mark = BoardMark(points: [CGPoint(x: -40, y: -12), CGPoint(x: 45, y: -12)], color: .oxide)
        let outside = BoardMark(points: [CGPoint(x: -100, y: 65)], color: .ink)
        let region = CGRect(x: -20, y: -20, width: 40, height: 40)
        let png = try BoardRender.png([mark, outside], region: region)
        let cropped = try BoardRender.png([mark], region: region)
        precondition(png == cropped)
        let image = CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithData(png as CFData, nil)!, 0, nil)!
        precondition(image.width == 120 && image.height == 120)
        let c = CGContext(
            data: nil, width: 120, height: 120, bitsPerComponent: 8, bytesPerRow: 480,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.draw(image, in: CGRect(x: 0, y: 0, width: 120, height: 120))
        let buffer = c.data!.assumingMemoryBound(to: UInt8.self)
        for x in [0, 60, 119] {
            precondition(buffer[(24 * 120 + x) * 4 + 1] < 100 && buffer[(96 * 120 + x) * 4 + 1] > 230)
        }
        print("PASS PNG orientation, both clipped edges and off-frame exclusion")
    }
}
