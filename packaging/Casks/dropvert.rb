# Homebrew cask の雛形。
#
# これは「置いてあるだけ」のファイルで、まだどの tap にも公開されていない。
# 公開するときは Suemura/homebrew-tap リポジトリの Casks/ へこの内容をコピーし、
# `brew install --cask suemura/tap/dropvert` で入る形にする。
#
# 配布物ではなくソースから利用者の手元でビルドする形にしているのは、
# Apple Developer Program の証明書による署名と公証（notarization）を持たないため。
# ビルド済みの .app をダウンロードさせると quarantine 属性が付き、
# 「開発元を確認できないため開けません」になる。ad-hoc 署名は公証の代わりにならない。
#
# version は VERSION ファイルと必ず一致させること。ズレていたら lint.sh が落ちる。
# 書き換えたら tests/cask.sh で実際にインストールできることを確かめる。
#
# リリース時の手順は CONTRIBUTING.md の「リリース」節を参照。sha256 はタグの tarball から
# 取得する:
#   curl -sL https://github.com/Suemura/dropvert/archive/refs/tags/v0.1.0.tar.gz | shasum -a 256

cask "dropvert" do
  version "0.1.0"
  sha256 "REPLACE_WITH_SHA256"

  url "https://github.com/Suemura/dropvert/archive/refs/tags/v#{version}.tar.gz"
  name "Dropvert"
  desc "Drag-and-drop image converter"
  homepage "https://github.com/Suemura/dropvert"

  depends_on arch: :arm64
  depends_on macos: :sequoia

  app "Dropvert.app"

  # 展開したソースをその場でビルドし、成果物を app artifact として渡す。
  # installer script: ではなく preflight_steps + app にしているのは、artifact を
  # 持たない形にすると brew uninstall がアプリを消せなくなるため。
  # GitHub の tarball は先頭に「dropvert-<版>」のフォルダを持ち、Homebrew は
  # それを剥がさない。network_access は build.sh が WebP ツールを取得するため。
  preflight_steps do
    run "dropvert-#{version}/build.sh",
        base:           :staged_path,
        args:           ["{{staged_path}}"],
        network_access: true,
        print_stdout:   true
  end

  zap trash: "~/Library/Preferences/io.github.suemura.dropvert.plist"
end
