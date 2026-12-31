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

# ICNS に入っている画像の種類を、並び順に返す。圧縮された中身に同じ文字列が
# 現れうるので、文字列では探さず、見出しの長さをたどる。
icns_types() {
	local at=8 end hex len types=""
	end=$(($(wc -c <"$1")))
	hex=$(od -An -tx1 -N 8 "$1" | tr -d ' \n')
	if [ "$hex" != "69636e73$(printf '%08x' "$end")" ]; then
		printf 'BAD_HEADER'
		return
	fi
	while [ "$at" -lt "$end" ]; do
		hex=$(od -An -tx1 -j "$at" -N 8 "$1" | tr -d ' \n')
		len=$((16#0${hex:8:8}))
		# 長さが 0 だと進まず、終わらなくなる
		if [ "$len" -le 8 ] || [ $((at + len)) -gt "$end" ]; then
			printf 'BAD_CHUNK'
			return
		fi
		types="$types $(dd if="$1" bs=1 skip="$at" count=4 2>/dev/null)"
		at=$((at + len))
	done
	printf '%s' "${types# }"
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
check "Dropvert.icns" "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIconFile' "$app/Contents/Info.plist")" \
	"アプリアイコンの指定"
cmp -s "$res/Dropvert.icns" "$(dirname "$0")/../assets/Dropvert.icns"
check "0" "$?" "アプリアイコンはリポジトリの ICNS と一致"
sips -s format png "$res/Dropvert.icns" --out "$work/app-icon.png" >/dev/null 2>&1
check "0" "$?" "アプリアイコンは macOS で読み込める"
check "1" "$([ -s "$work/app-icon.png" ] && echo 1)" "アプリアイコンの画像が生成された"
# 128px 未満の PNG を入れると、小さい表示が壊れる (.claude/rules/build.md 参照)
check "ic07 ic08 ic09 ic10 ic13 ic14" "$(icns_types "$res/Dropvert.icns")" \
	"アプリアイコンは 128px 以上の画像だけ"
# macOS 26 では、この 2 つが残っていると既定のアイコンが表示される
check "" "$([ -e "$res/Assets.car" ] && echo 残っている)" "既定のアイコン (Assets.car) が無い"
/usr/libexec/PlistBuddy -c 'Print :CFBundleIconName' "$app/Contents/Info.plist" >/dev/null 2>&1
check "1" "$?" "既定のアイコンの指定 (CFBundleIconName) が無い"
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

# 元より大きくなって出力が捨てられないようにする
for f in a_png.png a_jpeg.jpg a_gif.gif; do pad_file "$work/$f"; done

for f in a_png.png a_jpeg.jpg a_tiff.tiff a_heic.heic a_gif.gif; do
	check "$work/${f%.*}.webp" "$("$res/convert.sh" "$work/$f" 85)" "$f を WebP へ変換"
done
# フレームは ANMF チャンクの数で数える (webpmux は同梱していない)
check "2" "$(LC_ALL=C grep -ao ANMF "$work/a_gif.webp" | wc -l | tr -d ' ')" "動く GIF のフレーム数"

# Trim --inspect の答えから、向きだけを返す
orient() {
	# <画像>
	local answer
	answer=$("$res/Trim" --inspect "$1")
	printf '%s' "${answer%% *}"
}

# 向きの印が付いた画像。印を読む Trim はビルドした物にしか無いので、ここで確かめる。
make_quad "$work/quad.png"
sips -s format jpeg "$work/quad.png" --out "$work/quad.jpg" >/dev/null 2>&1
check "RGBY" "$(corners "$work/quad.jpg")" "(前提) 向きを調べる素材"
for n in 1 2 3 4 5 6 7 8; do
	tag_jpeg "$work/quad.jpg" "$n" "$work/o$n.jpg"
	sips -s format heic "$work/o$n.jpg" --out "$work/h$n.heic" >/dev/null 2>&1
	pad_file "$work/o$n.jpg"
	check "$n $n" "$(orient "$work/o$n.jpg") $(orient "$work/h$n.heic")" \
		"(前提) 向き $n の素材"
	for f in "o$n.jpg" "h$n.heic"; do
		for fmt in webp $avif_out; do
			out=$("$res/convert.sh" "$work/$f" 85 "$fmt")
			# 印が残っていると、表示のときにもう一度回ってしまう
			check "$(expected_corners "$n") 1" "$(corners "$out") $(orient "$out")" \
				"向き $n の ${f#*.} を $fmt へ変換"
		done
	done
	# JPEG と PNG では印が引き継がれ、それで正しく表示される
	out=$("$res/convert.sh" "$work/o$n.jpg" 85 png)
	check "$(expected_corners "$n") $n" "$(corners "$out") $(orient "$out")" "向き $n の jpg を png へ変換"
done

# 途中で切れた画像。欠けた部分が埋まった出力を成功と数えると、元ファイルがゴミ箱へ
# 行く。どの出力形式でも、余白の削除や向きの補正が付いても、変換しないこと。
cutdir="$work/cut"
mkdir -p "$cutdir"
# 周囲に白い余白を付けて、余白の削除が働く素材にする
sips -s format png -p 200 280 --padColor FFFFFF "$work/quad.png" --out "$work/cut.png" >/dev/null 2>&1
sips -s format jpeg "$work/cut.png" --out "$work/cut.jpg" >/dev/null 2>&1
tag_jpeg "$work/cut.jpg" 6 "$work/cut6.jpg"
sips -s format heic "$work/cut.png" --out "$work/cut.heic" >/dev/null 2>&1
# 書き出せない macOS では、切れた AVIF の素材を作れない
cut_avif=""
if [ -n "$avif_out" ]; then
	cut_avif="cut.avif"
	sips -s format avif "$work/cut.png" --out "$work/cut.avif" >/dev/null 2>&1
fi
check "20 20 240 160 280 200" "$("$res/Trim" "$work/cut.png")" "(前提) 余白のある素材"

# 画素を持つ箱 (mdat) の直前の位置。箱の見出しは、長さ 4 バイトと種別 4 バイト。
before_mdat() {
	# <HEIC / AVIF>
	local at
	at=$(LC_ALL=C grep -abo mdat "$1" | head -1)
	printf '%s' $((${at%%:*} - 4))
}

# 1 件の素材を切って、全部の出力形式へ変換する
check_cut() {
	# <素材> <残すバイト数> <付ける名前> <説明>
	local fmt trim got="" want=""
	head -c "$2" "$work/$1" >"$cutdir/$3"
	for fmt in webp avif jpeg png; do
		for trim in 0 1; do
			case "$fmt:${3##*.}" in
			# 同じ形式は、余白を削らなければ変換の対象外
			avif:avif | jpeg:jpg | png:png) [ "$trim" = "0" ] && continue ;;
			esac
			out=$("$res/convert.sh" "$cutdir/$3" 85 "$fmt" "$trim")
			# 余白を測れないほど欠けた同じ形式の画像は、対象外のままでよい
			case "$fmt:${3##*.}:$out" in
			avif:avif:SKIP | jpeg:jpg:SKIP | png:png:SKIP) continue ;;
			esac
			got="$got$fmt$trim=$out "
			want="$want$fmt$trim=FAIL:画像が途中で切れている "
		done
	done
	check "$want" "$got" "$4"
	check "$3" "$(ls "$cutdir")" "$4 (元ファイルだけが残る)"
	rm -f "${cutdir:?}"/*
}
for f in cut.jpg cut6.jpg cut.png cut.heic $cut_avif; do
	check "OK" "$("$res/Trim" --inspect "$work/$f" | cut -d' ' -f2)" "切れていない $f"
	size=$(stat -f %z "$work/$f")
	check_cut "$f" $((size / 2)) "$f" "半分で切れた $f"
	check_cut "$f" $((size * 99 / 100)) "$f" "99% で切れた $f"
	check_cut "$f" $((size - 1)) "$f" "最後の 1 バイトが無い $f"
done
for f in cut.heic $cut_avif; do
	# 残った箱はどれもファイルに収まるので、長さだけを見ていると気づけない
	check_cut "$f" "$(before_mdat "$work/$f")" "$f" "画素の直前で切れた $f"
done
check_cut cut.jpg $(($(stat -f %z "$work/cut.jpg") / 2)) renamed.heic "拡張子が違う、切れた JPEG"
# 余白を削る同じ形式への変換が、上で SKIP として素通りしていないこと
head -c $(($(stat -f %z "$work/cut.png") - 1)) "$work/cut.png" >"$cutdir/cut.png"
check "FAIL:画像が途中で切れている" "$("$res/convert.sh" "$cutdir/cut.png" 85 png 1)" "切れた png→png (余白あり)"

# 読めないファイルは「切れている」にせず、今までどおりの理由を返す
echo bad >"$cutdir/bad.png"
: >"$cutdir/empty.png"
cp "$work/cut.png" "$cutdir/locked.png"
chmod 000 "$cutdir/locked.png"
for f in bad empty; do
	check "FAIL:画像として読み込めない（壊れているか、対応していない形式）" \
		"$("$res/convert.sh" "$cutdir/$f.png" 85 avif 2>/dev/null)" "$f.png の理由"
done
check "FAIL:読み取り権限なし" "$("$res/convert.sh" "$cutdir/locked.png" 85 avif 2>/dev/null)" "読み取れないファイルの理由"

# 画像を複数含むファイル。1 枚しか残らない変換では、元ファイルを残すよう KEEP: を
# 返すこと。どれも 64x64 の 2 枚入り。sips は 1 枚の画像しか作れないので、TIFF 以外は
# 埋め込んである。
multi="$work/multi"
mkdir -p "$multi"
sips -s format tiff -z 64 64 "$work/a_png.png" --out "$work/page.tiff" >/dev/null 2>&1
tiffutil -cat "$work/page.tiff" "$work/page.tiff" -out "$multi/pages.tiff" >/dev/null 2>&1
printf '%s' 'R0lGODlhQABAAIEAAP8AAAAAAAAAAAAAACH/C05FVFNDQVBFMi4wAwEAAAAh+QQACgAAACwAAAAAQABAAAAIaQABCBxIsKDBgwgTKlzIsKHDhxAjSpxIsaLFixgzatzIsaPHjyBDihxJsqTJkyhTqlzJsqXLlzBjypxJs6bNmzhz6tzJs6fPn0CDCh1KtKjRo0iTKl3KtKnTp1CjSp1KtarVq1izagUQEAAh+QQBCgABACwAAAAAQABAAIEAAP8AAAAAAAAAAAAIaQABCBxIsKDBgwgTKlzIsKHDhxAjSpxIsaLFixgzatzIsaPHjyBDihxJsqTJkyhTqlzJsqXLlzBjypxJs6bNmzhz6tzJs6fPn0CDCh1KtKjRo0iTKl3KtKnTp1CjSp1KtarVq1izagUQEAA7' |
	base64 -D >"$multi/anim.gif"
printf '%s' 'iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAIAAAAlC+aJAAAACGFjVEwAAAACAAAAAPONk3AAAAAaZmNUTAAAAAAAAABAAAAAQAAAAAAAAAAAAAEACgAAs5X8NQAAAF9JREFUeJztz0ENACAQwDDAv+dDBI+GZFWw7Vl/OzrgVQNaA1oDWgNaA1oDWgNaA1oDWgNaA1oDWgNaA1oDWgNaA1oDWgNaA1oDWgNaA1oDWgNaA1oDWgNaA1oDWgPaBVKFAX916+wIAAAAGmZjVEwAAAABAAAAQAAAAEAAAAAAAAAAAAABAAoAACjmFuEAAABkZmRBVAAAAAJ4nO3PQQ0AIBDAsAP/nkEEj4ZkVbCtmTM/2zrgVQNaA1oDWgNaA1oDWgNaA1oDWgNaA1oDWgNaA1oDWgNaA1oDWgNaA1oDWgNaA1oDWgNaA1oDWgNaA1oDWgPaBVCHAX8eG+EpAAAAAElFTkSuQmCC' |
	base64 -D >"$multi/anim.png"
printf '%s' 'UklGRoQAAABXRUJQVlA4WAoAAAACAAAAPwAAPwAAQU5JTQYAAAAAAAAAAABBTk1GKAAAAAAAAAAAAD8AAD8AAGQAAAJWUDhMDwAAAC8/wA8ABxD9j/4HIqL/AQBBTk1GKAAAAAAAAAAAAD8AAD8AAGQAAABWUDhMDwAAAC8/wA8ABxDR//4HIqL/AQA=' |
	base64 -D >"$multi/anim.webp"
printf '%s' 'AAAALGZ0eXBhdmlzAAAAAGF2aWZhdmlzbXNmMWlzbzhtaWYxbWlhZk1BMUIAAADrbWV0YQAAAAAAAAAhaGRscgAAAAAAAAAAcGljdAAAAAAAAAAAAAAAAAAAAAAOcGl0bQAAAAAAAQAAAB5pbG9jAAAAAEQAAAEAAQAAAAEAAAPlAAAAJgAAAChpaW5mAAAAAAABAAAAGmluZmUCAAAAAAEAAGF2MDFDb2xvcgAAAABqaXBycAAAAEtpcGNvAAAAFGlzcGUAAAAAAAAAQAAAAEAAAAAQcGl4aQAAAAADCAgIAAAADGF2MUOBAAwAAAAAE2NvbHJuY2x4AAEADQAGgAAAABdpcG1hAAAAAAAAAAEAAQQBAoMEAAACxm1vb3YAAAB4bXZoZAEAAAAAAAAA51uTNAAAAADnW5M0AAAD6P//////////AAEAAAEAAAAAAAAAAAAAAAABAAAAAAAAAAAAAAAAAAAAAQAAAAAAAAAAAAAAAAAAQAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAEAAAJGdHJhawAAAGh0a2hkAQAAAQAAAADnW5M0AAAAAOdbkzQAAAABAAAAAP//////////AAAAAAAAAAAAAAAAAAAAAAABAAAAAAAAAAAAAAAAAAAAAQAAAAAAAAAAAAAAAAAAQAAAAABAAAAAQAAAAAAALGVkdHMAAAAkZWxzdAEAAAEAAAABAAAAAAAAAMgAAAAAAAAAAAABAAAAAAGqbWRpYQAAACxtZGhkAQAAAAAAAADnW5M0AAAAAOdbkzQAAAPoAAAAAAAAAMhVxAAAAAAAIWhkbHIAAAAAAAAAAHBpY3QAAAAAAAAAAAAAAAAAAAABVW1pbmYAAAAUdm1oZAAAAAEAAAAAAAAAAAAAACRkaW5mAAAAHGRyZWYAAAAAAAAAAQAAAAx1cmwgAAAAAQAAARVzdGJsAAAAlXN0c2QAAAAAAAAAAQAAAIVhdjAxAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAAAAEAAQABIAAAASAAAAAAAAAABCkFPTSBDb2RpbmcAAAAAAAAAAAAAAAAAAAAAAAAAAAAAGP//AAAADGF2MUOBAAwAAAAAE2NvbHJuY2x4AAEADQAGgAAAABBjY3N0AAAAAHwAAAAAAAAYc3R0cwAAAAAAAAABAAAAAgAAAGQAAAAcc3RzYwAAAAAAAAABAAAAAQAAAAIAAAABAAAAHHN0c3oAAAAAAAAAAAAAAAIAAAAmAAAAHgAAABRzdGNvAAAAAAAAAAEAAAPlAAAAFHN0c3MAAAAAAAAAAQAAAAEAAABMbWRhdBIACg0AAAACr/+bXyICGg0IMhMQANgAAAKAAAAKBX5ylMkUUnECEgAyGjADwIAAAAbYAAACgAAgACAIzCSjSDLCg3dv' |
	base64 -D >"$multi/anim.avif"
printf '%s' 'AAAAHGZ0eXBoZWljAAAAAG1pZjFoZWljbWlhZgAAAYRtZXRhAAAAAAAAACFoZGxyAAAAAAAAAABwaWN0AAAAAAAAAAAAAAAAAAAAADRpbG9jAAAAAERAAAIAAQAAAAABqAABAAAAAAAAABoAAgAAAAABwgABAAAAAAAAABoAAAA4aWluZgAAAAAAAgAAABVpbmZlAgAAAAABAABodmMxAAAAABVpbmZlAgAAAAACAABodmMxAAAAAA5waXRtAAAAAAABAAAA3WlwcnAAAAC3aXBjbwAAAHhodmNDAQNwAAAAkAAAAAAAHvAA/P34+AAADwNgAAEAGEABDAH//wNwAAADAJAAAAMAAAMAHroCQGEAAQArQgEBA3AAAAMAkAAAAwAAAwAeoCCBBZbqSSmubgIaDAgAAAMAyAAAAwAIQGIAAQAHRAHBcrAiQAAAABNjb2xybmNseAABAA0ABoAAAAAUaXNwZQAAAAAAAABAAAAAQAAAABBwaXhpAAAAAAMICAgAAAAeaXBtYQAAAAAAAAACAAEEgQIDBAACBIECAwQAAAA8bWRhdAAAABYoAa8ZgPd8hTf/+KGH/mta/6/BXi0cAAAAFigBrxmA93yFN//8K8hH3ZRv4YFeLRw=' |
	base64 -D >"$multi/images.heic"
for f in anim.gif pages.tiff anim.png anim.webp anim.avif images.heic; do
	check "1 MULTIPLE" "$("$res/Trim" --inspect "$multi/$f")" "複数の画像を含む $f"
	for fmt in webp avif jpeg png; do
		case "$fmt:$f" in
		webp:*.gif) want="$multi/${f%.*}.webp" ;; # 動きが保たれる
		webp:*.webp | avif:*.avif | png:*.png) want="SKIP" ;;
		jpeg:*) want="KEEP:$multi/${f%.*}.jpg" ;;
		*) want="KEEP:$multi/${f%.*}.$fmt" ;;
		esac
		if [ "$fmt" = "avif" ] && [ -z "$avif_out" ] && [ "$want" != "SKIP" ]; then
			want="FAIL:変換できない（画像の破損、拡張子と中身の不一致、空き容量の不足などが考えられる）"
		fi
		mkdir -p "$multi/out"
		# 出力名が他の素材とぶつからないよう、1 件ずつ別の場所で変換する
		cp "$multi/$f" "$multi/out/$f"
		pad_file "$multi/out/$f"
		got=$("$res/convert.sh" "$multi/out/$f" 85 "$fmt")
		check "${want/"$multi"/$multi/out}" "$got" "$f を $fmt へ変換"
		case "$got" in SKIP | FAIL:*) ;; *) check "1" "$([ -s "${got#KEEP:}" ] && echo 1)" "$f から作った $fmt がある" ;; esac
		rm -rf "$multi/out"
	done
done
head -c $(($(stat -f %z "$multi/anim.png") - 1)) "$multi/anim.png" >"$multi/cut.png"
check "1 TRUNCATED" "$("$res/Trim" --inspect "$multi/cut.png")" "切れた動く PNG は TRUNCATED が優先"

# 1 枚だけの画像を複数と数えないこと (数えると、元ファイルが残り続ける)
sips -s format gif "$work/a_png.png" --out "$multi/one.gif" >/dev/null 2>&1
for f in a_png.png a_jpeg.jpg a_tiff.tiff a_heic.heic a_png.webp $cut_avif multi/one.gif; do
	check "1 OK" "$("$res/Trim" --inspect "$work/$f")" "1 枚だけの $f"
done
# 2 枚目以降に確認用の画像を持つ JPEG (MPF)。カメラの写真に多い
printf '%s' '/9j/4AAQSkZJRgABAQAAAQABAAD/4gBoTVBGAElJKgAIAAAAAwAAsAcABAAAADAxMDABsAQAAQAAAAIAAAACsAcAIAAAADIAAAAAAAAAAAADAOICAAAAAAAAAAAAAAAAAAB4AgAAxgIAAAAAAAAgICAgICAgICAgICAgICAg/9sAQwAbEhQXFBEbFxYXHhwbIChCKyglJShROj0wQmBVZWRfVV1baniZgWpxkHNbXYW1hpCeo6utq2eAvMm6pseZqKuk/9sAQwEcHh4oIyhOKytOpG5dbqSkpKSkpKSkpKSkpKSkpKSkpKSkpKSkpKSkpKSkpKSkpKSkpKSkpKSkpKSkpKSkpKSk/8AAEQgACAAIAwEiAAIRAQMRAf/EAB8AAAEFAQEBAQEBAAAAAAAAAAABAgMEBQYHCAkKC//EALUQAAIBAwMCBAMFBQQEAAABfQECAwAEEQUSITFBBhNRYQcicRQygZGhCCNCscEVUtHwJDNicoIJChYXGBkaJSYnKCkqNDU2Nzg5OkNERUZHSElKU1RVVldYWVpjZGVmZ2hpanN0dXZ3eHl6g4SFhoeIiYqSk5SVlpeYmZqio6Slpqeoqaqys7S1tre4ubrCw8TFxsfIycrS09TV1tfY2drh4uPk5ebn6Onq8fLz9PX29/j5+v/EAB8BAAMBAQEBAQEBAQEAAAAAAAABAgMEBQYHCAkKC//EALURAAIBAgQEAwQHBQQEAAECdwABAgMRBAUhMQYSQVEHYXETIjKBCBRCkaGxwQkjM1LwFWJy0QoWJDThJfEXGBkaJicoKSo1Njc4OTpDREVGR0hJSlNUVVZXWFlaY2RlZmdoaWpzdHV2d3h5eoKDhIWGh4iJipKTlJWWl5iZmqKjpKWmp6ipqrKztLW2t7i5usLDxMXGx8jJytLT1NXW19jZ2uLj5OXm5+jp6vLz9PX29/j5+v/aAAwDAQACEQMRAD8AoUUUVxn0h//Z/9j/4AAQSkZJRgABAQAAAQABAAD/2wBDABsSFBcUERsXFhceHBsgKEIrKCUlKFE6PTBCYFVlZF9VXVtqeJmBanGQc1tdhbWGkJ6jq62rZ4C8ybqmx5moq6T/2wBDARweHigjKE4rK06kbl1upKSkpKSkpKSkpKSkpKSkpKSkpKSkpKSkpKSkpKSkpKSkpKSkpKSkpKSkpKSkpKSkpKT/wAARCAAIAAgDASIAAhEBAxEB/8QAHwAAAQUBAQEBAQEAAAAAAAAAAAECAwQFBgcICQoL/8QAtRAAAgEDAwIEAwUFBAQAAAF9AQIDAAQRBRIhMUEGE1FhByJxFDKBkaEII0KxwRVS0fAkM2JyggkKFhcYGRolJicoKSo0NTY3ODk6Q0RFRkdISUpTVFVWV1hZWmNkZWZnaGlqc3R1dnd4eXqDhIWGh4iJipKTlJWWl5iZmqKjpKWmp6ipqrKztLW2t7i5usLDxMXGx8jJytLT1NXW19jZ2uHi4+Tl5ufo6erx8vP09fb3+Pn6/8QAHwEAAwEBAQEBAQEBAQAAAAAAAAECAwQFBgcICQoL/8QAtREAAgECBAQDBAcFBAQAAQJ3AAECAxEEBSExBhJBUQdhcRMiMoEIFEKRobHBCSMzUvAVYnLRChYkNOEl8RcYGRomJygpKjU2Nzg5OkNERUZHSElKU1RVVldYWVpjZGVmZ2hpanN0dXZ3eHl6goOEhYaHiImKkpOUlZaXmJmaoqOkpaanqKmqsrO0tba3uLm6wsPExcbHyMnK0tPU1dbX2Nna4uPk5ebn6Onq8vP09fb3+Pn6/9oADAMBAAIRAxEAPwDCooor6QxP/9k=' |
	base64 -D >"$multi/mpf.jpg"
check "1 OK" "$("$res/Trim" --inspect "$multi/mpf.jpg")" "確認用の画像を持つ JPEG"

# 透過の判定と、JPEG への変換。アルファを持っていても、全面が不透明なら透過とは
# みなさない (数えると、元ファイルが残り続ける)。どれも 16x16。one.png は 1 画素だけ
# アルファが 254、key.png は 1 色を透明に指定した PNG。
alpha="$work/alpha"
mkdir -p "$alpha"
printf '%s' 'iVBORw0KGgoAAAANSUhEUgAAABAAAAAQCAYAAAAf8/9hAAAAIUlEQVR4nGNkIABOyMn9xyfPRMgAQmDUgFEDRg0YLAYAACv+AiP/6sePAAAAAElFTkSuQmCC' |
	base64 -D >"$alpha/clear.png"
printf '%s' 'iVBORw0KGgoAAAANSUhEUgAAABAAAAAQCAYAAAAf8/9hAAAAJ0lEQVR4nGM8ISf3n4ECwESJ5lEDRpwBOBMbsQYwUmoATjBqAAMDAAs7AyMmf7LaAAAAAElFTkSuQmCC' |
	base64 -D >"$alpha/one.png"
printf '%s' 'iVBORw0KGgoAAAANSUhEUgAAABAAAAAQAQMAAAAlPW0iAAAABlBMVEXIHh4AAMiidWbbAAAAAnRSTlP/AOW3MEoAAAAPSURBVHicY/jPwMRAAgIAMdEBHrJwdScAAAAASUVORK5CYII=' |
	base64 -D >"$alpha/palette.png"
printf '%s' 'iVBORw0KGgoAAAANSUhEUgAAABAAAAAQCAIAAACQkWg2AAAABnRSTlMAAAAAAMj7GU0TAAAAIElEQVR4nGNkYDjBgA2ckAvDKs6EVRQPGNUwqmHoaAAAPqwCJEzhWssAAAAASUVORK5CYII=' |
	base64 -D >"$alpha/key.png"
printf '%s' 'R0lGODlhEAAQAIEAAMgeHgAAyAAAAAAAACH5BAEAAAEALAAAAAAQABAAQAg2AAMIHCgQgMGDBgkSRIhQ4UCGBx0WhAhAYgCKFSVitLhRI0WOHz1CBDlSJEOSJ002VBmRpcGAADs=' |
	base64 -D >"$alpha/clear.gif"
printf '%s' 'iVBORw0KGgoAAAANSUhEUgAAABAAAAAQCAYAAAAf8/9hAAAAHUlEQVR4nGM8ISf3n4ECwESJ5lEDRg0YNWAwGQAAbF4CI1E0XVMAAAAASUVORK5CYII=' |
	base64 -D >"$alpha/opaque.png"
echo bad >"$alpha/bad.png"
for fmt in heic $avif_out tiff; do
	sips -s format "$fmt" -z 64 64 "$alpha/clear.png" --out "$alpha/from_$fmt.$fmt" >/dev/null 2>&1
done
cwebp -quiet -lossless "$alpha/clear.png" -o "$alpha/from_webp.webp"
for f in clear.png one.png palette.png key.png clear.gif \
	from_heic.heic ${avif_out:+from_avif.avif} from_tiff.tiff from_webp.webp; do
	check "TRANSPARENT" "$("$res/Trim" --transparent "$alpha/$f")" "透過のある $f"
	check "KEEP:$alpha/${f%.*}.jpg" "$("$res/convert.sh" "$alpha/$f" 85 jpeg)" "$f を jpeg へ変換"
	rm -f "$alpha/${f%.*}.jpg"
done
for f in alpha/opaque.png a_jpeg.jpg a_png.png a_tiff.tiff a_heic.heic multi/one.gif; do
	check "OPAQUE" "$("$res/Trim" --transparent "$work/$f")" "透過のない $f"
done
check "$alpha/opaque.jpg" "$("$res/convert.sh" "$alpha/opaque.png" 85 jpeg)" "opaque.png を jpeg へ変換"
check "TRANSPARENT" "$("$res/Trim" --transparent "$alpha/bad.png")" "読めないファイル"
check "FAIL:画像として読み込めない（壊れているか、対応していない形式）" \
	"$("$res/convert.sh" "$alpha/bad.png" 85 jpeg 2>/dev/null)" "読めないファイルの理由は変わらない"

# 構造をたどる規則。画像として読める必要はないので、最小のバイト列を並べる。
inspect_bytes() {
	# <期待> <説明> <printf の書式...>
	local want=$1 label=$2
	shift 2
	# shellcheck disable=SC2059
	printf "$@" >"$work/bytes"
	check "1 $want" "$("$res/Trim" --inspect "$work/bytes")" "構造: $label"
}
# サムネイル入りの Exif、2 回のスキャン、圧縮データの中の FF 00 と FF D0
jpeg='\377\330\377\341\0\6\377\330\377\331\377\332\0\2ab\377\0c\377\320d\377\332\0\2ef'
inspect_bytes OK "JPEG" "$jpeg\377\331"
inspect_bytes TRUNCATED "終わりの印が無い JPEG (サムネイルの印と取り違えない)" "$jpeg"
inspect_bytes OK "詰め物のある JPEG" '\377\330\377\377\377\332\0\2ab\377\377\331'
inspect_bytes OK "後ろに切れた別の画像が続く JPEG" "$jpeg\377\331$jpeg"
png='\211PNG\r\n\032\n\0\0\0\2IDATab0000'
inspect_bytes OK "後ろに余分なデータがある PNG" "$png"'\0\0\0\0IEND0000xyz'
inspect_bytes TRUNCATED "チャンクの境目で切れた PNG" "$png"
heic='\0\0\0\14ftypheic\0\0\0\10meta'
inspect_bytes OK "HEIC" "$heic"'\0\0\0\12mdatab'
inspect_bytes OK "長さが 64 ビットの HEIC" "$heic"'\0\0\0\1mdat\0\0\0\0\0\0\0\22ab'
inspect_bytes TRUNCATED "長さが 64 ビットの、切れた HEIC" "$heic"'\0\0\0\1mdat\0\0\0\0\0\0\0\22a'
inspect_bytes OK "長さが終端までの HEIC" "$heic"'\0\0\0\0mdatab'
inspect_bytes OK "後ろに半端なデータがある HEIC" "$heic"'\0\0\0\12mdatabxyz'
inspect_bytes OK "後ろに収まらない箱がある HEIC" "$heic"'\0\0\0\12mdatab\0\0\1\0free'
inspect_bytes TRUNCATED "2 個目の画素の箱が切れた HEIC" "$heic"'\0\0\0\12mdatab\0\0\1\0mdat'

if [ "$fail" -ne 0 ]; then
	echo "bundle: 失敗があります" >&2
	exit 1
fi
echo "bundle: すべて成功"
