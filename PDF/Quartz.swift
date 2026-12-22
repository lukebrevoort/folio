#if canImport(CoreGraphics) && canImport(CryptoKit)
import CoreGraphics
import CryptoKit
import Foundation

extension PDFReader {
    static let quartz = PDFReader(inspect: { bytes in
        guard let provider = CGDataProvider(data: bytes as CFData),
              let document = CGPDFDocument(provider),
              !document.isEncrypted else { throw PDFImportError.unsupported }
        guard (1...PDFImports.maxPages).contains(document.numberOfPages) else { throw PDFImportError.limit }
        return try (1...document.numberOfPages).map { number in
            try Task.checkCancellation()
            guard let page = document.page(at: number), let dictionary = page.dictionary
            else { throw PDFImportError.unsupported }
            var unit: CGPDFReal = 1
            if CGPDFDictionaryGetObject(dictionary, "UserUnit", nil) {
                guard CGPDFDictionaryGetNumber(dictionary, "UserUnit", &unit)
                else { throw PDFImportError.unsupported }
            }
            return try PDFGeometry(media: page.getBoxRect(.mediaBox), crop: page.getBoxRect(.cropBox),
                                   rotation: Int(page.rotationAngle), userUnit: unit)
        }
    }, sha256: { Data(SHA256.hash(data: $0)) })
}
#endif
