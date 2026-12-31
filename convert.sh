#!/bin/bash
# 1ファイルを指定の形式に変換する。
#   使い方: convert.sh <入力ファイル> <品質: 0-100 または lossless> [出力形式] [余白トリム] [大きくなるなら捨てる]
#   出力形式: webp (既定) / avif / jpeg / png
#   余白トリム: 1 で単色余白を切り落とす / 0 (既定) でそのまま
#   大きくなるなら捨てる: 1 で、元より大きくなった出力を残さない / 0 (既定) で残す
#   出力(stdout): 成功=生成したファイルのパス / 対象外=SKIP / 失敗=FAIL:理由
#                 成功したが元ファイルを残すべきとき=KEEP:生成したファイルのパス
#                 (動く画像や複数ページの画像が 1 枚だけの画像になったとき、
#                  透過のある画像を JPEG にしたとき)
#                 元より大きくなるので出力を捨てた=LARGER (第 5 引数が 1 のときだけ)
#   理由は決まった日本語だけで、パスやツールの出力は含めない (ツールの出力は stderr へ)
# 元ファイルの削除は呼び出し側(droplet)が担当する。
set -u

src="${1:-}"
q="${2:-85}"
fmt="${3:-webp}"
trim="${4:-0}"
case "$trim" in
1) ;;
*) trim=0 ;;
esac
skiplarger="${5:-0}"
case "$skiplarger" in
1) ;;
*) skiplarger=0 ;;
esac

# このスクリプトはファイルの数だけ起動されるので、小さい画像では外部コマンドの
# 起動がそのまま待ち時間になる。文字列の加工はシェルの展開で済ませ、tr は
# 大文字が含まれるときだけ呼ぶ (bash 3.2 には小文字化の展開 ${v,,} が無い)。
case "$fmt" in
*[[:upper:]]*) fmt=$(printf '%s' "$fmt" | tr '[:upper:]' '[:lower:]') ;;
esac

# 余白を測る Trim は同じディレクトリに置かれている (bundle では Resources/)。
case "$0" in
*/*) trimbin="${0%/*}/Trim" ;;
*) trimbin="./Trim" ;;
esac

if [ -z "$src" ]; then
	echo "FAIL:引数なし"
	exit 0
fi
if [ -d "$src" ]; then
	echo "FAIL:フォルダはスキップ"
	exit 0
fi
if [ ! -f "$src" ]; then
	echo "FAIL:ファイルが存在しない"
	exit 0
fi

# 品質の防御。呼び出し側の検証をすり抜けても既定値で動かす。
# 数値として比べず、通す綴りを並べる。桁あふれした数は [ -gt ] がエラーになって
# 素通りし、"0100" のような先頭ゼロは後段の "100" との比較をすり抜ける。
# [0-9] と書かないのは、日本語のロケールで全角の数字にも一致するため。
case "$q" in
lossless | [0123456789] | [123456789][0123456789] | 100) ;;
*) q=85 ;;
esac

# 出力形式ごとの取り決め:
#   outext    生成するファイルの拡張子
#   skipexts  入力がこれらの拡張子なら同じ形式とみなす。変換しても意味がないので
#             原則 SKIP するが、余白トリムが有効で削れる余白があるときだけ、
#             切り出しのために再エンコードする
case "$fmt" in
webp)
	outext="webp"
	skipexts=" webp "
	;;
avif)
	outext="avif"
	skipexts=" avif "
	;;
jpeg)
	outext="jpg"
	skipexts=" jpg jpeg jpe "
	;;
png)
	outext="png"
	skipexts=" png "
	;;
*)
	echo "FAIL:未知の出力形式"
	exit 0
	;;
esac

# dirname / basename の代わり。ここに来るのは実在する通常ファイルだけなので、
# 末尾が / のパスは考えなくてよい。
case "$src" in
*/*)
	dir="${src%/*}"
	while [ "${dir%/}" != "$dir" ]; do dir="${dir%/}"; done
	[ -n "$dir" ] || dir="/"
	;;
*) dir="." ;;
esac
base="${src##*/}"
name="${base%.*}"
# ".png" のように拡張子しか無い名前。空のままだと出力が ".webp" になり、
# 何を変換したものか分からなくなる。
[ -n "$name" ] || name="$base"
ext="${base##*.}"
case "$ext" in
*[[:upper:]]*) ext=$(printf '%s' "$ext" | tr '[:upper:]' '[:lower:]') ;;
esac

# 出力形式と同じ形式の入力。変換しても意味がないので原則スキップするが、
# 余白トリムが有効で削れる余白があるときだけ、切り出しのために再エンコードする。
# 判定は余白を測ったあと (この下) で行う。
sameformat=0
case "$skipexts" in
*" $ext "*) sameformat=1 ;;
esac

# アニメーション WebP を同じ形式へ書き戻さない。sips が 1 フレームに潰すため、
# アニメーションが失われた出力で元ファイルがゴミ箱へ行ってしまう。
# (別の形式への変換では 1 フレームになるが、下の検査で気づいて元ファイルを残す)
#
# 判定はヘッダの決まった位置だけを見る。ANIM チャンクを探す形にすると、
# 手前に ICC プロファイル (ICCP) が入っているファイルで位置が後ろへずれ、
# アニメーションを静止画と読み違える。
#   0-3   "RIFF"     8-11  "WEBP"    12-15 "VP8X" (拡張形式のときだけ)
#   20    フラグ (0x02 が立っていればアニメーション)
# VP8X が無ければ単一フレームなので、その時点で静止画と分かる。
is_animated_webp() {
	local hdr sig flags
	hdr=$(od -An -tx1 -N 21 "$1" 2>/dev/null | tr -d ' \n')
	[ "${#hdr}" -ge 42 ] || return 1
	sig="${hdr:24:8}"
	flags="${hdr:40:2}"
	[ "$sig" = "56503858" ] || return 1 # "VP8X"
	[ $((0x$flags & 2)) -ne 0 ]
}
if [ "$sameformat" = "1" ] && [ "$ext" = "webp" ] && is_animated_webp "$src"; then
	echo "SKIP"
	exit 0
fi

# 余白の測定。切り出しそのものは後段のエンコーダ (cwebp / sips) に任せるので、
# ここで作るのは渡すオプションだけ。
#
# トリムできない事情 (Trim が無い・読めない形式・余白なし・矩形が不正) は
# すべて「オプションを付けない」に倒す。変換の失敗には昇格させないので、
# 呼び出し側から見た契約は何も変わらない。(下の --inspect は別で、失敗にする)
#
# 出力名を noclobber で予約する前に済ませる。予約したまま外部プロセスの終了を
# 待つ時間を作らない。Trim は元ファイルを読むだけで副作用がない。
#
# GIF は対象外。gif2webp に crop オプションが無く、フレームごとに余白が
# 異なりうるため、静止画に限る。
cropwebp=()
cropsips=()
cropped=0 # 上の 2 つは向きを補正すると空に戻るので、切り出したかどうかは別に持つ
if [ "$trim" = "1" ] && [ "$ext" != "gif" ] && [ -x "$trimbin" ]; then
	rect=$("$trimbin" "$src" 2>/dev/null) || rect=""
	# "x y w h 元の幅 元の高さ" 以外 (NONE / FAIL: / 想定外) はトリムなし。
	# 単語に割るあいだだけ glob を止める (理由の文字列が展開されないように)。
	set -f
	# 単語分割は意図的で、6 個の位置パラメータに割るのが目的。クォートすると
	# 1 個の文字列になって壊れる。glob は上の set -f で止めてある。
	# shellcheck disable=SC2086
	set -- $rect
	set +f
	if [ "$#" -eq 6 ]; then
		rx="$1" ry="$2" rw="$3" rh="$4" rW="$5" rH="$6"
		valid=1
		for n in "$rx" "$ry" "$rw" "$rh" "$rW" "$rH"; do
			case "$n" in
			'' | *[!0-9]*) valid=0 ;;
			esac
		done
		# sips は範囲外の --cropOffset をエラーにせず黙ってクランプする。
		# 矩形が壊れたまま渡すと、別の絵になった出力で「変換成功」となり
		# 元ファイルがゴミ箱へ行く。渡す前にここで必ず確かめる。
		if [ "$valid" = "1" ] &&
			[ "$rw" -gt 0 ] && [ "$rh" -gt 0 ] &&
			[ $((rx + rw)) -le "$rW" ] && [ $((ry + rh)) -le "$rH" ] &&
			{ [ "$rw" -ne "$rW" ] || [ "$rh" -ne "$rH" ]; }; then
			cropwebp=(-crop "$rx" "$ry" "$rw" "$rh")
			# sips の --cropOffset は「Y X」の順で、左上を原点として扱う
			# (sips --help の "offsetY offsetH" という表記は当てにならない)。
			cropsips=(-c "$rh" "$rw" --cropOffset "$ry" "$rx")
			cropped=1
		fi
	fi
fi

# 同じ形式への変換は、削れる余白があるときだけ意味がある。
# 無いなら従来どおりスキップする (トリムが無効なときも必ずここに来る)。
if [ "$sameformat" = "1" ] && [ "${#cropwebp[@]}" -eq 0 ]; then
	echo "SKIP"
	exit 0
fi
if [ ! -w "$dir" ]; then
	echo "FAIL:書き込み権限なし"
	exit 0
fi

# 元の画像の検査。途中で切れた画像を変換しない。sips は欠けた部分を灰色などで
# 埋めて成功を返すことが多く、そのまま進むと、欠けた出力と引き換えに元ファイルが
# ゴミ箱へ行ってしまう。
#
# 形式の組み合わせによっては後段の cwebp や sips も弾くが、全部で行う。HEIC は
# 切り出しを付けると弾かれなくなり、拡張子と中身が違うと通る経路も変わる。
#
# Trim が無ければ検査せずに変換する (スクリプトだけで使う場合)。あるのに想定外の
# 答えなら変換しない。検査が効いていないことに気づけないまま進めないため。
#
# 画像を複数含むファイル (MULTIPLE) は、変換すると 1 枚しか残らない。出力は作るが、
# 残りの画像を失わないよう、KEEP: を付けて元ファイルを残すよう呼び出し側に伝える。
# 例外は、動きを保つ gif2webp が担当する GIF → WebP だけ。
orientation=""
keep=0
if [ -x "$trimbin" ]; then
	inspected=$("$trimbin" --inspect "$src" 2>/dev/null) || inspected=""
	case "$inspected" in
	[12345678]" OK") orientation="${inspected%% *}" ;;
	[12345678]" MULTIPLE")
		# 同じ形式で余白だけを削る変換は、1 枚に減らしてまで行わない
		if [ "$sameformat" = "1" ]; then
			echo "SKIP"
			exit 0
		fi
		orientation="${inspected%% *}"
		[ "$fmt:$ext" = "webp:gif" ] || keep=1
		;;
	[12345678]" TRUNCATED")
		echo "FAIL:画像が途中で切れている"
		exit 0
		;;
	*)
		echo "FAIL:元の画像を確かめられない"
		exit 0
		;;
	esac
fi

# JPEG は透過を持てず、透明な部分は塗りつぶされる。元の画像に戻せなくなるので、
# KEEP: を付けて元ファイルを残す。不透明と確かめられなかったものも TRANSPARENT に
# なる。透明な余白だけを切り落とす場合も区別せずに残す (安全な側に倒す)。
if [ "$fmt" = "jpeg" ] && [ "$keep" = "0" ] && [ -x "$trimbin" ]; then
	transparency=$("$trimbin" --transparent "$src" 2>/dev/null) || transparency=""
	case "$transparency" in
	OPAQUE) ;;
	TRANSPARENT) keep=1 ;;
	*)
		echo "FAIL:元の画像を確かめられない"
		exit 0
		;;
	esac
fi

# EXIF の向き (Orientation)。カメラやスマートフォンの画像は、画素を回さずに
# 「回して表示せよ」という印だけを付けていることが多い。
#
# JPEG と PNG への書き出しでは sips が印を引き継ぐので、何もしない (sips -r は
# 印を消さないため、ここで回すと二重に回って表示される)。WebP と AVIF では印が
# 失われるので、画素のほうを回す。
#
# 対象は、sips が印を無視して元の画素のまま展開すると確かめた形式に限る。RAW などは
# 展開した時点で向きが直っていることがあり、もう一度回すと壊れる。
turn=()
case "$fmt" in
webp | avif)
	case "$ext" in
	jpg | jpeg | jpe | png | tif | tiff | heic | heif | hif | webp) ;;
	*) orientation="" ;;
	esac
	;;
*) orientation="" ;;
esac
# 反転と回転を同時に渡したときの組み合わせは実測で決めた
case "$orientation" in
2) turn=(-f horizontal) ;;
3) turn=(-r 180) ;;
4) turn=(-f vertical) ;;
5) turn=(-r 270 -f horizontal) ;;
6) turn=(-r 90) ;;
7) turn=(-r 90 -f horizontal) ;;
8) turn=(-r 270) ;;
esac

tmpdir=""
out=""
verified=0
cleanup() {
	[ -n "$tmpdir" ] && rm -rf "$tmpdir"
	# 成功が確定していない出力は残さない。$out が入るのは下の予約に成功した
	# あとだけなので、もともとあった同名のファイルを消すことはない。
	if [ -n "$out" ] && [ "$verified" != "1" ]; then rm -f "$out"; fi
	return 0
}
trap cleanup EXIT

# 出力が対象の形式として読めるか。エンコーダが成功を返しても中身が壊れて
# いれば、それを「変換成功」として元ファイルをゴミ箱へ送ることになる。
#
# sips -g は読めないファイルにも 0 を返し、寸法を <nil> と表示する。
# 終了コードではなく表示された値を見ること。1 行目には出力のパスが入るので、
# パスの中身と取り違えないよう行頭から照合する。
#
# 途中で切れた WebP はこれで分かる。JPEG / PNG / AVIF は先頭さえ読めれば寸法が
# 出てしまうが、そちらは sips と cp の終了コードを見ているので二重になる。
is_readable_output() {
	local info
	info=$(sips -g format -g pixelWidth "$1" 2>/dev/null) || return 1
	case "$info" in
	*$'\n'"  format: $fmt"$'\n'"  pixelWidth: "[1-9]*) return 0 ;;
	esac
	return 1
}

# 出力名の衝突回避。
# 並列実行では複数プロセスが同時に同じ名前を掴みうるため、noclobber で予約する。
# noclobber 下の `: > file` は既存ファイルに対して必ず失敗するので、
# 予約に成功したプロセスだけがその名前の所有者になる。
i=0
while [ "$i" -le 999 ]; do
	if [ "$i" -eq 0 ]; then
		cand="$dir/$name.$outext"
	else
		cand="$dir/$name-$i.$outext"
	fi
	if (
		set -o noclobber
		: >"$cand"
	) 2>/dev/null; then
		out="$cand"
		break
	fi
	i=$((i + 1))
done
if [ -z "$out" ]; then
	echo "FAIL:出力名を確保できない（空き容量の不足などが考えられる）"
	exit 0
fi

# 外部コマンドの終了コードは必ず rc に受ける。途中まで書いて失敗すると、
# 0 バイトでない壊れた出力が残るため、サイズだけでは成否を判断できない。
#
# err はツールの出力をそのまま受けるもので、利用者には見せない。原因が分かって
# いるときだけ reason に文言を入れる。空なら末尾の failure_reason が決める。
err=""
reason=""
rc=0

# 失敗の理由を決まった文言から選ぶ。ツールの出力は英語でフルパスも混ざるので、
# そのまま理由にしない。失敗したときだけ呼ぶので、外部コマンドを使ってよい。
failure_reason() {
	local info
	if [ "$fmt" = "webp" ] && [ "$rc" -eq 127 ]; then
		echo "cwebp が無い (brew install webp)"
		return
	fi
	if [ ! -r "$src" ]; then
		echo "読み取り権限なし"
		return
	fi
	# sips -g は読めないファイルにも 0 を返すので、表示された寸法で判断する。
	info=$(sips -g pixelWidth "$src" 2>/dev/null)
	case "$info" in
	*$'\n'"  pixelWidth: "[1-9]*) ;;
	*)
		echo "画像として読み込めない（壊れているか、対応していない形式）"
		return
		;;
	esac
	# err にはパスも入っている。名前に同じ文字列を含むファイルと取り違えないよう
	# 行頭から照合する。2 つ目は gif2webp の書き方で、5 が BAD_DIMENSION を表す。
	if [ "$fmt" = "webp" ]; then
		case "$err" in
		*$'\n'"Error code: "[0-9]*" (BAD_DIMENSION"* | "Error while adding frame #"*"WebPEncodingError: 5."*)
			echo "WebP にできる大きさ（縦横 16383px まで）を超えている"
			return
			;;
		esac
	fi
	# 中身が壊れていても、寸法が読める画像はここに来る。
	echo "変換できない（画像の破損、拡張子と中身の不一致、空き容量の不足などが考えられる）"
}

# 予約した出力は cleanup が消す
fail_conversion() {
	[ -n "$err" ] && printf '%s\n' "$err" >&2
	echo "FAIL:${reason:-$(failure_reason)}"
	exit 0
}

make_tmpdir() {
	[ -n "$tmpdir" ] && return
	if ! tmpdir=$(mktemp -d -t dropvert); then
		rc=1
		fail_conversion
	fi
}

# 向きが付いた画像は、先に画素を回しておく。WebP と AVIF の書き出しでは向きの
# 情報が捨てられるので、そのまま渡すと倒れた画像になる。
#
# エンコーダには in / inext を渡す。src は差し替えない (失敗の理由を調べるときに
# 元ファイルを見るため)。
in="$src"
inext="$ext"
if [ "${#turn[@]}" -gt 0 ]; then
	make_tmpdir
	# 回す前に、回転なしで全体を読ませて別のファイルにする。理由は 2 つ。
	# - 途中で切れた画像を sips -r に直接渡すと、欠けた部分を灰色で埋めて成功を
	#   返す。Trim の検査は構造だけなので、検査できない破損はここが頼りになる。
	#   JPEG と PNG は sips が回転なしでも見逃すので、cwebp に読ませる
	#   HEIC は PNG に書き出させること。TIFF の方が速いが、切れていても成功になる
	# - 切り出しは回す前の座標なので、先に済ませる必要がある。1 回の sips に
	#   両方を渡すと、切り出す位置がずれる
	case "$fmt:$ext" in
	webp:png | webp:jpg | webp:jpeg | webp:jpe)
		in="$tmpdir/flat.webp"
		err=$(cwebp -quiet -lossless -z 0 ${cropwebp[@]+"${cropwebp[@]}"} -metadata icc "$src" -o "$in" 2>&1) || rc=$?
		;;
	*)
		in="$tmpdir/flat.png"
		err=$(sips -s format png ${cropsips[@]+"${cropsips[@]}"} "$src" --out "$in" 2>&1) || rc=1
		;;
	esac
	cropwebp=()
	cropsips=()
	if [ "$rc" -eq 0 ] && [ -s "$in" ]; then
		err=$(sips -s format png "${turn[@]}" "$in" --out "$tmpdir/upright.png" 2>&1) || rc=1
		in="$tmpdir/upright.png"
		inext="png"
	fi
	# 倒れたままの画像を成功にしない
	if [ "$rc" -ne 0 ] || [ ! -s "$in" ]; then
		fail_conversion
	fi
fi

# 画質 N の出力 ($encoded) より可逆のほうが小さければ、そちらに差し替える。
# 図版やスクリーンショットでは可逆のほうが小さいことが多く、文字もにじまない。
# できなくても画質 N の出力があるので、失敗にはしない。
#
# 写真では可逆が勝つ見込みがなく時間だけかかるので、画質 N で 8 分の 1 より小さく
# なった画像では試さない (実測で可逆が勝ったのは、縮み方が約 5 分の 1 までの画像)。
try_lossless() {
	local lossless="$tmpdir/lossless.webp" sizes
	sizes=$(/usr/bin/stat -L -f %z -- "$in" "$encoded" 2>/dev/null) || return 0
	case "$sizes" in
	[0-9]*$'\n'[0-9]*) ;;
	*) return 0 ;;
	esac
	[ "${sizes%%$'\n'*}" -le $((${sizes#*$'\n'} * 8)) ] || return 0
	cwebp -quiet -lossless ${cropwebp[@]+"${cropwebp[@]}"} -metadata icc "$in" -o "$lossless" >/dev/null 2>&1 || return 0
	sizes=$(/usr/bin/stat -L -f %z -- "$lossless" "$encoded" 2>/dev/null) || return 0
	[ "${sizes%%$'\n'*}" -lt "${sizes#*$'\n'}" ] || return 0
	# 壊れた出力は小さいので、確かめずに選ぶと変換全体が失敗になる
	is_readable_output "$lossless" || return 0
	encoded="$lossless"
}

# 予約した $out に直接書かせない。途中で失敗したり強制終了されたりすると、壊れた
# 非 0 バイトのファイルが残る。どの形式も一時ディレクトリに書いてから写す。
make_tmpdir
encoded="$tmpdir/out.$outext"
case "$fmt" in
webp)
	# WebP だけは sips が書き出せない (読み込み専用)。cwebp / gif2webp が担当する。
	if [ "$q" = "lossless" ]; then
		qflag=(-lossless)
	else
		qflag=(-q "$q")
	fi
	case "$inext" in
	png | jpg | jpeg | jpe)
		err=$(cwebp -quiet "${qflag[@]}" ${cropwebp[@]+"${cropwebp[@]}"} -metadata icc "$in" -o "$encoded" 2>&1) || rc=$?
		# $inext ではなく $ext で見る。向きを直した JPEG も $inext は png になる
		if [ "$ext" = "png" ] && [ "$q" != "lossless" ] && [ "$rc" -eq 0 ]; then
			try_lossless
		fi
		;;
	gif)
		if command -v gif2webp >/dev/null 2>&1; then
			err=$(gif2webp -quiet "${qflag[@]}" "$in" -o "$encoded" 2>&1) || rc=$?
		else
			reason="gif2webp が無い (brew install webp)"
		fi
		;;
	*)
		# heic/avif/bmp/psd/jxl/tiff など: sips で PNG に中間変換してから cwebp
		#
		# TIFF もここを通す。macOS のツール (sips や Preview) が書き出す TIFF は
		# タイル形式で、cwebp が読めない ("TIFF tile dimension (512 x 512) is
		# too large.")。sips を通せばタイルでもストリップでも読める。
		#
		# 切り出しは cwebp ではなく前段の sips に付ける。矩形は元ファイルを
		# 測って得たものなので、それを読むツールに渡すのが確実。
		err=$(sips -s format png ${cropsips[@]+"${cropsips[@]}"} "$in" --out "$tmpdir/mid.png" 2>&1) || rc=$?
		if [ "$rc" -eq 0 ] && [ -s "$tmpdir/mid.png" ]; then
			# -metadata icc は中間変換でも要る。sips は ICC プロファイルを
			# 中間 PNG に引き継ぐので、ここで渡せば出力にも乗る。付け忘れると
			# Display P3 の HEIC (iPhone の写真) が sRGB 扱いの WebP になる。
			err=$(cwebp -quiet "${qflag[@]}" -metadata icc "$tmpdir/mid.png" -o "$encoded" 2>&1) || rc=$?
		fi
		;;
	esac
	;;
avif | jpeg | png)
	# macOS 標準の sips が書き出せる形式。外部コマンドは要らない。
	# 品質は formatOptions で渡す。PNG は可逆なので指定しない (sips も無視する)。
	# JPEG / AVIF に真の可逆は無いため、lossless は最高品質 (best) として扱う。
	# 配列は必ず 1 要素以上にしておく (bash 3.2 の set -u では空配列の展開が
	# unbound variable になるため)。
	sipsopts=(-s format "$fmt")
	if [ "$fmt" = "avif" ]; then
		# AVIF は formatOptions に 100 / best を渡すと sips が Error 13 で書き出しに
		# 失敗する (99 までは成功する)。可逆圧縮も無いので、最高品質は 99 で表す。
		# sips には formatOptions lossless もあるが、実測では 99 よりずっと小さい
		# ファイルになり可逆ではないため使わない。
		if [ "$q" = "lossless" ] || [ "$q" = "100" ]; then
			q=99
		fi
		sipsopts+=(-s formatOptions "$q")
	elif [ "$fmt" = "jpeg" ]; then
		# JPEG に可逆圧縮は無い。lossless は最高品質として扱う。
		if [ "$q" = "lossless" ]; then
			sipsopts+=(-s formatOptions best)
		else
			sipsopts+=(-s formatOptions "$q")
		fi
	fi
	# PNG はもともと可逆なので品質を渡さない (sips も無視する)。
	err=$(sips "${sipsopts[@]}" ${cropsips[@]+"${cropsips[@]}"} "$in" --out "$encoded" 2>&1) || rc=1
	;;
esac

# エンコーダが成功したことになっていても、出力が無ければ失敗にする
if [ "$rc" -ne 0 ] || [ ! -s "$encoded" ]; then
	fail_conversion
fi
# mv ではなく cp を使う。一時ディレクトリと出力先が別のボリューム (外付けディスク
# など) だと、mv は宛先を消してから作り直す。その間は予約が外れるので、並列に走る
# 別のプロセスが同じ名前を掴み、片方の出力が失われうる。cp は予約したファイルに
# そのまま書き込む。途中で切れた JPEG / PNG / AVIF は下の is_readable_output を
# 通ってしまうので、cp の失敗は必ずここで失敗にする。
if ! cp "$encoded" "$out"; then
	rc=1
	reason="出力を書き込めない"
	fail_conversion
fi
if ! is_readable_output "$out"; then
	fail_conversion
fi

# 元より大きくなる画像を変換しない設定のときは、大きくなった出力を捨てる
# (予約した出力は cleanup が消す)。既定では、大きくなっても成功にする。壊れた出力を
# 「大きくなった」と報告しないよう、読めることを確かめたあとで比べる。
#
# 比べるのは、変換の目的が縮小だけと言える WebP / AVIF への変換に限る。HEIC や TIFF
# などは Web で使える形にするために変換することが多く、余白の切り出しは絵そのものを
# 変える。
# 大きさを測れなければ、ふつうの成功として扱う。
if [ "$skiplarger" = "1" ] && [ "$cropped" = "0" ]; then
	case "$fmt:$ext" in
	webp:png | webp:jpg | webp:jpeg | webp:jpe | webp:gif | webp:avif | \
		avif:png | avif:jpg | avif:jpeg | avif:jpe | avif:gif | avif:webp)
		sizes=$(/usr/bin/stat -L -f %z -- "$src" "$out" 2>/dev/null) || sizes=""
		case "$sizes" in
		[0-9]*$'\n'[0-9]*)
			if [ "${sizes#*$'\n'}" -gt "${sizes%%$'\n'*}" ]; then
				echo "LARGER"
				exit 0
			fi
			;;
		esac
		;;
	esac
fi

# 日付順に並べたときの位置が変わらないよう、更新日時を引き継ぐ。
# できなくても画像は無事なので、失敗にはしない。
touch -r "$src" "$out" 2>/dev/null

# ここから先は cleanup が出力を消さない
verified=1
if [ "$keep" = "1" ]; then
	echo "KEEP:$out"
else
	echo "$out"
fi
