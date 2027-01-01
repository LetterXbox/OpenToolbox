<p align="center">
  <img src="Design/AppIcon/AppIcon-1024.png" width="112" alt="OpenToolbox app icon">
</p>

<h1 align="center">OpenToolbox</h1>

<p align="center">
  <strong>86 everyday developer, text, image, PDF, media, and Mac utilities in one native macOS app.</strong>
</p>

<p align="center">
  <a href="https://github.com/LetterXbox/OpenToolbox/releases/latest"><img src="https://img.shields.io/github/v/release/LetterXbox/OpenToolbox?label=Latest%20Release" alt="Latest Release"></a>
  <img src="https://img.shields.io/badge/macOS-15%2B-blue" alt="macOS 15+">
  <img src="https://img.shields.io/badge/Apple%20Silicon%20%26%20Intel-Universal-informational" alt="Universal Binary">
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-GPL--3.0-green" alt="GPL-3.0 License"></a>
</p>

<p align="center">
  <a href="#install">Install</a> ·
  <a href="#tools">Tools</a> ·
  <a href="#privacy-and-network-access">Privacy</a> ·
  <a href="docs/KNOWN_LIMITATIONS.md">Known limitations</a> ·
  <a href="#build-from-source">Build</a>
</p>

---

OpenToolbox is a Swift and SwiftUI utility suite for macOS 15+. Built-in tools run locally on Apple frameworks, and tools that need external open-source CLI engines download them only when you ask.

- **Native macOS 15+.** Built with Swift, SwiftUI, and Apple frameworks with no Electron or web wrappers, packaged as a universal binary for Apple silicon and Intel.
- **Offline by default.** No accounts, telemetry, or file uploads. Built-in tools, including Translate, Transcribe, Summarize, and offline PDF conversion, process data locally on your Mac.
- **Originals untouched.** Exporting tools write collision-safe copies into `<output folder>/<yyyy-MM-dd>/<tool>/`, and Finder archive actions can also save collision-safe copies beside the originals. Existing files change only when you choose an in-place action (Batch Rename's **Rename in place** mode with undo, Find Duplicates moving selected copies to Trash, Quarantine Helper, or File Metadata & Cleanup removing extended attributes, toggling file flags, or cleaning `.DS_Store` and AppleDouble files).
- **On-demand engines.** Built-in tools need no extra downloads. Tools backed by external CLI binaries start disabled in the **Tool Catalog** and download pinned, SHA-256-verified builds only when you install them in **Engine Manager**.
- **Multi-window workflow.** Each window keeps its own tool state and `⌘K` **Quick Open** palette. Background jobs continue when you switch tools, and **Settings → General** adds optional menu bar mode, global `⌃⌥K` Quick Open, and launch at login (all off by default).
- **Optional Finder archive actions.** In **Settings → Quick Access in Finder**, you can turn on individual right-click commands (**Compress to ZIP**, **Compress to 7z**, **Compress with Options…**, and **Extract Archives**) or choose default double-click apps for ZIP, 7z, RAR, and TAR files. Every action starts off, appears directly at the bottom of Finder's right-click menu or under **Services** with no Quick Actions toggle in System Settings, and leaves existing file associations unchanged. **Compress to ZIP**, **Compress to 7z**, **Extract Archives**, and double-clicked archives run without opening an app window and show the result in Finder.

## Install

Requires **macOS 15 or later** (universal build; tested on Apple silicon only).

1. Download `OpenToolbox-<version>-macOS-universal.dmg` from [Releases](https://github.com/LetterXbox/OpenToolbox/releases) and open it.
2. Drag **OpenToolbox** into **Applications**.
3. Open **OpenToolbox** and click **Open** when macOS asks you to confirm an app downloaded from the internet. Releases are signed with an Apple Developer ID and notarized by Apple.

To verify a download against the SHA-256 digest shown on the release page, run:

```sh
shasum -a 256 OpenToolbox-<version>-macOS-universal.dmg
```

**Updates.** To check GitHub Releases manually, choose **OpenToolbox → Check for Updates…** or click **Check for Updates…** in **Settings → Updates**. In the same section, you can opt in to daily checks and automatic downloads, or turn on **Settings → Updates → Include test builds** for pre-releases. All three options are off by default on full releases. Before staging an update, OpenToolbox checks the GitHub SHA-256 digest, bundle identifier, version, and Developer ID signature (matching the installed app's Team ID and Hardened Runtime on every architecture). Ready updates install when you restart or quit, or when you choose **Restart to Update** in the menu bar.

## Tools

OpenToolbox includes 86 tools across five categories:

- **Developer (17).** JSON Formatter, Base64 / Hex, Hash Generator, UUID Generator, JWT Decoder, Timestamp Converter, Diff Checker, Regex Tester, Clean Links, Unicode Inspector, Lorem Ipsum, Password Generator, CSV ↔ JSON, Color Picker, Coordinate Picker, Plist Viewer, and Clipboard Inspector.
- **Text & Files (14).** Word Counter, Case Converter, QR Code, Batch Rename, Find Duplicates, Translate, Text to Speech, Transcribe, Summarize, Zip & Unzip (`7zz`), Convert Documents, File Metadata & Cleanup, Package Inspector, and Create Disk Image.
- **Images & PDF (19).** Convert Images, Strip EXIF, Remove Background, Blur Faces, Extract Text (OCR), Organize PDFs, Images ↔ PDF, Watermark, Compress Images, Crop PDF, PDF Password, Fill & Flatten Forms, Scan Document, Web Page to PDF, Compress PDF (`ghostscript`), Markdown to PDF, Word to PDF, PowerPoint to PDF, and Excel to PDF.
- **Mac Utilities (16).** Keep Awake, Battery Health, Network Speed Test, Disk Speed Test, Disks & Volumes, Quarantine Helper, Hidden Settings, Wi-Fi Password, Reset Permissions, Sleep & Wake Diagnostics, Ports & File Locks, Default Apps, App Inspector, Local Network & DNS, Launch Agents, and Quick Look Helper.
- **Media (20).** Record Screen, Record Audio, Trim Audio, Extract Frames, and 16 on-demand tools using `ffmpeg`, `ffprobe`, or `yt-dlp`: Compress Video, Convert Video, Resize Video, Crop & Rotate Video, Trim Video, Merge Videos, Mute Video, Replace Audio, Change Video Speed, Video to GIF, Burn In Subtitles, Media Info, Convert Audio, Extract Audio, Clean Up Audio, and Download Video.

### Finder quick access

In the installed `OpenToolbox.app`, open **Settings → Quick Access in Finder** to enable archive commands individually. All Finder actions start off and use **Zip & Unzip** (`7zz`):

- **Compress to ZIP** and **Compress to 7z** create a `.zip` or `.7z` archive from the selected files or folders.
- **Compress with Options…** opens Zip & Unzip so you can choose ZIP, 7z, or TAR format, set the archive name and compression level, add an optional password for ZIP or 7z, and pick the destination.
- **Extract Archives** extracts `.zip`, `.7z`, `.rar`, `.tar`, `.gz`, `.tgz`, `.bz2`, `.xz`, `.txz`, and `.iso` archives.

Enabled actions install standard Finder service workflows in `~/Library/Services/` and appear directly at the bottom of Finder's right-click menu or in the **Services** submenu without enabling Quick Actions in System Settings. Turning an action off moves its workflow to the Trash, and turning off **Zip & Unzip** removes any OpenToolbox Finder actions you enabled. If you move `OpenToolbox.app` to another folder, turn each enabled action off and back on so its workflow targets the new app location.

**Open archives on double-click** in the same section lets you separately choose the default app for `.zip`, `.7z`, `.rar`, and `.tar` files. OpenToolbox leaves your existing double-click associations unchanged unless you change them there.

**Compress to ZIP**, **Compress to 7z**, **Extract Archives**, and double-clicked archives run without opening an app window when all selected items are in one folder. OpenToolbox saves collision-safe results beside the originals, places extracted files inside a new folder, and shows the result in Finder. A run longer than about a second shows a temporary menu bar item where you can see the file name or item count and choose **Stop**. A window opens for **Compress with Options…**, files from different folders, a disabled **Zip & Unzip** tool, a missing `7zz` engine, or a failure such as an archive that needs a password. Selections from different folders save into your configured output folder.

**Exclude Mac metadata** in **Zip & Unzip → Compress** is off by default and shares its setting with Finder compression actions. Once you enable a Finder compression action, the same checkbox also appears in **Settings → Quick Access in Finder**. With this option on, creating a ZIP, 7z, or TAR archive recursively omits any file or folder named `.DS_Store` or `__MACOSX`, or starting with `._`. The filter matches by name only and leaves other hidden files, file contents, original files, and extraction unchanged.

### On-demand engines

Engines are shared across tools, verified by SHA-256, stored under `~/Library/Application Support/OpenToolbox/engines/`, and removable in one click from **Engine Manager**:

| Engine | Version | License |
| --- | --- | --- |
| FFmpeg & FFprobe | 9.1 | GPL-3.0-or-later |
| yt-dlp (standalone macOS binary) | 2026.12.12 | GPL-3.0-or-later |
| 7-Zip (`7zz`) | 26.06 | LGPL-2.1-or-later, BSD-2-Clause, BSD-3-Clause, with upstream's unRAR license restriction for RAR decoding |
| Ghostscript | 10.08.0 | AGPL-3.0-or-later |

## Privacy and network access

OpenToolbox collects no telemetry and never uploads your files. It connects to the network only when you start an online action:

- Installing on-demand engines in **Engine Manager** or when prompted by an engine-backed tool
- Downloading a URL in Download Video or loading a URL in Web Page to PDF
- Running Network Speed Test
- Viewing or searching the Apple Maps view in Coordinate Picker
- Clicking **Find Network Scanners** in Scan Document
- Clicking **Check Gatekeeper** in App Inspector
- Clicking **Scan Local Network** in Local Network & DNS
- Checking for or downloading updates (daily checks and automatic downloads are off by default)

On first use of a language, macOS may download an on-device language pack for Translate and (on macOS 26+) Transcribe.

## Known limitations

See [docs/KNOWN_LIMITATIONS.md](docs/KNOWN_LIMITATIONS.md) for signing, platform, Finder action, tool, and updater limitations.

## Build from source

Requires **macOS 15 or later** and **Xcode 26 or later** (Swift 6 toolchain and macOS 26 SDK).

```sh
swift build                       # build the core library and app
swift test                        # run unit tests
swift run OpenToolbox             # launch the app
scripts/package-app.sh <version>  # build an ad-hoc .app, .dmg, and .sha256 in .build/release-app/dist/
```

You can also open `Package.swift` in Xcode and run the `OpenToolbox` scheme. The codebase is organized into `Sources/OpenToolboxCore` (UI-free tools, catalog, and engine manager), `Sources/OpenToolboxApp` (SwiftUI shell and tool views), and `Tests/` (offline unit tests).

## Contributing

Issues and pull requests are welcome. Two rules apply to every contribution:

- **Clean room.** Build everything from scratch using public Apple frameworks, standard open-source tools, and original code, copy, and assets. Never download, inspect, decompile, or copy binaries, source code, icons, or UI text from other utility apps, including the inspiration apps below.
- **Separate free engines.** External CLI engines are downloaded on demand as separate binaries, never bundled, and must use free and open-source licenses (for example `7zz`, not standalone non-free `unrar`).

## Inspiration and credits

Inspired by native macOS utility suites such as [Toolbox for Mac](https://mactoolbox.app/) and [DevToys](https://devtoys.app/), built independently from scratch as a free, open-source alternative. On-demand engines remain the work of their respective authors under their own licenses.

## License

Licensed under the [GNU General Public License v3.0](LICENSE).
