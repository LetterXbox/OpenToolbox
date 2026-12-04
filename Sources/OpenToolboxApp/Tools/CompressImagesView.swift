import AppKit
import OpenToolboxCore
import SwiftUI

struct CompressImagesView: View {
    enum Target: Hashable { case keep, heic, jpeg }

    @Environment(AppModel.self) private var model
    let tool: ToolDescriptor
    @State private var files: [URL] = []
    @State private var target: Target = .keep
    @State private var quality = 0.7
    @State private var limitsSize = false
    @State private var longEdge = 2560
    @State private var metadata: ImageEditOptions.Metadata = .removeLocation
    @State private var isProcessing = false
    @State private var results: [FileResult] = []
    @State private var summaryText: String?

    private var options: ImageCompressionOptions {
        let target: ImageCompressionOptions.Target =
            switch self.target {
            case .keep: .keepFormat(fallback: .heic)
            case .heic: .convert(.heic)
            case .jpeg: .convert(.jpeg)
            }
        return ImageCompressionOptions(
            target: target, quality: quality, longEdge: limitsSize ? max(longEdge, 16) : nil, metadata: metadata)
    }

    var body: some View {
        ToolPage(tool: tool, scrollable: true) {
            FileDropList(files: $files, allowedTypes: [.image], prompt: L("Drop images here"))
            OptionsGroup {
                Picker(L("Format"), selection: $target) {
                    Text(L("Keep JPEG and HEIC, others to HEIC")).tag(Target.keep)
                    Text(verbatim: "HEIC").tag(Target.heic)
                    Text(verbatim: "JPEG").tag(Target.jpeg)
                }
                LabeledContent(L("Quality")) {
                    HStack {
                        Slider(value: $quality, in: 0.1...0.95)
                        Text(quality.formatted(.percent.precision(.fractionLength(0))))
                            .monospacedDigit()
                            .frame(width: 44, alignment: .trailing)
                    }
                }
                Toggle(L("Limit the longest edge"), isOn: $limitsSize)
                if limitsSize {
                    LabeledContent(L("Longest edge")) {
                        HStack(spacing: 6) {
                            TextField(L("Pixels"), value: $longEdge, format: .number)
                                .labelsHidden()
                                .frame(width: 90)
                            Text(verbatim: "px").foregroundStyle(.secondary)
                        }
                    }
                }
                MetadataPicker(selection: $metadata)
            }
            FileResultsView(results: results, summaryText: summaryText)
        } footer: {
            ToolActionBar(
                isWorking: isProcessing,
                buttonTitle: files.isEmpty
                    ? L("Compress Images")
                    : (files.count == 1 ? L("Compress 1 Image") : L("Compress \(files.count) Images")),
                disabled: files.isEmpty,
                onRun: run
            )
        }
        .reportsActivity(isProcessing)
    }

    private nonisolated static func byteText(_ bytes: Int64) -> String {
        bytes.formatted(.byteCount(style: .file))
    }

    private func run() {
        let files = self.files, options = self.options, output = model.outputDirectory, toolID = tool.id
        isProcessing = true
        results = []
        summaryText = nil
        Task {
            let outcome = await Task.detached(priority: .userInitiated) { () -> ([FileResult], Int64, Int64, Int) in
                var beforeTotal: Int64 = 0
                var afterTotal: Int64 = 0
                var savedCount = 0
                let items = files.map { url -> FileResult in
                    let accessing = url.startAccessingSecurityScopedResource()
                    defer { if accessing { url.stopAccessingSecurityScopedResource() } }
                    do {
                        let compressed = try ImageCompressor.compress(url, options: options, output: output, tool: toolID)
                        if let out = compressed.output {
                            beforeTotal += compressed.originalBytes
                            afterTotal += compressed.compressedBytes
                            savedCount += 1
                            let detail = L(
                                "\(Self.byteText(compressed.originalBytes)) → \(Self.byteText(compressed.compressedBytes)), \(compressed.savedFraction.formatted(.percent.precision(.fractionLength(0)))) smaller"
                            )
                            return FileResult(source: url, output: out, error: nil, detail: detail)
                        }
                        return FileResult(source: url, output: nil, error: nil, detail: L("already small, skipped"), isSkipped: true)
                    } catch {
                        return FileResult(source: url, output: nil, error: error.localizedDescription)
                    }
                }
                return (items, beforeTotal, afterTotal, savedCount)
            }.value
            results = outcome.0
            if outcome.3 > 0 {
                let countText = outcome.3 == 1 ? L("Saved 1 file") : L("Saved \(outcome.3) files")
                summaryText = L("\(countText): \(Self.byteText(outcome.1)) → \(Self.byteText(outcome.2))")
            }
            isProcessing = false
        }
    }
}
