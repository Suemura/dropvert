# CLAUDE.md

このファイルは Claude Code がこのリポジトリで作業する際の指針です。

## プロジェクト概要

Dropvert は macOS 用のドラッグ&ドロップ画像コンバータです。AppleScript の droplet（`osacompile` でビルドした `.app`）と Bash スクリプト、それに設定ウィンドウ用の小さな Swift バイナリ（`Prefs.swift`）で構成されており、常駐プロセスも依存フレームワークも持ちません。

出力形式は WebP / AVIF / JPEG / PNG から選べます（デフォルトは WebP）。形式固有の記述は品質のマッピングと `case` 文の分岐に閉じ込めてください。ファイル名・プロジェクト名は形式非依存です（`convert.sh`、`Dropvert.app`）。

## 設計上の原則

この 3 点はプロジェクトの根幹であり、リファクタリングで壊してはいけません。

1. **設定を触らなくても使える** — デフォルト値だけで実用的に動く状態を保つ。設定はダブルクリック（`on run`）で開く 1 枚のウィンドウ（`Prefs.swift`）に収め、タブやセクション分けが必要になるほど項目を増やさない。保存ボタンは置かず、値を変えた瞬間に保存する。ドロップ時（`on open`）の操作は増やさない（設定画面を経由させない・変換前に確認を挟まない）。常駐プロセスや独自形式の設定ファイルは追加せず、保存先は `defaults`（`io.github.suemura.dropvert`）を使う。進行度表示は AppleScript アプレットが標準で出す進捗ウィンドウ（`progress` プロパティ）だけを使い、処理が終われば自動で消えるものに限る
2. **元ファイルの削除は必ず検証の後** — 変換コマンドが正常に終了し、出力ファイルがサイズ 0 でなく対象の形式として読めることを確認して初めてゴミ箱へ移動する。`rm` は使わず `NSFileManager` の `trashItemAtURL` を使う（「元に戻す」を残す）。変換に失敗したファイルは絶対に削除しない。変換に成功しても、複数の画像が 1 枚になったものと、透過が失われたもの（JPEG への変換）は設定によらず残す
3. **既存ファイルを上書きしない** — 出力名が衝突したら `-1`, `-2` … を付けて退避する

## ファイル構成と役割

1 行ずつの説明と、層をまたぐ契約だけを書いています。各ファイルの詳しい仕様は「注意点」の表の文書にあります。

- `Dropvert.applescript` — droplet 本体。`on open` で `run.sh` を **1 回だけ** 起動し、進行度を表示し、成功分を `trash.js` に渡し、`RENAME` を実行し、結果を通知する。`on run` は `Prefs` を起動するだけ。設定の**読み出し**はここに閉じ込め、変換ロジックは書かない
- `Prefs.swift` — 設定ウィンドウ。設定を**書くのはここだけ**。変換・削除・並列制御には関わらない
- `run.sh` — 複数ファイルの変換を `xargs -P` で並列実行し、結果を集約するオーケストレータ。**元ファイルの削除は行わない**。stdout はタブ区切りのサマリ行のみを返す契約:
  - `TMP<TAB>作業ディレクトリ` — 必ず 1 行。呼び出し側が使い終わったら削除する
  - `CONVERTED<TAB>件数` / `SKIPPED<TAB>件数` / `UNPROCESSED<TAB>件数` — 必ず各 1 行（**入力リストが見つからないときだけは 3 行とも出ず、`TMP` と `FAIL` の 2 行で終わる**。読み手はパースの前に 0 で初期化すること）。`SKIPPED` は変換の対象外だったもの（`.webp` など）、`UNPROCESSED` は `cancel` で着手しなかったもの。利用者に見せる文言を「すでに WebP」と「未処理」で区別するために分けている。`SKIP` は入力が出力形式と同じ形式のときだけという前提で、droplet が出力形式の名前から文言を作っている。別の理由で `SKIP` を返すようにするなら文言も直すこと
  - `KEPT<TAB>件数` — 1 件以上のときのみ。`CONVERTED` のうち、元ファイルを残すべきもの（`convert.sh` が `KEEP:` を返したもの）。`LIST` / `BYTES` / `RENAME` には載せない
  - `LARGER<TAB>件数` — 1 件以上のときのみ。元より大きくなるので出力を捨てたもの（第 7 引数が `1` のときだけ）。`CONVERTED` にも `SKIPPED` にも `FAIL` にも数えない
  - `BYTES<TAB>変換前<TAB>変換後` — `LIST` に載せたファイルの合計サイズ（バイト）。`LIST` があり、**全件のサイズを取れたときのみ**。通知の表示にだけ使い、処理の判断には使わない
  - `LIST<TAB>パス` — `KEPT` 以外の成功が 1 件以上のときのみ。その**元ファイル**（ゴミ箱へ移してよいもの）のパスを NUL 区切りで並べたファイル
  - `RENAME<TAB>パス` — リネーム対象が 1 件以上のときのみ。「出力パス」と「リネーム先」のペアを NUL 区切りで並べたファイル。同じ形式のまま余白だけ削ったときのように、**元ファイルが出力名を占有していた**場合に出る。ゴミ箱へ移したあとに実行すること（元ファイルを残す設定なら実行しない）
  - `ERRLOG<TAB>パス` — 失敗が 1 件以上のときのみ。失敗ごとに元ファイルのパス・理由・変換ツールのエラー出力を並べたファイル（1 件あたり 1000 文字 × 50 行まで）。作業ディレクトリの中に作るだけで、**`run.sh` は `~/Library/Logs` に触れない**（テストや単体での実行で利用者のログを上書きしないため）
  - `FAIL<TAB>ファイル名<TAB>理由` — 失敗 1 件につき 1 行

  第 4 引数に作業ディレクトリを渡せる（省略時は `mktemp`）。呼び出し側が進行度を見張るため。第 5 引数は出力形式（省略時 `webp`）、第 6 引数は余白トリム（省略時 `0`）、第 7 引数は元より大きくなる出力を捨てるか（省略時 `0`）で、どれも `convert.sh` にそのまま渡す。作業ディレクトリの中身も契約の一部:
  - `results/` — 1 ファイル完了ごとに 1 件増える。数えれば完了件数になる。結果は `parts/` に書いてから `mv` するので、「開始した件数」ではなく「完了した件数」を表す
  - `errors/` — `convert.sh` のエラー出力。入力と同じ連番で 1 件 1 ファイル
  - `cancel` — 呼び出し側が作ると、未着手のファイルを変換せず `UNPROCESSED` として終える
  - `exit` — 処理を終えると必ず作られる。呼び出し側の待ちループの終了条件
- `trash.js` — 渡されたパスを `NSFileManager` でゴミ箱へ移動する JXA スクリプト。失敗したパスを 1 行ずつ stdout に返す。**成功時の出力は 0 バイト**（空行も失敗と数えられる）
- `Trim.swift` — 余白の矩形、画像の向き、途中で切れていないか、画像の枚数、透過を調べるバイナリ。**画像は読むだけ**で、切り出しもエンコードも行わない
- `convert.sh` — 1 ファイルの変換のみを担う。**元ファイルの削除は行わない**（責務分離）。第 3 引数が出力形式（省略時 `webp`）、第 4 引数が余白トリム（`1` で有効、省略時 `0`）、第 5 引数が元より大きくなる出力を捨てるか（`1` で有効、省略時 `0`）。stdout で結果を返す契約:
  - 成功 → 生成したファイルの絶対パス（拡張子は出力形式による）
  - 成功したが元ファイルを残すべき → `KEEP:` に続けて同じパス（画像を複数含むファイルが 1 枚になったとき、透過のある画像を JPEG にしたとき）
  - 元より大きくなるので出力を捨てた → `LARGER`（第 5 引数が `1` で、出力形式が WebP / AVIF のときだけ。比べる条件は `.claude/rules/convert.md`）
  - 対象外 → `SKIP`（入力が出力形式と同じ形式のとき。`jpeg` は `.jpg` / `.jpeg` / `.jpe` を対象外とする。ただし**余白トリムが有効で削れる余白があるときは変換する** — 切り出しのための再エンコード）
  - 失敗 → `FAIL:理由`（理由は 1 行のみで、決まった日本語から選ぶ。そのままダイアログに出るので、パスやツールの生の出力を混ぜない。生の出力は stderr に出す）
- `build.sh` — アプリをビルドし、必要なものを `Contents/Resources/` に同梱し、**最後に ad-hoc 署名を付け直す**
- `VERSION` — バージョン番号（SemVer）。**バージョンの唯一の出どころ**。cask の雛形の `version` と一致させる（`lint.sh` が検査する）
- `assets/` — アイコン。PNG（元画像と README 用）と ICNS（同梱用）の両方を更新する
- `packaging/Casks/dropvert.rb` — Homebrew cask の雛形
- `.github/workflows/release.yml` — `v<版>` のタグで動き、`ci.yml` と同じ検査を通してから、ビルド済みの zip と cask を付けて GitHub リリースを公開する
- `lint.sh` — 静的チェック。検査のみで、変換・削除・ビルドには関与しない
- `tests/run.sh` — `convert.sh` 層と `run.sh` 層の自動テスト。一時ディレクトリの中だけで動き、**利用者の実ファイルには触れない**
- `tests/quad.sh` — 四隅の色が違う画像を作り、向きを調べる部品。`tests/run.sh` と `tests/bundle.sh` が読み込む
- `tests/bundle.sh` / `tests/icon.swift` / `tests/cask.sh` / `tests/zip.sh` — ビルドしたアプリ、アイコンの表示、cask のインストール、配布用の zip のテスト。どれもアプリは起動しない
- `THIRD_PARTY_LICENSES.txt` — 同梱する WebP ツールのライセンス。bundle にも入れる

stdout の契約は 2 段になっています。`convert.sh` の 1 行契約は `run.sh` が、`run.sh` のサマリ契約は AppleScript 側の分岐が依存しています。変更する場合は依存する側も同時に直してください。

## 設定（`defaults`）

設定は `defaults` のドメイン `io.github.suemura.dropvert` に保存します。キーはすべて string 型です。

- `quality` — `"0"`〜`"100"` または `"lossless"`（既定 `"85"`）
- `format` — `"webp"` / `"avif"` / `"jpeg"` / `"png"`（既定 `"webp"`）
- `originalAction` — `"trash"` / `"keep"`（既定 `"trash"`）
- `trimPadding` — `"on"` / `"off"`（既定 `"off"`）。単色余白の自動削除。AppleScript 側でシェルの語彙 `1` / `0` に写して `run.sh` へ渡す
- `skipLarger` — `"on"` / `"off"`（既定 `"off"`）。元より大きくなる画像を変換しない。`trimPadding` と同じく `1` / `0` に写して渡す
- `showResult` — `"on"` / `"off"`（既定 `"off"`）。失敗が無いときも、結果を通知ではなくダイアログで出す。AppleScript の中だけで使う

書くのは `Prefs.swift` だけ、読むのは `Dropvert.applescript` の `loadSettings` だけです。読み出しは毎回検証し、未設定・不正値なら既定値に落とします（**書き戻さない**。設定を触っていない利用者の plist を作らないため）。手で `defaults write` された値や古いバージョンが書いた値から身を守る役目もあるので、`Prefs` 側で検証しているからといって省かないでください。

ドメイン名は `Dropvert.applescript` の `property prefsDomain`、`Prefs.swift` の `Pref.domain`、`build.sh` の `bundle_id` の **3 箇所に書いてあり、一致していないと設定が黙って無視されます**（一致は `lint.sh` が調べます）。値の語彙（`trash` / `keep` など）も両側で一致させてください。チェックボックスが off のときも `"keep"` を明示的に書きます（キーを消すと読み手が既定の `"trash"` に落ち、チェックを外したのに元ファイルがゴミ箱へ行きます）。

出力形式ごとの品質の対応は `.claude/rules/convert.md` にあります。

## 注意点

macOS 固有の落とし穴と各ファイルの仕様は、次の文書に分けてあります。素直に書いた実装が壊れた結果として選ばれた書き方が多く、**元ファイルを失わないための根拠でもあります**。「もっと簡単に書ける」と思ったら、先に理由を探してください。

| 触るファイル | 読む文書 |
| --- | --- |
| `convert.sh` / `run.sh` / `Trim.swift` / 変換のテスト | `.claude/rules/convert.md` |
| `Dropvert.applescript` / `Prefs.swift` / `trash.js` | `.claude/rules/droplet.md` |
| `build.sh` / `lint.sh` / `VERSION` / `assets/` / `packaging/` / `.github/workflows/` / ビルドしたアプリと cask のテスト | `.claude/rules/build.md` |
| すべての `*.sh` | `.claude/rules/shell.md` |

対象のファイルを Read / Edit / Write で開くと、対応する文書が自動で読み込まれます。**`git diff` や `grep` で見ただけのとき、`sed -i` などで書き換えるときは読み込まれません。** その場合と、変更の計画・レビューをするときは、対応する文書を先に Read で読んでください。

どの作業でも崩してはいけないもの（理由は上の文書にあります）:

- ゴミ箱への移動は `trash.js` だけで行う。Finder への AppleEvent に置き換えず、移動のコマンドにパイプを足さない
- `RENAME` の実行は、必ずゴミ箱への移動の後に置く
- 出力名は `noclobber` で予約する。エンコーダには一時ディレクトリへ書かせ、確かめてから `cp` で写す（直接書かせない。`mv` にしない）
- 並列実行の結果は `inputs/NNN` と `results/NNN` の 1:1 対応で受け取る。複数プロセスの stdout を 1 つのパイプにまとめない
- `sips` の終了コード 0 を、入力や出力が正しい証拠にしない。`Trim --inspect` の検査と矩形の検証を外さない
- アニメーション WebP を同じ形式へ書き戻さない（1 フレームに潰れる）
- パスをコマンドラインに積み上げない。`do shell script` の引数は `quoted form of` を通す。名前に改行を含むファイルは変換しない
- `run.sh` の生存確認に `kill -0` を使わない。待ちループには時間の上限を置く
- 「停止」（エラー -128）で後始末を飛ばさない。設定ウィンドウの終了を同期で待たない
- ビルド後に bundle の中身を書き換えたら、必ず再署名する
- `/bin/bash` 3.2 の `set -u` の下で空配列を展開しない（`bash -n` では見つからない）

新しい落とし穴を見つけたら、対応する文書の「注意点」に足します。この一覧に足すのは、破ると元ファイルを失う、または黙って壊れるものだけです。

## ビルドと確認

```sh
./build.sh                  # ~/Applications/Dropvert.app を生成
./build.sh /Applications    # 出力先を指定
```

ビルドは既存の `.app` を削除してから作り直します。ソースを編集したら必ず再ビルドしてください。**アプリ内の `convert.sh` を直接編集しても、次のビルドで上書きされます。**

WebP ツールの版の更新とリリースの手順は [CONTRIBUTING.md](CONTRIBUTING.md) にあります。

## テスト方法

CI（`.github/workflows/ci.yml`、`macos-15` と `macos-latest`）が push / PR ごとに自動で回すのは **`./lint.sh`・`./tests/run.sh`・ビルド + 署名検証・`./tests/bundle.sh`・`./tests/cask.sh`・`./tests/zip.sh`**です。`convert.sh` や `run.sh` を変更したら、手で試す前に `./tests/run.sh` を回してください（15 秒ほど）。

```sh
./tests/run.sh                      # convert.sh 層と run.sh 層の自動テスト
DROPVERT_TEST_KEEP=1 ./tests/run.sh # 失敗を調べるとき（作業ディレクトリを残す）
```

実際のドラッグ&ドロップ、進捗ウィンドウと「停止」、`trash.js` の失敗検知、通知の文言、設定ウィンドウの見た目は CI では確認できません。**変更したら [docs/manual-testing.md](docs/manual-testing.md) を Read で開き、変更した層に対応する節のケースを手で確かめてください。**

- テスト素材は必ず `/tmp` の下に作る（変換に成功するとゴミ箱へ移動されるため、利用者のファイルを使わない）
- **`defaults delete <ドメイン>` を後片付けに使わない**。利用者が選んだ設定ごと消える。触ったキーだけを消すか、元の値へ戻す
- `convert.sh` を単体で試すときは、`swiftc -O -o ./Trim Trim.swift` で `Trim` を作っておく。無いと**黙って検査とトリムなしで変換する**

## 開発ハーネス（`.claude/`）

- **コマンド**: `/start-issue <Issue番号>`（Issue 起点で worktree 作成 → 計画 → 実装 → 検証 → レビュー → PR 作成まで自走）、`/review-pr <PR番号>`、`/resolve-pr-comments <PR番号>`
- **エージェント**: `planner`（実装計画と Sprint Contract の策定）、`reviewer`（PR 作成前の独立レビュー）
- **ルール**: `workflow-orchestration` — サブエージェントの使い分け、コンテキストの手渡し、完了前検証の指針。ほかの 4 つ（`convert` / `droplet` / `build` / `shell`）は「注意点」の表を参照

@.claude/rules/workflow-orchestration.md

## コミット・公開について

- コミットメッセージは通常の記述で構いません（Conventional Commits 推奨）
- README.md / CONTRIBUTING.md / CLAUDE.md などのドキュメントは通常の日本語で記述します（README.en.md だけは英語）
- README.md は利用者向けに保ち、スクリプトの引数・出力の仕様・テスト・リリースの手順は CONTRIBUTING.md に書きます。README.en.md は README.md の要点だけの英語版で、細かい仕様は増やしません。手で確かめる項目は docs/manual-testing.md に書き、内容を二重に持たせません
- 公開リポジトリのため、絶対パス（`/Users/...`）や個人情報をコミットしないでください
