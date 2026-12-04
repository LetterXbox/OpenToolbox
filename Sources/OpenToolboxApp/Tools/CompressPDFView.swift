import AppKit
import OpenToolboxCore
import SwiftUI

struct CompressPDFView: View {
    @Environment(AppModel.self) private var model
    let tool: ToolDescriptor

    @State private var files: [URL] = []
    @State private var preset: PDFCompressionPreset = .ebook
    @State private var isProcessing = false
    @State private var results: [FileResult] = []
    @State private var summaryText: String?
    @State private var task: Task<Void, Never>?

    var body: some View {
        ToolPage(tool: tool, scrollable: true) {
            FileDropList(files: $files, allowedTypes: [.pdf], prompt: L("Drop PDFs here"))
            OptionsGroup {
                Picker(L("Quality"), selection: $preset) {
                    Text(L("Smallest (72 dpi, screen)")).tag(PDFCompressionPreset.screen)
                    Text(L("Balanced (150 dpi, ebook)")).tag(PDFCompressionPreset.ebook)
                    Text(L("High quality (300 dpi, printer)")).tag(PDFCompressionPreset.printer)
                    Text(L("Maximum (300 dpi, prepress)")).tag(PDFCompressionPreset.prepress)
                }
            }
            FileResultsView(results: results, summaryText: summaryText)
        } footer: {
            ToolActionBar(
                isWorking: isProcessing,
                buttonTitle: files.isEmpty
                    ? L("Compress PDFs")
                    : (files.count == 1 ? L("Compress 1 PDF") : L("Compress \(files.count) PDFs")),
                disabled: files.isEmpty,
                onRun: run,
                onStop: { task?.cancel() }
            )
        }
        .onDisappear { task?.cancel() }
        .reportsActivity(isProcessing)
    }

    private static func byteText(_ bytes: Int64) -> String {
        bytes.formatted(.byteCount(style: .file))
    }

    private func run() {
        guard let gs = model.engines.executableURL(for: EngineCatalog.ghostscriptID) else { return }
        let files = self.files, preset = self.preset, output = model.outputDirectory, toolID = tool.id
        isProcessing = true
        results = []
        summaryText = nil
        task = Task {
            defer { isProcessing = false }
            var items: [FileResult] = []
            var beforeTotal: Int64 = 0
            var afterTotal: Int64 = 0
            var savedCount = 0
            for url in files {
                if Task.isCancelled { break }
                let accessing = url.startAccessingSecurityScopedResource()
                defer { if accessing { url.stopAccessingSecurityScopedResource() } }
                do {
                    let compressed = try await PDFCompressor.compress(
                        url,
                        preset: preset,
                        executable: gs,
                        output: output,
                        tool: toolID
                    )
                    if let out = compressed.output {
                        beforeTotal += compressed.originalBytes
                        afterTotal += compressed.compressedBytes
                        savedCount += 1
                        let detail = L(
                            "\(Self.byteText(compressed.originalBytes)) → \(Self.byteText(compressed.compressedBytes)), \(compressed.savedFraction.formatted(.percent.precision(.fractionLength(0)))) smaller"
                        )
                        items.append(FileResult(source: url, output: out, error: nil, detail: detail))
                    } else {
                        items.append(FileResult(source: url, output: nil, error: nil, detail: L("already small, skipped"), isSkipped: true))
                    }
                } catch is CancellationError {
                    break
                } catch {
                    items.append(FileResult(source: url, output: nil, error: error.localizedDescription))
                }
            }
            results = items
            if savedCount > 0 {
                let countText = savedCount == 1 ? L("Saved 1 file") : L("Saved \(savedCount) files")
                summaryText = L("\(countText): \(Self.byteText(beforeTotal)) → \(Self.byteText(afterTotal))")
            }
        }
    }
}
