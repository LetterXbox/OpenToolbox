import OpenToolboxCore
import SwiftUI
import UniformTypeIdentifiers

struct QuickLookHelperView: View {
    @Environment(AppModel.self) private var model
    let tool: ToolDescriptor

    @State private var files: [URL] = []
    @State private var thumbnailSize: QuickLookThumbnailSize = .large
    @State private var results: [FileResult] = []
    @State private var isWorking = false
    @State private var statusMessage: String?
    @State private var error: String?
    @State private var confirmResetCache = false

    var body: some View {
        ToolPage(tool: tool) {
            Pane(L("Finder preview cache")) {
                HStack(spacing: 10) {
                    Button(L("Reset Generators")) { runCacheAction(clearCache: false) }
                        .disabled(isWorking)
                    Button(L("Reset Thumbnail Cache…")) { confirmResetCache = true }
                        .disabled(isWorking)
                }
            }

            Pane(L("Render thumbnails")) {
                FileDropList(
                    files: $files,
                    allowedTypes: [.item],
                    allowsMultiple: true,
                    prompt: L("Drop files to render Quick Look thumbnails")
                )

                HStack {
                    Picker(L("Size"), selection: $thumbnailSize) {
                        ForEach(QuickLookThumbnailSize.allCases) { option in
                            Text(option.title).tag(option)
                        }
                    }
                    .fixedSize()
                    .disabled(isWorking)

                    Button(L("Render PNG Thumbnails")) { renderThumbnails() }
                        .buttonStyle(.borderedProminent)
                        .disabled(files.isEmpty || isWorking)

                    if isWorking {
                        ProgressView().controlSize(.small)
                    }
                }
            }

            if let statusMessage {
                Label(statusMessage, systemImage: "checkmark.circle").foregroundStyle(.green)
            }
            if let error {
                ErrorMessage(text: error)
            }
            FileResultsView(results: results)
        }
        .confirmationDialog(
            L("Reset Quick Look thumbnail cache?"),
            isPresented: $confirmResetCache,
            titleVisibility: .visible
        ) {
            Button(L("Reset Cache"), role: .destructive) { runCacheAction(clearCache: true) }
            Button(L("Cancel"), role: .cancel) {}
        } message: {
            Text(L("Finder will regenerate cached thumbnails as you browse."))
        }
        .reportsActivity(isWorking)
    }

    private func runCacheAction(clearCache: Bool) {
        guard !isWorking else { return }
        isWorking = true
        statusMessage = nil
        error = nil
        Task {
            defer { isWorking = false }
            do {
                if clearCache {
                    try await QuickLookHelper.resetThumbnailCache()
                    statusMessage = L("Quick Look thumbnail cache reset.")
                } else {
                    try await QuickLookHelper.resetGenerators()
                    statusMessage = L("Quick Look generators reloaded.")
                }
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func renderThumbnails() {
        guard !files.isEmpty, !isWorking else { return }
        let selectedFiles = files
        let size = thumbnailSize
        let output = model.outputDirectory
        isWorking = true
        statusMessage = nil
        error = nil
        results = []

        Task {
            defer { isWorking = false }
            var outcomes: [FileResult] = []
            for file in selectedFiles {
                let accessing = file.startAccessingSecurityScopedResource()
                defer { if accessing { file.stopAccessingSecurityScopedResource() } }
                do {
                    let saved = try await QuickLookHelper.renderThumbnail(for: file, size: size, output: output)
                    outcomes.append(FileResult(source: file, output: saved, error: nil))
                } catch {
                    outcomes.append(FileResult(source: file, output: nil, error: error.localizedDescription))
                }
            }
            results = outcomes
        }
    }
}
