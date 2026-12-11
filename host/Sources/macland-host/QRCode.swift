// The pairing QR in the terminal (D79): CoreImage's generator, drawn with half-block characters
// (two QR rows per text line), dark modules on a light quiet zone so phones read it in either theme.

import CoreImage
import Foundation

enum QRCode {
    static func terminal(_ text: String) -> String? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(text.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let image = filter.outputImage else { return nil }
        let w = Int(image.extent.width), h = Int(image.extent.height)
        var bitmap = [UInt8](repeating: 0, count: w * h * 4)
        CIContext().render(image, toBitmap: &bitmap, rowBytes: w * 4, bounds: image.extent, format: .RGBA8, colorSpace: nil)
        // The generator adds a 1-module margin; QR wants 4.
        let quiet = 3, size = w + quiet * 2
        func dark(_ x: Int, _ y: Int) -> Bool {
            let qx = x - quiet, qy = y - quiet
            guard qx >= 0, qy >= 0, qx < w, qy < h else { return false }
            return bitmap[(qy * w + qx) * 4] < 128
        }
        let light = "\u{1B}[47m\u{1B}[30m", reset = "\u{1B}[0m"
        var out = ""
        for y in stride(from: 0, to: size, by: 2) {
            out += light
            for x in 0..<size {
                switch (dark(x, y), dark(x, y + 1)) {
                case (true, true): out += "█"
                case (true, false): out += "▀"
                case (false, true): out += "▄"
                case (false, false): out += " "
                }
            }
            out += reset + "\n"
        }
        return out
    }
}
