---
paths:
  - "*.sh"
---

# シェルスクリプト共通の注意点

macOS の `/bin/bash` 3.2 と shellcheck に固有のものです。

- **`set -u` の下で空配列を展開しないでください**。macOS の `/bin/bash` は 3.2 で、`arr=()` に対する `"${arr[@]}"` が `unbound variable` になります。`convert.sh` の `sips` オプション配列は必ず 1 要素以上を持たせ、`build.sh` の `swiftc_sdk` は空になりうるので `${arr[@]+"${arr[@]}"}` で展開しています。**`bash -n` では検出できません**（実行して初めて落ちます）。しかもこの環境では `swiftc` が Xcode のライセンス未同意で落ちてフォールバック側（配列に要素がある）を通るため、ライセンス同意済みの環境でしか露見しません。`swiftc` のスタブを PATH の先頭に置いて確かめられます
- **シェルのコメントの最初の単語を `shellcheck` にしないでください**。shellcheck はコメント先頭の `shellcheck` を directive として解釈しようとし、続きが `key=value` の形でないと SC1073 / SC1072 のエラーになります（日本語の説明文でも同様）。また directive 行に `--` などで理由を続けて書くのも同じエラーになります。disable の理由は directive の**前の行**に、`shellcheck` という単語を行頭以外に置いて書いてください（`lint.sh` と `run.sh` で実際に 2 回踏んだ罠です）
