// 画像の周囲にある単色の余白を測り、切り出すべき矩形を返す。
// --inspect を付けると、代わりに EXIF の向き、途中で切れていないか、画像を複数
// 含んでいないかを返す。--transparent を付けると、透けている画素があるかを返す。
//
// 切り出しもエンコードも行わない。実際に切り出すのは convert.sh が呼ぶ
// cwebp (-crop) と sips (-c/--cropOffset) で、このバイナリは矩形を返すだけ。
// 画像は読むだけで、どのファイルも書き換えない。向きも同じで、回すのは sips。
//
//   使い方: Trim <入力ファイル>
//           Trim --inspect <入力ファイル>
//           Trim --transparent <入力ファイル>
//
//   出力(stdout): 必ず 1 行。終了コードは常に 0。
//     "<x> <y> <w> <h> <W> <H>"  切り出すべき矩形と、元画像のピクセル寸法
//     "NONE"                     削る余白が無い / 全面が単色 / 触らない方がよい
//     "FAIL:<理由>"              画像として読めない (理由は 1 行のみ)
//
//   元画像の寸法まで返すのは、呼び出し側が矩形の妥当性を検証できるようにするため。
//   sips は範囲外の --cropOffset をエラーにせず黙ってクランプするので、
//   矩形が壊れていても「変換成功」になり、別の絵で元ファイルが削除されうる。
//
//   --inspect のとき: "<向き> OK" / "<向き> TRUNCATED" / "<向き> MULTIPLE"。
//   向きは 1〜8 のどれか 1 つで、情報が無い・読めないときは 1。
//   矩形は向きを適用する前のピクセル座標なので、切り出してから回すこと。
//   (sips -g orientation は常に <nil> を返すので使えない)
//   TRUNCATED は JPEG / PNG / HEIC / AVIF が途中で切れているとき。OK は「切れて
//   いるとは判定しなかった」の意味で、対象外の形式や読めないファイルも OK になる。
//   MULTIPLE は切れておらず、画像を 2 枚以上含むとき (動く GIF / WebP / PNG、
//   複数ページの TIFF など)。1 枚しか残らない変換で元ファイルを残すために使う。
//
//   --transparent のとき: "OPAQUE" / "TRANSPARENT"。
//   OPAQUE は、透けている画素が無いと確かめられたときだけ。読めないファイルも
//   TRANSPARENT になる。JPEG への変換で元ファイルを残すかどうかに使う。
//
// 余白の判定は完全一致のみ。1 ピクセルでも色が違えばそこで止める。
// JPEG のノイズが乗った余白は削り残るが、削りすぎるより削り足りない方に倒す。
//
// 単体でのビルドと実行:
//   /Library/Developer/CommandLineTools/usr/bin/swiftc \
//     -sdk /Library/Developer/CommandLineTools/SDKs/MacOSX.sdk \
//     -O -o /tmp/Trim Trim.swift && /tmp/Trim image.png

import CoreGraphics
import Foundation
import ImageIO

/// 理由を返して終わる。呼び出し側はトリムなしで変換を続けられるので、
/// 終了コードは常に 0 にする (失敗を変換の失敗に昇格させない)。
func fail(_ reason: String) -> Never {
	print("FAIL:\(reason)")
	exit(0)
}

func nothingToTrim() -> Never {
	print("NONE")
	exit(0)
}

let args = CommandLine.arguments
guard args.count >= 2, !args[1].isEmpty else { fail("引数なし") }

// 途中で切れているかを、ファイルの構造だけをたどって調べる。画素は展開しない。
//
// 展開しても分からないため。ImageIO も sips も、切れた画像の欠けた部分を灰色などで
// 埋めて成功を返す (切れた PNG は CGImageSourceGetStatusAtIndex も正常時と同じ値)。
//
// 判別は拡張子ではなく中身で行う。迷う構造は切れていないとみなし、後段に任せる。

/// 読むだけのバイト列。長さはビッグエンディアン。
struct Bytes {
	let base: UnsafePointer<UInt8>
	let count: Int

	/// 範囲は呼び出し側が確かめておくこと。
	func integer(at offset: Int, size: Int) -> UInt64 {
		(0 ..< size).reduce(0) { $0 << 8 | UInt64(base[offset + $1]) }
	}

	func tag(at offset: Int) -> String {
		String(decoding: UnsafeBufferPointer(start: base + offset, count: 4), as: UTF8.self)
	}

	func starts(with magic: [UInt8]) -> Bool {
		count >= magic.count && magic.indices.allSatisfy { base[$0] == magic[$0] }
	}
}

/// チャンクを IEND までたどる。IEND の後ろに余分なデータがあってもよい。
func pngIsTruncated(_ bytes: Bytes) -> Bool {
	var position = 8
	while bytes.count - position >= 12 {
		let length = bytes.integer(at: position, size: 4)
		if length > UInt64(bytes.count - position - 12) { return true }
		if bytes.tag(at: position + 4) == "IEND" { return false }
		position += 12 + Int(length)
	}
	return true
}

/// マーカーを最初の画像の EOI までたどる。後ろに別の画像や動画が続いてもよい。
///
/// 単に EOI (FF D9) を探してはいけない。Exif の中のサムネイルにも EOI があり、
/// 本体が切れていても見つかる。セグメントは長さの分だけ飛ばす。
func jpegIsTruncated(_ bytes: Bytes) -> Bool {
	var position = 2
	while position < bytes.count {
		// マーカーは FF で始まる。スキャンの圧縮データもここで読み飛ばす
		guard let found = memchr(bytes.base + position, 0xFF, bytes.count - position)
		else { return true }
		position = bytes.base.distance(to: found.assumingMemoryBound(to: UInt8.self)) + 1
		// FF が続くのは詰め物
		while position < bytes.count, bytes.base[position] == 0xFF { position += 1 }
		guard position < bytes.count else { return true }
		let marker = bytes.base[position]
		position += 1
		switch marker {
		case 0xD9:
			return false
		case 0x00, 0x01, 0xD0 ... 0xD8:
			// 長さを持たない (00 は圧縮データに現れた FF そのもの)
			continue
		default:
			guard bytes.count - position >= 2 else { return true }
			let length = Int(bytes.integer(at: position, size: 2))
			// 切れたのではなく壊れている
			if length < 2 { return false }
			if length > bytes.count - position { return true }
			position += length
		}
	}
	return true
}

/// 一番外側の箱をたどる (HEIC / AVIF)。
///
/// 箱がファイルに収まるかだけでは足りない。画素を持つ mdat の直前で切れると、
/// 残った箱はすべて収まる。size が 0 (終端まで) の箱は、切れていても分からない。
func heifIsTruncated(_ bytes: Bytes) -> Bool {
	var position = 0
	var hasIndex = false
	var hasPixels = false
	while position < bytes.count {
		let rest = bytes.count - position
		// 必要な箱が揃ったあとの半端なデータは、切れたとはみなさない
		guard rest >= 8 else { return !(hasIndex && hasPixels) }
		var size = bytes.integer(at: position, size: 4)
		let type = bytes.tag(at: position + 4)
		var minimum: UInt64 = 8
		if size == 0 {
			size = UInt64(rest)
		} else if size == 1 {
			minimum = 16
			size = rest >= 16 ? bytes.integer(at: position + 8, size: 8) : .max
		}
		// 切れたのではなく壊れている
		if size < minimum { return false }
		if size > UInt64(rest) { return type == "mdat" || !(hasIndex && hasPixels) }
		if type == "meta" || type == "moov" { hasIndex = true }
		if type == "mdat" { hasPixels = true }
		position += Int(size)
	}
	return !(hasIndex && hasPixels)
}

let jpegMagic: [UInt8] = [0xFF, 0xD8, 0xFF]

func isTruncated(_ data: Data) -> Bool {
	data.withUnsafeBytes { buffer -> Bool in
		guard let base = buffer.bindMemory(to: UInt8.self).baseAddress else { return false }
		let bytes = Bytes(base: base, count: buffer.count)
		if bytes.starts(with: jpegMagic) { return jpegIsTruncated(bytes) }
		if bytes.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) {
			return pngIsTruncated(bytes)
		}
		let brands: Set = ["heic", "heix", "heim", "heis", "hevc", "hevx",
		                   "mif1", "msf1", "avif", "avis"]
		if bytes.count >= 12, bytes.tag(at: 4) == "ftyp", brands.contains(bytes.tag(at: 8)) {
			return heifIsTruncated(bytes)
		}
		return false
	}
}

if args.count >= 3, args[1] == "--inspect" {
	// 画素は展開しない。プロパティだけ読む。
	let url = URL(fileURLWithPath: args[2])
	let source = CGImageSourceCreateWithURL(url as CFURL, nil)
	let properties = source.flatMap {
		CGImageSourceCopyPropertiesAtIndex($0, 0, nil) as? [CFString: Any]
	}
	let value = properties?[kCGImagePropertyOrientation] as? Int ?? 1
	let data = (try? Data(contentsOf: url, options: .mappedIfSafe)) ?? Data()
	// JPEG は 1 枚とみなす。カメラの写真には、確認用の縮小画像などを 2 枚目以降に
	// 持つもの (MPF) がある。数えると、ふつうの写真の元ファイルが残り続ける。
	let hasMultiple = !data.starts(with: jpegMagic) && source.map(CGImageSourceGetCount) ?? 0 > 1
	let state = isTruncated(data) ? "TRUNCATED" : hasMultiple ? "MULTIPLE" : "OK"
	print((1 ... 8).contains(value) ? value : 1, state)
	exit(0)
}

// 既知のフォーマット (sRGB / RGBA8) に正規化して展開する。
//
// CGImageAlphaInfo.last (non-premultiplied) は CGContext が受け付けず、
// エラーを出さずに nil を返すだけなので premultipliedLast を使う。
func rgbaPixels(of image: CGImage) -> [UInt8]? {
	let bytesPerRow = image.width * 4
	var pixels = [UInt8](repeating: 0, count: bytesPerRow * image.height)
	let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
		guard let space = CGColorSpace(name: CGColorSpace.sRGB),
		      let context = CGContext(data: buffer.baseAddress,
		                              width: image.width, height: image.height,
		                              bitsPerComponent: 8, bytesPerRow: bytesPerRow,
		                              space: space,
		                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
		else { return false }
		context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
		return true
	}
	return drawn ? pixels : nil
}

/// アルファを持つだけなら透過とはみなさない。全面が不透明なのにアルファ付きで
/// 書き出された PNG は多く、それを数えると元ファイルが残り続ける。
func isOpaque(_ url: URL) -> Bool {
	guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
	      let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
	else { return false }
	switch image.alphaInfo {
	case .none, .noneSkipFirst, .noneSkipLast:
		return true
	default:
		guard let pixels = rgbaPixels(of: image) else { return false }
		return stride(from: 3, to: pixels.count, by: 4).allSatisfy { pixels[$0] == 255 }
	}
}

if args.count >= 3, args[1] == "--transparent" {
	print(isOpaque(URL(fileURLWithPath: args[2])) ? "OPAQUE" : "TRANSPARENT")
	exit(0)
}

let url = URL(fileURLWithPath: args[1])
guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
      let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
else { fail("画像として読めない") }

let width = image.width
let height = image.height
guard width > 0, height > 0 else { fail("サイズが不正") }

// 16bit や P3 の画像でも、単色の余白は変換後も単色のままなので判定には影響しない。
// 透明な余白は RGB が 0 に潰れるが、余白どうしの比較なので判定は変わらない。
let bytesPerRow = width * 4
guard let pixels = rgbaPixels(of: image) else { fail("画像を展開できない") }

@inline(__always) func pixel(_ x: Int, _ y: Int) -> UInt32 {
	let i = y * bytesPerRow + x * 4
	return UInt32(pixels[i]) << 24 | UInt32(pixels[i + 1]) << 16
		| UInt32(pixels[i + 2]) << 8 | UInt32(pixels[i + 3])
}

func rowIsUniform(_ y: Int, _ color: UInt32, _ from: Int, _ to: Int) -> Bool {
	var x = from
	while x < to {
		if pixel(x, y) != color { return false }
		x += 1
	}
	return true
}

func columnIsUniform(_ x: Int, _ color: UInt32, _ from: Int, _ to: Int) -> Bool {
	var y = from
	while y < to {
		if pixel(x, y) != color { return false }
		y += 1
	}
	return true
}

// 4 辺それぞれについて、その辺の色を基準に同じ色が続く限り内側へ削る。
// 基準色を辺ごとに取り直すのは、片側だけに余白がある画像 (上に帯があるだけの
// スクリーンショットなど) を扱うため。既に削った分は走査範囲から外すので、
// 辺ごとに色が違っても破綻しない。
//
// 各段の前に残りの領域が空になっていないか確かめる。全面が単色の画像では
// 最初の走査だけで領域を使い切り、次の基準色を読むと範囲外になる。
var top = 0
var bottom = height
var left = 0
var right = width

var color = pixel(0, 0)
while top < bottom, rowIsUniform(top, color, left, right) { top += 1 }
if top >= bottom { nothingToTrim() }

color = pixel(0, bottom - 1)
while bottom > top, rowIsUniform(bottom - 1, color, left, right) { bottom -= 1 }
if bottom <= top { nothingToTrim() }

color = pixel(0, top)
while left < right, columnIsUniform(left, color, top, bottom) { left += 1 }
if left >= right { nothingToTrim() }

color = pixel(right - 1, top)
while right > left, columnIsUniform(right - 1, color, top, bottom) { right -= 1 }
if right <= left { nothingToTrim() }

let cropWidth = right - left
let cropHeight = bottom - top
if cropWidth == width, cropHeight == height { nothingToTrim() }

print("\(left) \(top) \(cropWidth) \(cropHeight) \(width) \(height)")
