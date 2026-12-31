# Dropvert

<img src="assets/Dropvert.png" alt="Dropvert icon" width="96">

[日本語](README.md)

A dead simple drag & drop image converter for macOS.

Drop files onto the app icon. Dropvert writes the converted images to **the same folder** and moves the originals to the Trash once each new file has been checked. There is nothing else to click.

You can convert to WebP, AVIF, JPEG or PNG (WebP by default). To change settings, double-click the app icon.

> [!NOTE]
> **The app itself is in Japanese only.** The settings window, notifications and error messages are not translated; the [Settings](#settings) section below explains what each item means. This page is a shorter version of the [Japanese README](README.md), which has the full details.

## Features

- **Just drop** — drop many files at once; no save dialog
- **Careful cleanup** — only originals that converted successfully go to the Trash, so you can put them back. Files that failed, and animations that would be reduced to a single frame, stay where they are
- **Nothing leaves your Mac** — all conversion happens locally
- **No file limit** — converts as many images in parallel as you have CPU cores
- **Many input formats** — including HEIC, AVIF and PSD
- **No background process** — it runs when you drop files and quits when it is done

## Requirements

- A Mac with Apple silicon and macOS 15 or later
- macOS 26 or later to convert to AVIF

The WebP tools are bundled. If they do not run on your Mac, install them with `brew install webp`.

## Install

Use one of the following. Then keep the app in the Dock or on the desktop so it is easy to drop files on.

### Homebrew

```sh
brew install --cask suemura/tap/dropvert
```

This builds the app on your Mac, so you need the Command Line Tools (`xcode-select --install`), but macOS shows no warning on first launch.

### Download the zip

1. Download [Dropvert.zip](https://github.com/Suemura/dropvert/releases/latest/download/Dropvert.zip), unzip it, and move `Dropvert.app` to the Applications folder.
2. Double-click it. macOS says "Dropvert" was not opened. Click **Done**, not **Move to Trash**.
3. Open **System Settings > Privacy & Security**, scroll down, and click **Open Anyway** next to Dropvert.
4. Click **Open Anyway** again and confirm with your password.

The warning appears because the app is not notarized by Apple. You may need to repeat this after installing a new version. Instead of steps 2 to 4, you can also run `xattr -dr com.apple.quarantine /Applications/Dropvert.app`.

### Build from source

You need the Command Line Tools (or Xcode).

```sh
xcode-select --install   # if not installed yet
git clone https://github.com/Suemura/dropvert.git
cd dropvert
./build.sh
```

This creates `~/Applications/Dropvert.app`. To put it somewhere else, pass a folder: `./build.sh /Applications`. The first build downloads the bundled WebP tools (about 5 MB) from Google.

## Usage

1. Drop one or more images onto the `Dropvert.app` icon.
2. A progress window shows how many files are done. Press the stop button to cancel; files not yet started are left untouched.
3. The converted files appear in the same folder, and the originals move to the Trash.
4. A notification shows the number of files and the total size before and after (you can [choose a dialog instead](#settings)). If anything failed, a dialog lists the files and the reasons.

Existing files are never overwritten. If `photo.webp` already exists, the new file is named `photo-1.webp`. Folders are not converted.

### From the right-click menu

You can also select images in Finder, right-click, and choose **Open With > Dropvert**. As with dropping, conversion starts without asking and the originals move to the Trash.

- If Dropvert is not listed, double-click the app once. macOS may not know about it right after you install it.
- Do not turn on "Always Open With". Every image you double-click would then be converted and its original moved to the Trash.

### When the original stays

Even when originals are set to go to the Trash, the original stays in place when:

- an animation or a multi-page image became a single image (animated GIF to WebP keeps the animation, so that original is moved to the Trash as usual)
- an image with transparency was converted to JPEG
- you turned on "元より大きくなる画像は変換しない" and the converted file would be larger (see [Settings](#settings)). By default, images are converted even if they become larger
- the file is already in the output format (unless margins are trimmed)
- the conversion failed, the image could not be read, or a JPEG, PNG, HEIC or AVIF file was cut off partway

Not all damage can be detected. A cut-off BMP or PSD, or an image whose contents are partly corrupted, may still convert, and its original would move to the Trash. Check the converted images before emptying the Trash.

## What is lost in conversion

**Converting to WebP removes the capture date, location, camera model and similar metadata.** To keep them, turn off moving originals to the Trash, or choose another format.

| Information | WebP | AVIF / JPEG / PNG |
| --- | --- | --- |
| Capture date, camera, lens | Removed | Kept |
| **Location (GPS)** | Removed | **Kept** |
| Author, copyright, description, keywords, rating | Removed | Kept |
| Color profile (ICC) | Kept (except from GIF) | Kept |
| Orientation | Displays correctly | Displays correctly |
| File modification date | Kept | Kept |
| Finder tags | Removed | Removed |

AVIF, JPEG and PNG files keep the location, so take care before publishing photos taken at home. We checked this with JPEG, HEIC, PNG and TIFF files; other formats and camera-specific data have not been tested.

## Settings

**Double-click** the app icon to open the settings window. There is no save button; changes are saved immediately and used from the next drop.

| Label in the app | Meaning | Default |
| --- | --- | --- |
| Menu at the top right | Output format | WebP |
| 画質 | Quality, `0` to `100`. The far right (可逆) is lossless for WebP, and the highest quality for JPEG and AVIF. Not used for PNG. When converting PNG files to WebP, lossless is used at any quality if it gives a smaller file | `85` |
| 変換に成功した元ファイルをゴミ箱に入れる | Move originals to the Trash after a successful conversion | On |
| 単色で塗りつぶされた余白を自動で削除する | Trim solid-color margins. Only pixels of exactly the same color are removed. Files already in the output format are then re-encoded too. Not applied to GIF | Off |
| 元より大きくなる画像は変換しない | Discard the converted file and keep the original if the result would be larger. Applies to PNG, JPEG, GIF, WebP and AVIF files converted to WebP or AVIF, except when margins were trimmed | Off |
| 変換完了時に結果をダイアログで表示する | Show the result in a dialog instead of a notification. Files dropped before you close the dialog are not processed | Off |
| デフォルトに戻す | Restore the defaults | |

## Privacy

All conversion happens on your Mac. **Dropvert does not send your images or file names anywhere**, collects no usage data and does not check for updates. The network is used only at build time, to download the WebP tools.

Dropvert keeps these files on your Mac: your settings (`~/Library/Preferences/io.github.suemura.dropvert.plist`), an empty lock file for the settings window (`~/Library/Caches/io.github.suemura.dropvert.prefs.lock`), and a log of the most recent drop that had failures (`~/Library/Logs/Dropvert.log`). The log contains full file paths, so check it before sharing.

## Other apps you may prefer

| If you want to | Try |
| --- | --- |
| Shrink videos and PDFs too, or process a folder or the clipboard automatically | [Clop](https://lowtechguys.com/clop/) (the free version takes up to 5 files per drop; paid version available) |
| Shrink JPEG, PNG, GIF or SVG files without changing the format | [ImageOptim](https://imageoptim.com/mac) (free) |
| Tune one image at a time while comparing the result | [Squoosh](https://squoosh.app/) (free, runs in the browser) |
| Convert a few images without installing anything | The Finder [quick action](https://support.apple.com/guide/mac-help/perform-quick-actions-in-the-finder-on-mac-mchl97ff9142/mac) "Convert Image" |

Checked against each project's official site or source code in December 2026.

## Reporting problems

Please open an [issue](https://github.com/Suemura/dropvert/issues/new/choose); English is fine. For security problems, see [SECURITY.md](SECURITY.md). Developer documentation is in [CONTRIBUTING.md](CONTRIBUTING.md) (Japanese).

## About the name

`Dropvert` = drop + convert. It is not related to the web service of the same name (dropvert.com).

## License

MIT. Licenses for the bundled WebP tools are in [THIRD_PARTY_LICENSES.txt](THIRD_PARTY_LICENSES.txt).
