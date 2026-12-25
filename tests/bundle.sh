#!/bin/bash
# ビルドしたアプリに同梱した WebP ツールのテスト。
#   使い方: ./tests/bundle.sh <Dropvert.app のパス>
#
# Homebrew の入っていない Mac を再現するため、PATH を「同梱先 + macOS 標準」だけに
# して、アプリに入っている convert.sh を呼ぶ。素材も出力も一時ディレクトリの中だけに
# 作り、アプリは起動しない。
set -u

# shellcheck source=quad.sh
. "$(dirname "$0")/quad.sh"

app="${1:-}"
res="$app/Contents/Resources"
tools="$res/webp"
if [ ! -x "$tools/cwebp" ] || [ ! -x "$tools/gif2webp" ]; then
	echo "同梱の WebP ツールがありません: $tools" >&2
	exit 1
fi

work=$(mktemp -d -t dropvert-bundle) || exit 1
[ -n "$work" ] || exit 1
trap 'rm -rf "$work"' EXIT

fail=0
check() {
	# <期待> <実際> <説明>
	if [ "$1" = "$2" ]; then
		printf 'PASS  %s\n' "$3"
	else
		printf 'FAIL  %s: 期待 [%s] / 実際 [%s]\n' "$3" "$1" "$2"
		fail=1
	fi
}

export PATH="$tools:/usr/bin:/bin:/usr/sbin:/sbin"
check "$tools/cwebp" "$(command -v cwebp)" "cwebp は同梱版"
check "$tools/gif2webp" "$(command -v gif2webp)" "gif2webp は同梱版"

for t in cwebp gif2webp; do
	# macOS に必ずあるもの以外に依存していると、Homebrew の無い Mac で起動できない
	check "" "$(otool -L "$tools/$t" | tail -n +2 | grep -vE '^[[:space:]]+(/usr/lib/|/System/)')" \
		"$t の依存先は macOS 標準だけ"
	codesign --verify --strict "$tools/$t" 2>/dev/null
	check "0" "$?" "$t の署名"
done
codesign --verify --deep --strict "$app" 2>/dev/null
check "0" "$?" "アプリ全体の署名"
version=$("$tools/cwebp" -version | head -1)
check "libwebp $version" "$(grep -x "libwebp $version" "$tools/THIRD_PARTY_LICENSES.txt")" \
	"ライセンス表示が同梱版の版と一致"

# 素材。8x8 の PNG から各形式を作り、動く GIF (1x1・2 コマ) はその場で書き出す。
printf '%s' 'iVBORw0KGgoAAAANSUhEUgAAAAgAAAAICAIAAABLbSncAAAAVUlEQVR42g3JMQHAMAgAMJRUCUpQwjkVKEEJipYjVyLii0dSNMNyxPMkRTMsR6QnKZphOaI8SdEMyxHtSYpmWI4YT1I0w3LEepKiGZYjzpMUzbDcfT+z3FSBJ+XiEgAAAABJRU5ErkJggg==' |
	base64 -D >"$work/seed.png"
# この PNG は libpng には読めない (sips は読める) ので、書き直したものを素材にする
sips -s format png "$work/seed.png" --out "$work/a_png.png" >/dev/null 2>&1
sips -s format jpeg "$work/a_png.png" --out "$work/a_jpeg.jpg" >/dev/null 2>&1
sips -s format tiff "$work/a_png.png" --out "$work/a_tiff.tiff" >/dev/null 2>&1
sips -s format heic -z 64 64 "$work/a_png.png" --out "$work/a_heic.heic" >/dev/null 2>&1
{
	printf 'GIF89a\1\0\1\0\200\0\0\0\0\0\377\377\377'
	printf '\41\371\4\0\12\0\0\0\54\0\0\0\0\1\0\1\0\0\2\2\104\1\0'
	printf '\41\371\4\0\12\0\0\0\54\0\0\0\0\1\0\1\0\0\2\2\114\1\0'
	printf '\73'
} >"$work/a_gif.gif"

for f in a_png.png a_jpeg.jpg a_tiff.tiff a_heic.heic a_gif.gif; do
	check "$work/${f%.*}.webp" "$("$res/convert.sh" "$work/$f" 85)" "$f を WebP へ変換"
done
# フレームは ANMF チャンクの数で数える (webpmux は同梱していない)
check "2" "$(LC_ALL=C grep -ao ANMF "$work/a_gif.webp" | wc -l | tr -d ' ')" "動く GIF のフレーム数"

# 向きの印が付いた画像。印を読む Trim はビルドした物にしか無いので、ここで確かめる。
make_quad "$work/quad.png"
sips -s format jpeg "$work/quad.png" --out "$work/quad.jpg" >/dev/null 2>&1
check "RGBY" "$(corners "$work/quad.jpg")" "(前提) 向きを調べる素材"
for n in 1 2 3 4 5 6 7 8; do
	tag_jpeg "$work/quad.jpg" "$n" "$work/o$n.jpg"
	sips -s format heic "$work/o$n.jpg" --out "$work/h$n.heic" >/dev/null 2>&1
	check "$n $n" "$("$res/Trim" --orientation "$work/o$n.jpg") $("$res/Trim" --orientation "$work/h$n.heic")" \
		"(前提) 向き $n の素材"
	for f in "o$n.jpg" "h$n.heic"; do
		for fmt in webp avif; do
			out=$("$res/convert.sh" "$work/$f" 85 "$fmt")
			# 印が残っていると、表示のときにもう一度回ってしまう
			check "$(expected_corners "$n") 1" "$(corners "$out") $("$res/Trim" --orientation "$out")" \
				"向き $n の ${f#*.} を $fmt へ変換"
		done
	done
	# JPEG と PNG では印が引き継がれ、それで正しく表示される
	out=$("$res/convert.sh" "$work/o$n.jpg" 85 png)
	check "$(expected_corners "$n") $n" "$(corners "$out") $("$res/Trim" --orientation "$out")" "向き $n の jpg を png へ変換"
done

if [ "$fail" -ne 0 ]; then
	echo "bundle: 失敗があります" >&2
	exit 1
fi
echo "bundle: すべて成功"
