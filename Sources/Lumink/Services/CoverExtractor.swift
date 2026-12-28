import Foundation
import PDFKit
import CoreGraphics

/// Gera a capa do EPUB a partir do próprio PDF. Sem ela, o Calibre desenha uma
/// capa genérica só com título e autor.
enum CoverExtractor {
    static let height: CGFloat = 1600
    /// Quantas páginas iniciais olhar até achar uma que não esteja em branco.
    static let maxPagesToTry = 3

    /// Salva a capa em `url`. Retorna `false` se as primeiras páginas estão em
    /// branco ou não renderizam: aí fica a capa do Calibre.
    static func extract(from pdf: URL, to url: URL) -> Bool {
        guard let doc = PDFDocument(url: pdf) else { return false }
        for i in 0..<min(maxPagesToTry, doc.pageCount) {
            guard let page = doc.page(at: i) else { continue }
            do {
                let image = try PDFPageRenderer.render(page, height: height, box: .cropBox)
                guard let scan = Scan(image), let content = scan.contentRect() else { continue }
                let cover = scan.isFullBleed(content) ? (image.cropping(to: content) ?? image) : image
                try ImageEncoder.writeJPEG(cover, to: url, quality: 0.9)
                Log.convert.info("Capa: página \(i + 1), \(cover.width)×\(cover.height)")
                return true
            } catch {
                Log.convert.error("Capa: página \(i + 1) falhou: \(error.localizedDescription, privacy: .public)")
            }
        }
        return false
    }

    /// Pixels da página, para separar a arte das margens.
    private struct Scan {
        let width: Int, height: Int
        private let data: [UInt8]
        private let background: (Int, Int, Int)
        private static let tolerance = 24

        init?(_ image: CGImage) {
            let w = image.width, h = image.height
            var pixels = [UInt8](repeating: 0, count: w * h * 4)
            let ok: Bool = pixels.withUnsafeMutableBytes { buf in
                guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                          bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
                ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
                return true
            }
            guard ok, w > 20, h > 20 else { return nil }
            width = w; height = h; data = pixels
            // Cor da margem: a do canto superior esquerdo, um pouco para dentro.
            let o = (2 * w + 2) * 4
            background = (Int(pixels[o]), Int(pixels[o + 1]), Int(pixels[o + 2]))
        }

        private func isInk(_ x: Int, _ y: Int) -> Bool {
            let o = (y * width + x) * 4
            return abs(Int(data[o]) - background.0) > Self.tolerance
                || abs(Int(data[o + 1]) - background.1) > Self.tolerance
                || abs(Int(data[o + 2]) - background.2) > Self.tolerance
        }

        private func inkInRow(_ y: Int, _ xs: Range<Int>) -> Double {
            Double(xs.reduce(0) { $0 + (isInk($1, y) ? 1 : 0) }) / Double(xs.count)
        }

        private func inkInColumn(_ x: Int, _ ys: Range<Int>) -> Double {
            Double(ys.reduce(0) { $0 + (isInk(x, $1) ? 1 : 0) }) / Double(ys.count)
        }

        /// Menor retângulo com tudo que não é margem. `nil` = página em branco.
        func contentRect() -> CGRect? {
            // Ignora sujeira isolada de scanner.
            let minInk = 0.004
            let rows = 0..<height, columns = 0..<width
            guard let top = rows.first(where: { inkInRow($0, columns) > minInk }),
                  let bottom = rows.last(where: { inkInRow($0, columns) > minInk }),
                  let left = columns.first(where: { inkInColumn($0, rows) > minInk }),
                  let right = columns.last(where: { inkInColumn($0, rows) > minInk }),
                  right > left, bottom > top
            else { return nil }
            return CGRect(x: left, y: top, width: right - left + 1, height: bottom - top + 1)
        }

        /// A arte é um retângulo cheio, com formato de capa? Só então dá para cortar
        /// as margens: numa folha de rosto, o corte ficaria colado no texto.
        func isFullBleed(_ r: CGRect) -> Bool {
            let aspect = r.width / r.height
            guard (0.5...0.9).contains(aspect),
                  r.width * r.height >= 0.25 * CGFloat(width * height) else { return false }
            let inset = 4   // foge do serrilhado da borda
            let x0 = Int(r.minX), x1 = Int(r.maxX), y0 = Int(r.minY), y1 = Int(r.maxY)
            let sides = [inkInRow(y0 + inset, x0..<x1), inkInRow(y1 - 1 - inset, x0..<x1),
                         inkInColumn(x0 + inset, y0..<y1), inkInColumn(x1 - 1 - inset, y0..<y1)]
            return sides.allSatisfy { $0 > 0.7 }
        }
    }
}
