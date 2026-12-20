import CoreGraphics
import CoreImage
import Foundation

/// QR codes for pairing links, as a module grid, a terminal drawing or an image.
public struct QRCode: Sendable {
    public let size: Int
    /// Row-major, top row first; true is a dark module.
    public let modules: [Bool]

    public init?(_ text: String) {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(text.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { return nil }
        let context = CIContext(options: [.useSoftwareRenderer: true])
        guard let image = context.createCGImage(output, from: output.extent.integral) else { return nil }
        let width = image.width
        let height = image.height
        guard width == height, width > 0 else { return nil }
        var pixels = [UInt8](repeating: 255, count: width * height)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let bitmap = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                         bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                         bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            bitmap.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        size = width
        modules = pixels.map { $0 < 128 }
    }

    public func isDark(x: Int, y: Int) -> Bool {
        guard x >= 0, y >= 0, x < size, y < size else { return false }
        return modules[y * size + x]
    }

    /// Two modules per character cell with half blocks and explicit colors, so it scans on dark and light themes.
    public func terminalString(quietZone: Int = 2) -> String {
        let black = "\u{1B}[30m", white = "\u{1B}[97m", whiteBackground = "\u{1B}[107m", blackBackground = "\u{1B}[40m"
        let reset = "\u{1B}[0m"
        var lines: [String] = []
        var y = -quietZone
        while y < size + quietZone {
            var line = ""
            for x in -quietZone..<(size + quietZone) {
                let top = isDark(x: x, y: y)
                let bottom = isDark(x: x, y: y + 1)
                line += (top ? black : white) + (bottom ? blackBackground : whiteBackground) + "▀"
            }
            lines.append(line + reset)
            y += 2
        }
        return lines.joined(separator: "\n")
    }

    /// A crisp image with `scale` pixels per module and a quiet zone of four modules.
    public func cgImage(scale: Int = 8, quietZone: Int = 4) -> CGImage? {
        let dimension = (size + quietZone * 2) * scale
        guard let context = CGContext(data: nil, width: dimension, height: dimension, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: dimension, height: dimension))
        context.setFillColor(gray: 0, alpha: 1)
        for y in 0..<size {
            for x in 0..<size where isDark(x: x, y: y) {
                // CoreGraphics' origin is bottom-left; row 0 is the top.
                let rect = CGRect(x: (x + quietZone) * scale, y: dimension - (y + quietZone + 1) * scale,
                                  width: scale, height: scale)
                context.fill(rect)
            }
        }
        return context.makeImage()
    }
}
