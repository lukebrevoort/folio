#if canImport(CoreGraphics)
    import Foundation
    import CoreGraphics
    import ImageIO
    import UniformTypeIdentifiers

    enum BoardRender {
        static let chalk = CGColor(red: 1, green: 0.988, blue: 0.949, alpha: 1)
        static let oxide = CGColor(red: 0.58, green: 0.23, blue: 0.15, alpha: 1)
        static let teal = CGColor(red: 0.13, green: 0.43, blue: 0.45, alpha: 1)
        static let ink = CGColor(red: 0.19, green: 0.22, blue: 0.21, alpha: 1)

        static func tone(_ style: BoardMark.Style) -> CGColor {
            let rgb = style.rgb
            return CGColor(red: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                           blue: CGFloat(rgb & 255) / 255,
                           alpha: style.nib == .marker ? 0.4 : style.nib == .pencil ? 0.68 : 1)
        }

        static func draw(_ marks: [BoardMark], in context: CGContext, minimum: CGFloat = 0) {
            context.setLineCap(.round)
            context.setLineJoin(.round)
            for mark in marks {
                guard let first = mark.points.first else { continue }
                let color = mark.style.map(tone) ?? (mark.color == .oxide ? oxide : mark.color == .teal ? teal : ink)
                let width = max(minimum, mark.width)
                if mark.points.allSatisfy({ $0 == first }) {
                    context.setFillColor(color)
                    context.fillEllipse(
                        in: CGRect(origin: first, size: .zero).insetBy(dx: -width / 2, dy: -width / 2))
                } else {
                    context.setStrokeColor(color)
                    context.setLineWidth(width)
                    context.beginPath()
                    context.addLines(between: mark.points)
                    context.strokePath()
                }
            }
        }

        static func png(_ marks: [BoardMark], region: CGRect) throws -> Data {
            guard region.width.isFinite, region.height.isFinite, region.minX.isFinite, region.minY.isFinite,
                region.width > 0, region.height > 0
            else { throw BoardFault.invalid }
            let scale = min(3, 2048 / max(region.width, region.height))
            let width = max(1, Int(ceil(region.width * scale)))
            let height = max(1, Int(ceil(region.height * scale)))
            guard
                let context = CGContext(
                    data: nil, width: width, height: height, bitsPerComponent: 8,
                    bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { throw BoardFault.limit }
            context.setFillColor(chalk)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            context.translateBy(x: 0, y: CGFloat(height))
            context.scaleBy(x: scale, y: -scale)
            context.translateBy(x: -region.minX, y: -region.minY)
            context.clip(to: region)
            draw(marks, in: context)
            let data = NSMutableData()
            guard let image = context.makeImage(),
                let destination = CGImageDestinationCreateWithData(
                    data, UTType.png.identifier as CFString, 1, nil)
            else { throw BoardFault.invalid }
            CGImageDestinationAddImage(destination, image, nil)
            guard CGImageDestinationFinalize(destination) else { throw BoardFault.invalid }
            return data as Data
        }
    }
#endif
