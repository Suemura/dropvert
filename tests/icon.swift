// AppKit が実際に返すアプリアイコンを元 PNG と比較する。アプリは起動しない。
// Usage: swift tests/icon.swift <Dropvert.app> <assets/Dropvert.png>
import AppKit
import CoreGraphics
import Foundation

guard CommandLine.arguments.count == 3,
      let reference = NSImage(contentsOfFile: CommandLine.arguments[2]) else {
    fputs("invalid icon test arguments / reference PNG\n", stderr)
    exit(1)
}
let actual = NSWorkspace.shared.icon(forFile: CommandLine.arguments[1])

func raster(_ image: NSImage, _ size: Int) -> [UInt8] {
    var pixels = [UInt8](repeating: 0, count: size * size * 4)
    pixels.withUnsafeMutableBytes { bytes in
        guard let context = CGContext(
            data: bytes.baseAddress, width: size, height: size,
            bitsPerComponent: 8, bytesPerRow: size * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                | CGBitmapInfo.byteOrder32Big.rawValue
        ) else { fatalError("could not create test bitmap") }
        let rect = CGRect(x: 0, y: 0, width: size, height: size)
        context.setFillColor(red: 0.5, green: 0.5, blue: 0.5, alpha: 1)
        context.fill(rect)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        NSGraphicsContext.current?.imageInterpolation = .high
        image.draw(in: rect, from: .zero, operation: .sourceOver,
                   fraction: 1, respectFlipped: false, hints: nil)
        NSGraphicsContext.restoreGraphicsState()
        context.flush()
    }
    return pixels
}

// CI ログから小サイズの実際の描画を目視できるよう、最近傍で拡大した PNG を出す。
func preview(_ pixels: [UInt8], _ size: Int, _ label: String) {
    let scale = 128 / size
    let side = size * scale
    var enlarged = [UInt8](repeating: 0, count: side * side * 4)
    for y in 0..<side {
        for x in 0..<side {
            let source = (y / scale * size + x / scale) * 4
            let target = (y * side + x) * 4
            for channel in 0..<4 {
                enlarged[target + channel] = pixels[source + channel]
            }
        }
    }
    guard let provider = CGDataProvider(data: Data(enlarged) as CFData),
          let cgImage = CGImage(width: side, height: side, bitsPerComponent: 8,
              bitsPerPixel: 32, bytesPerRow: side * 4,
              space: CGColorSpace(name: CGColorSpace.sRGB)!,
              bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue
                  | CGBitmapInfo.byteOrder32Big.rawValue),
              provider: provider, decode: nil, shouldInterpolate: false,
              intent: .defaultIntent),
          let png = NSBitmapImageRep(cgImage: cgImage).representation(using: .png, properties: [:])
    else { fatalError("could not encode icon preview") }
    print("ICON_PREVIEW \(label) \(size)px \(png.base64EncodedString())")
}

var failed = false
for size in [16, 32, 64, 128, 256] {
    let observed = raster(actual, size)
    let expected = raster(reference, size)
    if size <= 32 {
        preview(observed, size, "actual")
        preview(expected, size, "reference")
    }
    // 外側の透明余白に誤差を隠さない。OS ごとの縮小補間の差は許容する。
    let margin = size / 8
    var error = 0
    var samples = 0
    for y in margin..<(size - margin) {
        for x in margin..<(size - margin) {
            for channel in 0..<3 {
                let i = (y * size + x) * 4 + channel
                error += abs(Int(observed[i]) - Int(expected[i]))
                samples += 1
            }
        }
    }
    let mae = Double(error) / Double(samples * 255)
    let passed = mae <= 0.12
    print(String(format: "%@ AppKit icon %dpx: normalized MAE %.4f",
                 passed ? "PASS" : "FAIL", size, mae))
    if !passed { failed = true }
}
exit(failed ? 1 : 0)
