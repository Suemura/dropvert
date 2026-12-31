#!/bin/bash
# 複数ファイルの変換を並列実行し、結果を集約する。
#   使い方: run.sh <入力リストファイル> <品質: 0-100 または lossless> [並列度] [作業ディレクトリ] [出力形式] [余白トリム] [大きくなるなら捨てる]
#
# 入力リストファイルは 1 行 1 パス（改行区切り）。
# 並列度は省略・0・数値以外のとき hw.ncpu を使う。1 を指定すれば逐次実行。
# 作業ディレクトリを渡すとそこを使う（呼び出し側が進行度を見張るため）。省略時は mktemp。
# 出力形式は省略時 webp（対応形式は convert.sh を参照）。
# 余白トリムと「大きくなるなら捨てる」は 1 で有効、省略時 0。convert.sh にそのまま渡すだけ。
#
# 出力(stdout): タブ区切りのサマリ行のみ。
#   TMP<TAB><作業ディレクトリ>            必ず 1 行。呼び出し側が使い終わったら削除する
#   CONVERTED<TAB><件数>                  必ず 1 行
#   SKIPPED<TAB><件数>                    必ず 1 行。変換の対象外だったもの (.webp など)
#   UNPROCESSED<TAB><件数>                必ず 1 行。cancel で着手しなかったもの
#   KEPT<TAB><件数>                       1 件以上のときのみ。CONVERTED のうち、元ファイルを
#                                         残すべきもの (convert.sh が KEEP: を返したもの)。
#                                         LIST / BYTES / RENAME には含めない
#   LARGER<TAB><件数>                     1 件以上のときのみ。元より大きくなるので出力を
#                                         捨てたもの (第 7 引数が 1 のときだけ)。
#                                         CONVERTED にも FAIL にも数えない
#   LIST<TAB><パス>                       KEPT 以外の成功が 1 件以上のときのみ。その「元ファイル」の
#                                         パスを NUL 区切りで並べたファイル (ゴミ箱へ移してよいもの)
#   BYTES<TAB><変換前><TAB><変換後>       LIST に載せたファイルの合計サイズ (バイト)。LIST があり、
#                                         全件のサイズを取れたときのみ。通知の表示用
#   RENAME<TAB><パス>                     リネーム対象が 1 件以上のときのみ。「出力パス」と
#                                         「リネーム先」のペアを NUL 区切りで並べたファイル。
#                                         元ファイルが出力名を占有していた場合 (同じ形式のまま
#                                         余白だけ削ったときなど) に出る。ゴミ箱へ移したあとで
#                                         実行すること。元ファイルを残す設定なら実行しない
#   ERRLOG<TAB><パス>                     失敗が 1 件以上のときのみ。失敗ごとに、元ファイルのパス・理由・
#                                         変換ツールのエラー出力を並べたファイル。作業ディレクトリの
#                                         中にあるので、残したければ削除する前に写すこと
#   FAIL<TAB><ファイル名><TAB><理由>      失敗 1 件につき 1 行
#
# ただし入力リストが見つからないときだけは、TMP と FAIL の 2 行で終わる
# (CONVERTED / SKIPPED / UNPROCESSED は出ない)。呼び出し側はパースの前に
# 3 つのカウンタを 0 で初期化すること。
#
# 作業ディレクトリ内のファイルは呼び出し側との取り決め:
#   results/    1 ファイル完了ごとに 1 件増える。数えれば完了件数になる（進行度表示用）
#   cancel      呼び出し側が作ると、未着手のファイルを変換せず UNPROCESSED として終える
#   exit        処理を終えると必ず作られる。呼び出し側の待ちループの終了条件
#
# 実際の変換は convert.sh が 1 ファイルずつ担当する（stdout 契約はそちらを参照）。
# 元ファイルの削除はここでも行わない。呼び出し側(droplet)が LIST を使って行う。
set -u

listfile="${1:-}"
q="${2:-85}"
par="${3:-0}"
workdir="${4:-}"
fmt="${5:-webp}"
trim="${6:-0}"
case "$trim" in
1) ;;
*) trim=0 ;;
esac
skiplarger="${7:-0}"
case "$skiplarger" in
1) ;;
*) skiplarger=0 ;;
esac

here=$(cd "$(dirname "$0")" && pwd)
converter="$here/convert.sh"

# 作業ディレクトリは最初に確定させる。呼び出し側は起動直後から results/ を数えるため、
# 存在しない状態を長く作らない。
if [ -n "$workdir" ] && mkdir -p "$workdir" 2>/dev/null; then
	tmp="$workdir"
else
	tmp=$(mktemp -d -t dropvert)
fi
printf 'TMP\t%s\n' "$tmp"
mkdir -p "$tmp/inputs" "$tmp/parts" "$tmp/results" "$tmp/errors"

# どんな終わり方をしても exit を残す。これが無いと呼び出し側の待ちループが抜けられない。
mark_done() { : >"$tmp/exit" 2>/dev/null || true; }
trap mark_done EXIT

if [ ! -f "$listfile" ]; then
	# ここだけは 3 つのカウンタを出さずに終わる (冒頭の契約を参照)。
	# 呼び出し側 (AppleScript) はパースの前に 0 で初期化するので実害は無い。
	printf 'FAIL\t-\t入力リストが見つからない\n'
	exit 0
fi

# 並列度の決定
case "$par" in
'' | *[!0-9]*) par=0 ;;
esac
if [ "$par" -eq 0 ]; then
	par=$(sysctl -n hw.ncpu 2>/dev/null || echo 4)
fi

# 入力に連番を振り、1 ファイル 1 パスで書き出す。
# 結果も同じ連番で受け取るため、完了順に関係なく入力と結果が 1:1 で対応する。
# パイプへ並列に書き込ませないのは、行が混ざると「失敗したファイルを削除する」
# 事故につながるため。
total=0
while IFS= read -r line || [ -n "$line" ]; do
	[ -z "$line" ] && continue
	total=$((total + 1))
	printf -v idx '%04d' "$total"
	printf '%s' "$line" >"$tmp/inputs/$idx"
done <"$listfile"

if [ "$total" -eq 0 ]; then
	printf 'CONVERTED\t0\nSKIPPED\t0\nUNPROCESSED\t0\n'
	exit 0
fi

# 並列変換。結果は parts/ に書いてから results/ へ mv する。
# mv は同一ディレクトリ内でアトミックなので、results/ の件数は
# 「開始した件数」ではなく「完了した件数」になる（進行度がずれない）。
# cancel があれば変換せず CANCELLED を返す。中断でも「変換に失敗したファイル」を
# 作らない。エラー出力は結果に混ざらないよう、errors/ に 1 入力 1 ファイルで受ける。
# CANCELLED を SKIP と分けているのは、利用者に見せる文言を
# 「対象外」と「未処理」で区別できるようにするため。
# $1 等は子プロセスの bash が展開する位置引数で、シングルクォートは
# 意図的（親シェルで展開させない）。SC2016 はその指摘なので無効化する。
# shellcheck disable=SC2016
seq 1 "$total" | xargs -P "$par" -I{} /bin/bash -c '
	printf -v idx "%04d" "$1"
	if [ -e "$2/cancel" ]; then
		printf "CANCELLED" >"$2/parts/$idx"
	else
		src=""
		IFS= read -r src <"$2/inputs/$idx"
		"$3" "$src" "$4" "$5" "$6" "$7" >"$2/parts/$idx" 2>"$2/errors/$idx"
	fi
	exec mv -f "$2/parts/$idx" "$2/results/$idx"
' _ {} "$tmp" "$converter" "$q" "$fmt" "$trim" "$skiplarger"

# 集約は逐次で行う（競合の余地をなくす）。
# 1 件ごとに外部コマンドを起動すると、小さい画像では変換そのものより集約の方が
# 長くかかる。ここは bash の組み込みだけで済ませること。
converted=0
kept=0
skipped=0
larger=0
unprocessed=0
renames=0
succlist="$tmp/succeeded.list"
outlist="$tmp/outputs.list"
renlist="$tmp/rename.list"
: >"$succlist"
: >"$outlist"
: >"$renlist"
errlog="$tmp/errors.log"
: >"$errlog"
logged=0

# 失敗 1 件ぶんの記録を errors.log に足す。変換ツールが大量に出力しても
# ログが膨らまないよう、1 件あたり 1000 文字 x 50 行で打ち切る。
# 記録できなくても、集約の結果には影響させない。
log_failure() {
	# <元ファイルのパス> <理由> <エラー出力のファイル>
	local line="" n=0
	{
		[ "$logged" = "1" ] || printf '出力形式: %s / 画質: %s / 余白の削除: %s\n' "$fmt" "$q" "$trim"
		printf '\n%s\n理由: %s\n' "${1:--}" "$2"
		if [ -s "$3" ]; then
			while [ "$n" -lt 50 ] && { IFS= read -r -n 1000 line || [ -n "$line" ]; }; do
				printf '%s\n' "$line"
				n=$((n + 1))
			done <"$3"
		fi
	} 2>/dev/null >>"$errlog"
	logged=1
}

i=1
while [ "$i" -le "$total" ]; do
	printf -v idx '%04d' "$i"
	i=$((i + 1))
	# 必ず空に戻してから読む。読めなかったときに 1 つ前のファイルの値が残ると、
	# 別の入力の結果と取り違えて、失敗したファイルを削除する事故になる。
	# (read は末尾に改行が無いと 1 を返すが、値は入っているので終了コードは見ない)
	src=""
	res=""
	IFS= read -r src 2>/dev/null <"$tmp/inputs/$idx"
	[ -f "$tmp/results/$idx" ] && IFS= read -r res <"$tmp/results/$idx"
	keep=0
	if [ "${res#KEEP:}" != "$res" ]; then
		keep=1
		res="${res#KEEP:}"
	fi

	reason=""
	if [ -z "$src" ]; then
		# どのファイルの結果か分からないものを成功に数えない
		reason="入力パスを読めない"
	elif [ -z "$res" ]; then
		reason="変換プロセスが異常終了"
	elif [ "$res" = "SKIP" ]; then
		skipped=$((skipped + 1))
	elif [ "$res" = "LARGER" ]; then
		larger=$((larger + 1))
	elif [ "$res" = "CANCELLED" ]; then
		unprocessed=$((unprocessed + 1))
	elif [ "${res#FAIL:}" != "$res" ]; then
		reason="${res#FAIL:}"
		# 理由が空でも失敗として数える (下の出力は reason の有無で決まる)
		[ -n "$reason" ] || reason="変換失敗"
	elif [ ! -s "$res" ]; then
		# convert.sh は検証済みのパスしか返さないが、削除の直前なので念のため再確認する
		reason="出力ファイルを確認できない"
	elif [ "$keep" = "1" ]; then
		# 元ファイルは残すので、ゴミ箱へ移す LIST に載せない
		converted=$((converted + 1))
		kept=$((kept + 1))
	else
		converted=$((converted + 1))
		printf '%s\0' "$src" >>"$succlist"
		printf '%s\0' "$res" >>"$outlist"

		# 元ファイル自身が出力名を占有していた場合 (同じ形式のまま余白だけ削った
		# ときなど)、採番されて "-1" が付いている。元ファイルをゴミ箱へ移したあとなら
		# その名前が空くので、呼び出し側にリネームを頼む。
		#
		# 宛先は「元ファイルと同じ場所・同じ名前・出力の拡張子」に限る。無関係な
		# 既存ファイルを踏まないよう、それが元ファイル自身を指すときだけ渡す。
		# 拡張子の綴りだけが違う場合 (a.JPG → a.jpg) も同じ扱いにしたいので、
		# 大文字小文字を無視して比べる。target は src の拡張子を差し替えただけで、
		# それより前は必ず同じなので、比べるのは拡張子だけでよい。ドットの無い
		# パスは ${src##*.} が全体を返すので、先に除く。
		outext="${res##*.}"
		target="${src%.*}.$outext"
		sameext=0
		shopt -s nocasematch
		[[ "$src" == *.* && "${src##*.}" == "$outext" ]] && sameext=1
		shopt -u nocasematch
		if [ "$target" != "$res" ] && [ "$sameext" = "1" ]; then
			printf '%s\0%s\0' "$res" "$target" >>"$renlist"
			renames=$((renames + 1))
		fi
	fi

	if [ -n "$reason" ]; then
		# フォルダは末尾に / が付いて渡ってくる。落としてから名前を取らないと空になる。
		base="$src"
		while [ "${base%/}" != "$base" ]; do base="${base%/}"; done
		base="${base##*/}"
		printf 'FAIL\t%s\t%s\n' "${base:--}" "${reason//$'\t'/ }"
		log_failure "$src" "$reason" "$tmp/errors/$idx"
	fi
done

# NUL 区切りのリストに並んだファイルの合計バイト数。1 件でもサイズを取れなければ
# 何も出さない (欠けた合計から削減率を出すと、もっともらしい嘘になる)。
# 1 件ごとに stat を起動すると集約が遅くなるので、xargs でまとめて渡す。
total_bytes() {
	# <NUL 区切りのファイル> <件数>
	/usr/bin/xargs -0 /usr/bin/stat -L -f %z -- <"$1" 2>/dev/null |
		/usr/bin/awk -v want="$2" '{sum += $1; n++} END {if (n == want) printf "%.0f", sum}'
}

printf 'CONVERTED\t%s\n' "$converted"
printf 'SKIPPED\t%s\n' "$skipped"
printf 'UNPROCESSED\t%s\n' "$unprocessed"
if [ "$kept" -gt 0 ]; then
	printf 'KEPT\t%s\n' "$kept"
fi
if [ "$larger" -gt 0 ]; then
	printf 'LARGER\t%s\n' "$larger"
fi
if [ "$renames" -gt 0 ]; then
	printf 'RENAME\t%s\n' "$renlist"
fi
if [ -s "$errlog" ]; then
	printf 'ERRLOG\t%s\n' "$errlog"
fi
listed=$((converted - kept))
if [ "$listed" -gt 0 ]; then
	printf 'LIST\t%s\n' "$succlist"

	# 表示のためだけの値なので、呼び出し側が後始末に使う行をすべて出してから計算する。
	# 元ファイルはまだ動いていない (ゴミ箱へ移すのは呼び出し側) ので、ここで測れる。
	before=$(total_bytes "$succlist" "$listed")
	after=$(total_bytes "$outlist" "$listed")
	if [ -n "$before" ] && [ -n "$after" ]; then
		printf 'BYTES\t%s\t%s\n' "$before" "$after"
	fi
fi
