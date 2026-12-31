// AppKit が実際に返すアプリアイコンを元 PNG と比較する。アプリは起動しない。
// Usage: swift tests/icon.swift <Dropvert.app> <assets/Dropvert.png> <stock.app>
import AppKit
import CoreGraphics
import Foundation

guard CommandLine.arguments.count == 4,
      let reference = NSImage(contentsOfFile: CommandLine.arguments[2]) else {
    fputs("invalid icon test arguments / reference PNG\n", stderr)
    exit(1)
}
let actual = NSWorkspace.shared.icon(forFile: CommandLine.arguments[1])
let stock = NSWorkspace.shared.icon(forFile: CommandLine.arguments[3])

func raster(_ image: NSImage, _ size: Int, inset: CGFloat = 0) -> [UInt8] {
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
        image.draw(in: rect.insetBy(dx: inset, dy: inset), from: .zero, operation: .sourceOver,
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

// 外側の透明余白に誤差を隠さない。OS ごとの縮小補間の差は許容する。
func normalizedMAE(_ observed: [UInt8], _ expected: [UInt8], _ size: Int) -> Double {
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
    return Double(error) / Double(samples * 255)
}

// macOS 26 の16pxは、実測で角丸プレートの外周が元画像よりおよそ1px広い。
// 解像度が極小のときだけ、中心を固定した最大1pxの余白差を許容する。
// 32px以上の比較方法・全サイズの色差閾値は変更しない。
func score(_ pixels: [UInt8], _ size: Int) -> (mae: Double, inset: CGFloat) {
    let insets: [CGFloat] = size == 16 ? [0, -0.5, -1, 0.5, 1] : [0]
    return insets.map { inset in
        (mae: normalizedMAE(pixels, raster(reference, size, inset: inset), size),
         inset: inset)
    }.min { $0.mae < $1.mae }!
}

var failed = false
for size in [16, 32, 64, 128, 256] {
    let observed = raster(actual, size)
    let expected = raster(reference, size)
    let raw = normalizedMAE(observed, expected, size)
    let best = score(observed, size)
    if size <= 32 {
        preview(observed, size, "actual")
        preview(expected, size, "reference")
    }
    let passed = best.mae <= 0.12
    print(String(format: "%@ AppKit icon %dpx: MAE %.4f (raw %.4f, inset %.1fpx)",
                 passed ? "PASS" : "FAIL", size, best.mae, raw, Double(best.inset)))
    if !passed { failed = true }

    // 寛容な余白補正によって既定 droplet や砂嵐を誤って合格させないことも検査する。
    if size <= 32 {
        let stockScore = score(raster(stock, size), size).mae
        var noise = [UInt8](repeating: 255, count: size * size * 4)
        for i in 0..<(size * size) {
            let value: UInt8 = (i * 37 + i / size * 11) % 7 < 3 ? 0 : 255
            for channel in 0..<3 { noise[i * 4 + channel] = value }
        }
        let noiseScore = score(noise, size).mae
        let controlsPassed = stockScore > 0.12 && noiseScore > 0.12
        print(String(format: "%@ negative controls %dpx: stock %.4f, noise %.4f",
                     controlsPassed ? "PASS" : "FAIL", size, stockScore, noiseScore))
        if !controlsPassed { failed = true }
    }
}
exit(failed ? 1 : 0)
