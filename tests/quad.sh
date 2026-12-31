#!/bin/bash
# 画像の向きと、AVIF を書き出せる環境かを調べるテスト用の部品。tests/run.sh と tests/bundle.sh が読み込む。
#
# 期待値を convert.sh と同じ sips の操作で作ると、操作の対応が間違っていても
# 気づけない。四隅の色が違う画像を使い、色の並びそのものを比べる。

# macOS 15 の sips は AVIF を読めるが書き出せない (sips --formats に Writable が
# 付かない)。書き出せる環境では "avif"、書き出せない環境では空にして、出力形式を
# 並べる所で使う。macOS 26 以降で書き出せなくなったら空にせず、テストを失敗させる。
# shellcheck disable=SC2034
avif_out="avif"
os_major=$(sw_vers -productVersion)
if [ "${os_major%%.*}" -lt 26 ] && ! grep -q '^public\.avif .*Writable' <<<"$(sips --formats 2>/dev/null)"; then
	avif_out=""
	echo "NOTE  この macOS は AVIF を書き出せないので、AVIF への変換は失敗として扱われることを確かめます"
fi

# 素材のファイルだけを大きくする (約 200 KB)。素材は小さいので、そのままだと変換後の
# 方が大きくなる。元より小さくなる変換を試すときに使う。画像の終わりより後ろに足す
# ので絵は変わらない。HEIC / AVIF の構造も崩さないよう、読み飛ばされる箱 (free) の
# 形にする。
#
# 画像の途中で切る素材には使わないこと。詰め物しか欠けなくなる。
pad_file() {
	# <画像>
	{
		printf '\0\3\15\100free'
		head -c 199992 /dev/zero
	} >>"$1"
}

# 左上から 赤・緑 / 青・黄 の 4 色に塗り分けた 240x160 の PNG を作る。
make_quad() {
	# <出力パス>
	{
		printf 'BM\106\0\0\0\0\0\0\0\66\0\0\0\50\0\0\0\2\0\0\0\2\0\0\0\1\0\30\0'
		printf '\0\0\0\0\20\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0'
		# BMP は下の行から、画素は青・緑・赤の順に並ぶ
		printf '\377\0\0\0\377\377\0\0'
		printf '\0\0\377\0\377\0\0\0'
	} >"$1.bmp"
	sips -s format png -z 160 240 "$1.bmp" --out "$1" >/dev/null 2>&1
	rm -f "$1.bmp"
	[ -s "$1" ]
}

# 表示したときの四隅の色を、左上・右上・左下・右下の順に R / G / B / Y の 4 文字で
# 返す。BMP は向きの印 (Orientation) を持てないので、sips は BMP へ書き出すときに
# 限り、印のとおりに画素を回す。
corners() {
	# <画像>
	local bmp offset bits height step row x y o c out=""
	bmp=$(mktemp -t dropvert-corners) || return 1
	sips -s format bmp -z 2 2 "$1" --out "$bmp" >/dev/null 2>&1
	offset=$(od -An -tu4 -j 10 -N 4 "$bmp" | tr -d ' ')
	height=$(od -An -td4 -j 22 -N 4 "$bmp" | tr -d ' ')
	bits=$(od -An -tu2 -j 28 -N 2 "$bmp" | tr -d ' ')
	step=$((bits / 8))
	row=$(((step * 2 + 3) / 4 * 4))
	for y in 0 1; do
		for x in 0 1; do
			# 高さが正なら下の行から並んでいる
			o=$((offset + x * step + (height > 0 ? 1 - y : y) * row))
			# shellcheck disable=SC2046
			set -- $(od -An -tu1 -j "$o" -N 3 "$bmp")
			c="B"
			[ "$2" -gt 128 ] && c="G"
			[ "$3" -gt 128 ] && c="R"
			[ "$2" -gt 128 ] && [ "$3" -gt 128 ] && c="Y"
			out="$out$c"
		done
	done
	rm -f "$bmp"
	printf '%s' "$out"
}

# 赤緑青黄の画像を、その向きで表示したときの四隅の色 (EXIF の定義から)
expected_corners() {
	# <向き 1-8>
	case "$1" in
	1) echo RGBY ;;
	2) echo GRYB ;;
	3) echo YBGR ;;
	4) echo BYRG ;;
	5) echo RBGY ;;
	6) echo BRYG ;;
	7) echo YGBR ;;
	8) echo GYRB ;;
	esac
}

# JPEG に向きの印を付ける (SOI の直後に、向きだけを持つ Exif を差し込む)。
# sips では印を付けられない。
tag_jpeg() {
	# <入力 JPEG> <向き 1-8> <出力>
	{
		printf '\377\330\377\341\0\42Exif\0\0MM\0\52\0\0\0\10\0\1\1\22\0\3\0\0\0\1\0'
		# shellcheck disable=SC2059
		printf "\\$(printf %o "$2")"
		printf '\0\0\0\0\0\0'
		tail -c +3 "$1"
	} >"$3"
}
