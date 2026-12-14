import Foundation

/// The single source of truth for every tool OpenToolbox knows about.
public enum ToolCatalog {
    public static let all: [ToolDescriptor] = developer + textAndFiles + imagesAndPDF + macUtilities + media

    public static func tool(_ id: ToolID) -> ToolDescriptor? {
        all.first { $0.id == id }
    }

    public static func tools(in category: ToolCategory, from tools: [ToolDescriptor] = all) -> [ToolDescriptor] {
        tools.filter { $0.category == category }
    }

    /// Engines needed by the given tools, deduplicated and in first-seen order.
    /// Several tools sharing one engine install it only once.
    public static func engines(requiredBy tools: [ToolDescriptor]) -> [EngineID] {
        var seen = Set<EngineID>()
        var result: [EngineID] = []
        for engine in tools.flatMap(\.requiredEngines) where seen.insert(engine).inserted {
            result.append(engine)
        }
        return result
    }

    /// Tools that depend on an engine.
    public static func tools(requiring engine: EngineID, from tools: [ToolDescriptor] = all) -> [ToolDescriptor] {
        tools.filter { $0.requiredEngines.contains(engine) }
    }

    // MARK: - Developer

    static let developer: [ToolDescriptor] = [
        ToolDescriptor(
            id: "dev.json-formatter", category: .developer,
            title: "JSON Formatter", summary: "Format, minify, and validate JSON.",
            symbolName: "curlybraces", keywords: ["json", "pretty", "minify", "validate", "beautify"]),
        ToolDescriptor(
            id: "dev.base64-hex", category: .developer,
            title: "Base64 / Hex", summary: "Encode and decode Base64, Base64URL, and hexadecimal.",
            symbolName: "number", keywords: ["base64", "hex", "encode", "decode", "base64url"]),
        ToolDescriptor(
            id: "dev.hash", category: .developer,
            title: "Hash Generator", summary: "Compute MD5, SHA-1, and SHA-2 digests of text or files.",
            symbolName: "number.square", keywords: ["md5", "sha1", "sha256", "sha512", "checksum", "digest"]),
        ToolDescriptor(
            id: "dev.uuid", category: .developer,
            title: "UUID Generator", summary: "Generate and inspect UUID v4 and v7 identifiers.",
            symbolName: "tag", keywords: ["uuid", "guid", "v4", "v7", "identifier"]),
        ToolDescriptor(
            id: "dev.jwt", category: .developer,
            title: "JWT Decoder", summary: "Decode JSON Web Token headers and claims.",
            symbolName: "key.horizontal", keywords: ["jwt", "token", "jws", "claims", "bearer"]),
        ToolDescriptor(
            id: "dev.timestamp", category: .developer,
            title: "Timestamp Converter", summary: "Convert Unix timestamps and ISO 8601 dates.",
            symbolName: "clock", keywords: ["unix", "epoch", "date", "time", "iso8601"]),
        ToolDescriptor(
            id: "dev.diff", category: .developer,
            title: "Diff Checker", summary: "Compare two texts line by line.",
            symbolName: "arrow.left.arrow.right", keywords: ["diff", "compare"]),
        ToolDescriptor(
            id: "dev.regex", category: .developer,
            title: "Regex Tester", summary: "Test regular expressions against sample text.",
            symbolName: "asterisk", keywords: ["regex", "regexp", "pattern", "match"]),
        ToolDescriptor(
            id: "dev.clean-links", category: .developer,
            title: "Clean Links", summary: "Strip tracking parameters from URLs.",
            symbolName: "link", keywords: ["url", "utm", "tracking", "link"]),
        ToolDescriptor(
            id: "dev.unicode", category: .developer,
            title: "Unicode Inspector", summary: "Inspect code points, names, and encodings of characters.",
            symbolName: "character", keywords: ["unicode", "utf8", "codepoint", "emoji"]),
        ToolDescriptor(
            id: "dev.lorem", category: .developer,
            title: "Lorem Ipsum", summary: "Generate placeholder text.",
            symbolName: "text.alignleft", keywords: ["lorem", "placeholder", "dummy"]),
        ToolDescriptor(
            id: "dev.password", category: .developer,
            title: "Password Generator", summary: "Generate strong random passwords.",
            symbolName: "lock.shield", keywords: ["password", "passphrase", "random"]),
        ToolDescriptor(
            id: "dev.csv-json", category: .developer,
            title: "CSV ↔ JSON", summary: "Convert between CSV and JSON.",
            symbolName: "tablecells", keywords: ["csv", "json", "table", "convert"]),
        ToolDescriptor(
            id: "dev.color-picker", category: .developer,
            title: "Color Picker", summary: "Pick a color anywhere on screen and copy it as hex, RGB, or HSL.",
            symbolName: "eyedropper", keywords: ["color", "colour", "picker", "eyedropper", "hex", "rgb", "hsl"]),
        ToolDescriptor(
            id: "dev.coordinates", category: .developer,
            title: "Coordinate Picker", summary: "Find a place on a map and copy its latitude and longitude.",
            symbolName: "mappin.and.ellipse", keywords: ["coordinates", "latitude", "longitude", "gps", "map", "location", "geo"]),
        ToolDescriptor(
            id: "dev.plist", category: .developer,
            title: "Plist Viewer", summary: "Inspect, validate, and convert Binary, XML, and JSON property lists.",
            symbolName: "doc.badge.gearshape", keywords: ["plist", "bplist", "plutil", "xml", "json", "property list"]),
        ToolDescriptor(
            id: "dev.clipboard", category: .developer,
            title: "Clipboard Inspector", summary: "Inspect raw clipboard UTI types and strip formatting to plain text.",
            symbolName: "doc.on.clipboard", keywords: ["clipboard", "pasteboard", "uti", "plain text", "strip formatting", "pbpaste"]),
    ]

    // MARK: - Text & Files

    static let textAndFiles: [ToolDescriptor] = [
        ToolDescriptor(
            id: "text.word-counter", category: .textAndFiles,
            title: "Word Counter", summary: "Count words, characters, sentences, and lines.",
            symbolName: "textformat.123", keywords: ["count", "words", "characters"]),
        ToolDescriptor(
            id: "text.case-converter", category: .textAndFiles,
            title: "Case Converter", summary: "Convert text between camelCase, snake_case, Title Case, and more.",
            symbolName: "textformat", keywords: ["case", "camel", "snake", "kebab", "upper", "lower"]),
        ToolDescriptor(
            id: "text.qr-code", category: .textAndFiles,
            title: "QR Code", summary: "Generate and read QR codes.",
            symbolName: "qrcode", keywords: ["qr", "barcode", "scan"]),
        ToolDescriptor(
            id: "files.batch-rename", category: .textAndFiles,
            title: "Batch Rename", summary: "Rename many files with patterns and previews.",
            symbolName: "pencil.line", keywords: ["rename", "files", "batch"]),
        ToolDescriptor(
            id: "files.duplicates", category: .textAndFiles,
            title: "Find Duplicates", summary: "Find duplicate files by content.",
            symbolName: "doc.on.doc", keywords: ["duplicate", "dedupe", "files"]),
        ToolDescriptor(
            id: "text.translate", category: .textAndFiles,
            title: "Translate", summary: "Translate text on-device with Apple Translation.",
            symbolName: "translate", keywords: ["translate", "translation", "language"]),
        ToolDescriptor(
            id: "text.speech", category: .textAndFiles,
            title: "Text to Speech", summary: "Read text aloud or save it as an audio file.",
            symbolName: "speaker.wave.2", keywords: ["speech", "speak", "voice", "tts", "read aloud", "audio"]),
        ToolDescriptor(
            id: "text.transcribe", category: .textAndFiles,
            title: "Transcribe", summary: "Turn speech in audio and video files into text, on-device.",
            symbolName: "waveform", keywords: ["transcribe", "transcript", "speech", "subtitles", "srt", "dictation"]),
        ToolDescriptor(
            id: "text.summarize", category: .textAndFiles,
            title: "Summarize", summary: "Summarize text and documents on-device with Apple Intelligence.",
            symbolName: "sparkles", keywords: ["summarize", "summary", "tldr", "ai", "apple intelligence"]),
        ToolDescriptor(
            id: "files.archive", category: .textAndFiles,
            title: "Zip & Unzip", summary: "Create ZIP, 7z, and TAR archives. Extract these and RAR archives.",
            symbolName: "archivebox", keywords: ["zip", "unzip", "7z", "rar", "tar", "archive", "extract", "compress"],
            requiredEngines: [EngineCatalog.sevenZipID]),
        ToolDescriptor(
            id: "docs.convert", category: .textAndFiles,
            title: "Convert Documents", summary: "Convert DOCX, DOC, RTF, HTML, ODT, TXT, and Markdown files, or export them to PDF.",
            symbolName: "doc.on.doc.fill", keywords: ["document", "convert", "docx", "rtf", "html", "odt", "txt", "markdown", "pdf"]),
        ToolDescriptor(
            id: "files.metadata", category: .textAndFiles,
            title: "File Metadata & Cleanup", summary: "Inspect extended attributes, BSD flags, Spotlight metadata, and clean USB folders.",
            symbolName: "tag.square", keywords: ["xattr", "mdls", "chflags", "dot_clean", "ds_store", "wherefroms", "metadata", "hidden", "usb"]),
        ToolDescriptor(
            id: "files.pkg-inspector", category: .textAndFiles,
            title: "Package Inspector", summary: "Preview files inside .pkg installers and browse installed package receipts.",
            symbolName: "shippingbox", keywords: ["pkg", "pkgutil", "lsbom", "installer", "receipts", "bom", "payload"]),
        ToolDescriptor(
            id: "files.disk-image", category: .textAndFiles,
            title: "Create Disk Image", summary: "Package a folder into a compressed or AES-256 encrypted .dmg disk image.",
            symbolName: "opticaldiscdrive", keywords: ["dmg", "disk image", "hdiutil", "encrypt", "aes", "archive"]),
    ]

    // MARK: - Images & PDF

    static let imagesAndPDF: [ToolDescriptor] = [
        ToolDescriptor(
            id: "image.convert", category: .imagesAndPDF,
            title: "Convert Images", summary: "Convert, resize, and rotate images.",
            symbolName: "photo", keywords: ["image", "resize", "rotate", "heic", "png", "jpeg", "webp"]),
        ToolDescriptor(
            id: "image.strip-metadata", category: .imagesAndPDF,
            title: "Strip EXIF", summary: "Remove location and camera metadata from images.",
            symbolName: "eye.slash", keywords: ["exif", "metadata", "gps", "privacy"]),
        ToolDescriptor(
            id: "image.remove-background", category: .imagesAndPDF,
            title: "Remove Background", summary: "Lift subjects from photos on-device.",
            symbolName: "person.crop.rectangle", keywords: ["background", "cutout", "subject"]),
        ToolDescriptor(
            id: "image.blur-faces", category: .imagesAndPDF,
            title: "Blur Faces", summary: "Detect and blur faces on-device.",
            symbolName: "face.dashed", keywords: ["blur", "faces", "privacy", "anonymize"]),
        ToolDescriptor(
            id: "image.ocr", category: .imagesAndPDF,
            title: "Extract Text (OCR)", summary: "Recognize text in images and PDFs on-device.",
            symbolName: "text.viewfinder", keywords: ["ocr", "text", "recognize", "scan"]),
        ToolDescriptor(
            id: "pdf.organize", category: .imagesAndPDF,
            title: "Organize PDFs", summary: "Merge, split, extract, delete, and rotate PDF pages.",
            symbolName: "doc.richtext", keywords: ["pdf", "merge", "split", "pages", "delete", "remove", "rotate"]),
        ToolDescriptor(
            id: "pdf.images", category: .imagesAndPDF,
            title: "Images ↔ PDF", summary: "Combine images into a PDF or export pages as images.",
            symbolName: "doc.badge.plus", keywords: ["pdf", "images", "export", "combine"]),
        ToolDescriptor(
            id: "image.watermark", category: .imagesAndPDF,
            title: "Watermark", summary: "Add a text or image watermark to images and PDFs.",
            symbolName: "signature", keywords: ["watermark", "stamp", "logo", "copyright", "draft", "pdf"]),
        ToolDescriptor(
            id: "image.compress", category: .imagesAndPDF,
            title: "Compress Images", summary: "Make images smaller by lowering quality or size.",
            symbolName: "arrow.down.right.and.arrow.up.left", keywords: ["compress", "shrink", "smaller", "optimize", "jpeg", "heic", "size"]),
        ToolDescriptor(
            id: "pdf.crop", category: .imagesAndPDF,
            title: "Crop PDF", summary: "Trim the margins of PDF pages.",
            symbolName: "crop", keywords: ["pdf", "crop", "margins", "trim"]),
        ToolDescriptor(
            id: "pdf.password", category: .imagesAndPDF,
            title: "PDF Password", summary: "Add a password to a PDF or remove one.",
            symbolName: "lock.doc", keywords: ["pdf", "password", "encrypt", "decrypt", "unlock", "protect"]),
        ToolDescriptor(
            id: "pdf.forms", category: .imagesAndPDF,
            title: "Fill & Flatten Forms", summary: "Fill in PDF forms and flatten them into the page.",
            symbolName: "rectangle.and.pencil.and.ellipsis", keywords: ["pdf", "form", "fill", "flatten", "fields"]),
        ToolDescriptor(
            id: "pdf.scan", category: .imagesAndPDF,
            title: "Scan Document", summary: "Scan pages from a scanner or an iPhone into a PDF.",
            symbolName: "doc.viewfinder", keywords: ["scan", "scanner", "document", "iphone", "continuity camera", "pdf"]),
        ToolDescriptor(
            id: "pdf.web", category: .imagesAndPDF,
            title: "Web Page to PDF", summary: "Save a web page as a PDF.",
            symbolName: "globe", keywords: ["web", "webpage", "url", "html", "pdf", "save"]),
        ToolDescriptor(
            id: "pdf.compress", category: .imagesAndPDF,
            title: "Compress PDF", summary: "Shrink PDF file sizes by optimizing streams and downsampling images.",
            symbolName: "arrow.down.doc", keywords: ["pdf", "compress", "shrink", "smaller", "optimize", "ghostscript"],
            requiredEngines: [EngineCatalog.ghostscriptID]),
        ToolDescriptor(
            id: "pdf.markdown", category: .imagesAndPDF,
            title: "Markdown to PDF", summary: "Turn Markdown files or text into clean, formatted PDFs.",
            symbolName: "doc.plaintext", keywords: ["markdown", "md", "pdf", "convert", "export"]),
        ToolDescriptor(
            id: "pdf.word", category: .imagesAndPDF,
            title: "Word to PDF", summary: "Convert Word documents (.docx, .doc, .odt, .rtf) to PDF.",
            symbolName: "doc.text", keywords: ["word", "docx", "doc", "odt", "rtf", "pdf", "office"]),
        ToolDescriptor(
            id: "pdf.powerpoint", category: .imagesAndPDF,
            title: "PowerPoint to PDF", summary: "Convert PowerPoint presentations (.pptx, .ppt) to PDF.",
            symbolName: "rectangle.on.rectangle", keywords: ["powerpoint", "pptx", "ppt", "slides", "presentation", "pdf", "office"]),
        ToolDescriptor(
            id: "pdf.excel", category: .imagesAndPDF,
            title: "Excel to PDF", summary: "Convert Excel spreadsheets (.xlsx, .xls) to PDF.",
            symbolName: "tablecells.fill", keywords: ["excel", "xlsx", "xls", "spreadsheet", "sheet", "pdf", "office"]),
    ]

    // MARK: - Mac Utilities

    static let macUtilities: [ToolDescriptor] = [
        ToolDescriptor(
            id: "mac.keep-awake", category: .macUtilities,
            title: "Keep Awake", summary: "Prevent your Mac from sleeping for a while.",
            symbolName: "cup.and.saucer", keywords: ["caffeinate", "sleep", "awake"]),
        ToolDescriptor(
            id: "mac.battery", category: .macUtilities,
            title: "Battery Health", summary: "Show battery cycle count, capacity, and condition.",
            symbolName: "battery.75percent", keywords: ["battery", "cycles", "health"]),
        ToolDescriptor(
            id: "mac.network-speed", category: .macUtilities,
            title: "Network Speed Test", summary: "Measure network quality with Apple's networkQuality.",
            symbolName: "speedometer", keywords: ["speed", "network", "internet", "bandwidth"]),
        ToolDescriptor(
            id: "mac.disk-speed", category: .macUtilities,
            title: "Disk Speed Test", summary: "Measure a drive's sequential write and read speed.",
            symbolName: "internaldrive", keywords: ["disk", "drive", "ssd", "speed", "benchmark", "read", "write"]),
        ToolDescriptor(
            id: "mac.eject", category: .macUtilities,
            title: "Disks & Volumes", summary: "Eject, unmount, and remount external and disk-image volumes.",
            symbolName: "eject", keywords: ["eject", "eject all", "unmount", "mount", "remount", "disk", "volume", "drive"]),
        ToolDescriptor(
            id: "mac.quarantine", category: .macUtilities,
            title: "Quarantine Helper", summary: "Inspect and clear the quarantine flag on downloaded files.",
            symbolName: "checkmark.shield", keywords: ["xattr", "quarantine", "gatekeeper"]),
        ToolDescriptor(
            id: "mac.hidden-settings", category: .macUtilities,
            title: "Hidden Settings", summary: "Toggle documented hidden macOS preferences.",
            symbolName: "gearshape.2", keywords: ["defaults", "hidden", "preferences", "tweaks"]),
        ToolDescriptor(
            id: "mac.wifi", category: .macUtilities,
            title: "Wi-Fi Password", summary: "Show a saved Wi-Fi password and share it as a QR code.",
            symbolName: "wifi", keywords: ["wifi", "wi-fi", "password", "network", "qr", "share"]),
        ToolDescriptor(
            id: "mac.permissions", category: .macUtilities,
            title: "Reset Permissions", summary: "Reset the privacy permissions an app has been given or denied.",
            symbolName: "hand.raised", keywords: ["permissions", "privacy", "tcc", "tccutil", "camera", "microphone", "screen recording", "reset"]),
        ToolDescriptor(
            id: "mac.power-diagnostics", category: .macUtilities,
            title: "Sleep & Wake Diagnostics", summary: "See what is preventing sleep and inspect recent wake history.",
            symbolName: "moon.zzz", keywords: ["sleep", "wake", "darkwake", "pmset", "assertions", "power", "battery", "drain"]),
        ToolDescriptor(
            id: "mac.ports-locks", category: .macUtilities,
            title: "Ports & File Locks", summary: "Find listening network ports and processes holding files or volumes open.",
            symbolName: "network", keywords: ["ports", "lsof", "tcp", "udp", "listen", "lock", "in use", "eject", "process", "pid"]),
        ToolDescriptor(
            id: "mac.default-apps", category: .macUtilities,
            title: "Default Apps", summary: "View and change default applications for file types and URL schemes.",
            symbolName: "app.badge.checkmark", keywords: ["default", "apps", "file association", "handler", "uti", "extension", "url", "scheme", "browser", "mailto"]),
        ToolDescriptor(
            id: "mac.app-inspector", category: .macUtilities,
            title: "App Inspector", summary: "Inspect app architectures, code signatures, Gatekeeper status, and entitlements.",
            symbolName: "checkmark.seal", keywords: ["codesign", "spctl", "lipo", "notarization", "signature", "entitlements", "universal", "arm64", "intel", "gatekeeper"]),
        ToolDescriptor(
            id: "mac.local-network", category: .macUtilities,
            title: "Local Network & DNS", summary: "Inspect DNS resolvers, system proxies, and discover Bonjour services on your LAN.",
            symbolName: "bonjour", keywords: ["bonjour", "mdns", "dns", "scutil", "proxy", "local", "lan", "network"]),
        ToolDescriptor(
            id: "mac.launch-agents", category: .macUtilities,
            title: "Launch Agents", summary: "Inspect background launch agents and daemons, and toggle user-domain agents.",
            symbolName: "gearshape.arrow.trianglehead.2.clockwise.rotate.90", keywords: ["launchctl", "launchagents", "launchdaemons", "login items", "background", "startup", "plist"]),
        ToolDescriptor(
            id: "mac.quicklook", category: .macUtilities,
            title: "Quick Look Helper", summary: "Reset Finder preview caches and render Quick Look thumbnails as PNGs.",
            symbolName: "eye", keywords: ["qlmanage", "quicklook", "thumbnail", "preview", "finder", "cache", "reset"]),
    ]

    // MARK: - Media

    static let media: [ToolDescriptor] = [
        ToolDescriptor(
            id: "media.record-screen", category: .media,
            title: "Record Screen", summary: "Record the whole screen, a window, or an app.",
            symbolName: "record.circle", keywords: ["record", "screen", "recording", "capture", "video"]),
        ToolDescriptor(
            id: "media.record-audio", category: .media,
            title: "Record Audio", summary: "Record sound from a microphone.",
            symbolName: "mic", keywords: ["record", "audio", "microphone", "voice", "memo"]),
        ToolDescriptor(
            id: "media.trim-audio", category: .media,
            title: "Trim Audio", summary: "Cut the start and end off an audio file.",
            symbolName: "scissors", keywords: ["trim", "cut", "audio", "clip"]),
        ToolDescriptor(
            id: "media.frames", category: .media,
            title: "Extract Frames", summary: "Save frames from a video as images.",
            symbolName: "photo.stack", keywords: ["frames", "video", "stills", "thumbnails", "images"]),
        ToolDescriptor(
            id: "media.compress-video", category: .media,
            title: "Compress Video", summary: "Reduce video file size with H.264 or HEVC.",
            symbolName: "arrow.down.right.and.arrow.up.left",
            keywords: ["video", "compress", "shrink", "smaller", "h264", "hevc", "mp4"],
            requiredEngines: [EngineCatalog.ffmpegID, EngineCatalog.ffprobeID]),
        ToolDescriptor(
            id: "media.convert", category: .media,
            title: "Convert Video", summary: "Convert videos between MP4, MOV, MKV, WebM, AVI, and M4V.",
            symbolName: "film",
            keywords: ["video", "convert", "mp4", "mov", "mkv", "webm", "avi"],
            requiredEngines: [EngineCatalog.ffmpegID, EngineCatalog.ffprobeID]),
        ToolDescriptor(
            id: "media.resize-video", category: .media,
            title: "Resize Video", summary: "Scale videos to 4K, 1080p, 720p, 480p, or custom dimensions.",
            symbolName: "arrow.up.left.and.arrow.down.right",
            keywords: ["video", "resize", "scale", "resolution", "1080p", "720p", "4k"],
            requiredEngines: [EngineCatalog.ffmpegID, EngineCatalog.ffprobeID]),
        ToolDescriptor(
            id: "media.crop-rotate-video", category: .media,
            title: "Crop & Rotate Video", summary: "Crop aspect ratio, rotate, or flip videos.",
            symbolName: "crop.rotate",
            keywords: ["video", "crop", "rotate", "flip", "aspect", "vertical", "square"],
            requiredEngines: [EngineCatalog.ffmpegID, EngineCatalog.ffprobeID]),
        ToolDescriptor(
            id: "media.trim-video", category: .media,
            title: "Trim Video", summary: "Cut a start and end range from a video.",
            symbolName: "scissors",
            keywords: ["video", "trim", "cut", "clip", "split"],
            requiredEngines: [EngineCatalog.ffmpegID, EngineCatalog.ffprobeID]),
        ToolDescriptor(
            id: "media.merge-videos", category: .media,
            title: "Merge Videos", summary: "Join multiple videos into one file.",
            symbolName: "rectangle.stack.badge.plus",
            keywords: ["video", "merge", "join", "concat", "combine"],
            requiredEngines: [EngineCatalog.ffmpegID, EngineCatalog.ffprobeID]),
        ToolDescriptor(
            id: "media.mute-video", category: .media,
            title: "Mute Video", summary: "Remove the audio track from a video without re-encoding.",
            symbolName: "speaker.slash",
            keywords: ["video", "mute", "silent", "remove audio", "strip audio"],
            requiredEngines: [EngineCatalog.ffmpegID]),
        ToolDescriptor(
            id: "media.replace-audio", category: .media,
            title: "Replace Audio", summary: "Swap or add an audio track onto a video.",
            symbolName: "waveform.badge.plus",
            keywords: ["video", "audio", "replace", "mux", "soundtrack", "dub"],
            requiredEngines: [EngineCatalog.ffmpegID, EngineCatalog.ffprobeID]),
        ToolDescriptor(
            id: "media.change-speed", category: .media,
            title: "Change Video Speed", summary: "Speed up or slow down video and audio playback.",
            symbolName: "gauge.with.dots.needle.67percent",
            keywords: ["video", "speed", "slow motion", "timelapse", "fast", "playback"],
            requiredEngines: [EngineCatalog.ffmpegID, EngineCatalog.ffprobeID]),
        ToolDescriptor(
            id: "media.video-to-gif", category: .media,
            title: "Video to GIF", summary: "Turn a video clip into a high-quality animated GIF.",
            symbolName: "sparkles.tv",
            keywords: ["video", "gif", "animated", "loop", "clip"],
            requiredEngines: [EngineCatalog.ffmpegID, EngineCatalog.ffprobeID]),
        ToolDescriptor(
            id: "media.burn-subtitles", category: .media,
            title: "Burn In Subtitles", summary: "Hardcode SRT, ASS, or WebVTT subtitles onto a video.",
            symbolName: "captions.bubble",
            keywords: ["video", "subtitles", "captions", "srt", "ass", "vtt", "burn", "hardcode"],
            requiredEngines: [EngineCatalog.ffmpegID, EngineCatalog.ffprobeID]),
        ToolDescriptor(
            id: "media.info", category: .media,
            title: "Media Info", summary: "Inspect codecs, resolution, bitrate, streams, and metadata.",
            symbolName: "info.circle",
            keywords: ["media", "info", "metadata", "ffprobe", "codec", "bitrate", "streams"],
            requiredEngines: [EngineCatalog.ffprobeID]),
        ToolDescriptor(
            id: "media.convert-audio", category: .media,
            title: "Convert Audio", summary: "Convert audio between M4A, MP3, WAV, FLAC, OGG, Opus, and AIFF.",
            symbolName: "music.note",
            keywords: ["audio", "convert", "mp3", "m4a", "wav", "flac", "opus", "ogg", "aiff"],
            requiredEngines: [EngineCatalog.ffmpegID, EngineCatalog.ffprobeID]),
        ToolDescriptor(
            id: "media.extract-audio", category: .media,
            title: "Extract Audio", summary: "Save the audio track from a video file.",
            symbolName: "waveform.path.ecg",
            keywords: ["audio", "extract", "video", "mp3", "m4a", "wav", "flac"],
            requiredEngines: [EngineCatalog.ffmpegID, EngineCatalog.ffprobeID]),
        ToolDescriptor(
            id: "media.clean-audio", category: .media,
            title: "Clean Up Audio", summary: "Reduce background noise, remove rumble, and normalize loudness.",
            symbolName: "wand.and.stars",
            keywords: ["audio", "clean", "denoise", "noise", "normalize", "loudness", "voice"],
            requiredEngines: [EngineCatalog.ffmpegID, EngineCatalog.ffprobeID]),
        ToolDescriptor(
            id: "media.download", category: .media,
            title: "Download Video", summary: "Download video or audio from supported websites.",
            symbolName: "arrow.down.circle",
            keywords: ["download", "video", "audio", "youtube", "url", "yt-dlp"],
            requiredEngines: [EngineCatalog.ytDlpID, EngineCatalog.ffmpegID]),
    ]
}
