import Foundation

func luminance(_ rgb: Int) -> Double {
    func linear(_ value: Int) -> Double {
        let n = Double(value & 255) / 255
        return n <= 0.04045 ? n / 12.92 : pow((n + 0.055) / 1.055, 2.4)
    }
    return 0.2126 * linear(rgb >> 16) + 0.7152 * linear(rgb >> 8) + 0.0722 * linear(rgb)
}

for palette in [PaperPalette.light, .dark] {
    let paper = luminance(palette.sheet)
    let ratios = [palette.line, palette.dot].map { mark in
        let guide = luminance(mark)
        return (max(guide, paper) + 0.05) / (min(guide, paper) + 0.05)
    }
    print("line and dot contrast", ratios)
    precondition((1.5...2.5).contains(ratios[0]) && (2.5...4.5).contains(ratios[1]))
}

precondition(PaperTemplate.allCases.map(\.rawValue) == ["blank", "ruled", "grid", "dot-grid"])
for id in [nil, "", "future"] as [String?] {
    precondition(PaperTemplate(id: id) == .blank)
}

let size = CGSize(width: 432, height: 576)
let page = CGRect(origin: .zero, size: size)
for scale: CGFloat in [1, 2, 3] {
    for (pattern, count) in zip(PaperTemplate.allCases, [0, 17, 40, 391]) {
        var marks = [CGRect]()
        pattern.guides(in: size, scale: scale) { marks.append($0) }
        precondition(marks.count == count)
        for (index, mark) in marks.enumerated() {
            precondition(page.contains(mark))
            if pattern == .dotGrid {
                precondition(mark.midX == CGFloat(index % 17 + 1) * 24)
                precondition(mark.midY == CGFloat(index / 17 + 1) * 24)
                precondition(mark.size == CGSize(width: 2, height: 2))
            } else if mark.width == size.width {
                precondition(mark.height * scale == 1 && mark.minX == 0)
                precondition(mark.minY == CGFloat(index + 1) * (pattern == .ruled ? 32 : 24))
            } else {
                precondition(mark.width * scale == 1 && mark.height == size.height && mark.minY == 0)
                precondition(mark.minX == CGFloat(index - 22) * 24)
            }
        }
        pattern.guides(in: .zero, scale: scale) { _ in fatalError("empty page") }
        pattern.guides(in: size, scale: 0) { _ in fatalError("invalid scale") }
    }
}
print("12 layouts, 24 invalid inputs, 3 fallback IDs passed")
