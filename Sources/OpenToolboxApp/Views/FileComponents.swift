import AppKit
import CoreGraphics
import OpenToolboxCore
import SwiftUI
import UniformTypeIdentifiers

/// A CGImage that can cross into and out of background tasks. CGImage is immutable.
struct ImageBox: @unchecked Sendable {
    let cgImage: CGImage
}

/// Unified drop container for single-target and custom file drop zones.
struct DropZone<Content: View>: View {
    let isEmpty: Bool
    var isTargeted: Bool = false
    var minHeight: CGFloat = 104
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(isEmpty ? 16 : 12)
            .frame(maxWidth: .infinity, minHeight: isEmpty ? minHeight : nil)
            .background(
                isTargeted
                    ? Color.accentColor.opacity(0.10)
                    : (isEmpty
                        ? Color(nsColor: .controlBackgroundColor).opacity(0.4)
                        : Color(nsColor: .controlBackgroundColor).opacity(0.6)),
                in: RoundedRectangle(cornerRadius: UITokens.cornerRadius)
            )
            .overlay(
                RoundedRectangle(cornerRadius: UITokens.cornerRadius)
                    .strokeBorder(
                        style: StrokeStyle(lineWidth: 1, dash: isEmpty ? [5] : [])
                    )
                    .foregroundStyle(
                        isTargeted
                            ? Color.accentColor
                            : (isEmpty ? Color.secondary.opacity(0.35) : Color(nsColor: .separatorColor).opacity(0.65))
                    )
            )
    }
}

/// Drop zone plus a compact single-file row or removable multi-file list.
struct FileDropList: View {
    @Binding var files: [URL]
    let allowedTypes: [UTType]
    var allowsMultiple = true
    var prompt: String = L("Drop files here")
    var showsCount = false

    @State private var isImporterPresented = false
    @State private var isTargeted = false

    var body: some View {
        Group {
            if files.isEmpty {
                DropZone(isEmpty: true, isTargeted: isTargeted, minHeight: 120) {
                    VStack(spacing: 8) {
                        Image(systemName: "square.and.arrow.down.on.square")
                            .font(.title)
                            .foregroundStyle(.tertiary)
                        Text(prompt)
                            .foregroundStyle(.secondary)
                        Button(allowsMultiple ? L("Choose Files…") : L("Choose File…")) {
                            isImporterPresented = true
                        }
                    }
                }
            } else if !allowsMultiple, let file = files.first {
                DropZone(isEmpty: false, isTargeted: isTargeted) {
                    HStack(spacing: 10) {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: file.path))
                            .resizable()
                            .frame(width: 24, height: 24)
                        Text(file.lastPathComponent)
                            .fontWeight(.medium)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(file.path)
                        Spacer()
                        Button(L("Choose…")) { isImporterPresented = true }
                        Button {
                            files = []
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.borderless)
                        .help(L("Remove"))
                        .accessibilityLabel(L("Remove"))
                    }
                }
            } else {
                DropZone(isEmpty: false, isTargeted: isTargeted) {
                    VStack(alignment: .leading, spacing: 8) {
                        List {
                            ForEach(files, id: \.self) { url in
                                HStack(spacing: 8) {
                                    Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                                        .resizable()
                                        .frame(width: 18, height: 18)
                                    Text(url.lastPathComponent)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                        .help(url.path)
                                    Spacer()
                                    Button {
                                        files.removeAll { $0 == url }
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .foregroundStyle(.secondary)
                                    }
                                    .buttonStyle(.borderless)
                                    .help(L("Remove from list"))
                                    .accessibilityLabel(L("Remove from list"))
                                }
                            }
                            .onMove { source, destination in files.move(fromOffsets: source, toOffset: destination) }
                        }
                        .frame(minHeight: 96, maxHeight: 200)
                        .clipShape(RoundedRectangle(cornerRadius: 6))

                        HStack {
                            Button(L("Add…")) { isImporterPresented = true }
                            Button(L("Clear")) { files = [] }
                            Spacer()
                            if showsCount {
                                Text(files.count == 1 ? L("1 file") : L("\(files.count) files"))
                                    .font(.callout.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            add(urls)
            return true
        } isTargeted: { isTargeted = $0 }
        .fileImporter(
            isPresented: $isImporterPresented,
            allowedContentTypes: allowedTypes,
            allowsMultipleSelection: allowsMultiple
        ) { result in
            if case .success(let urls) = result { add(urls) }
        }
    }

    private func add(_ urls: [URL]) {
        let acceptsAnyItem = allowedTypes.contains(.item)
        let accepted = urls.filter { url in
            guard url.isFileURL else { return false }
            if acceptsAnyItem { return true }
            let type = (try? url.resourceValues(forKeys: [.contentTypeKey]).contentType)
                ?? UTType(filenameExtension: url.pathExtension)
            return allowedTypes.contains { type?.conforms(to: $0) ?? false }
        }
        if allowsMultiple {
            files.append(contentsOf: accepted.filter { !files.contains($0) })
        } else if let first = accepted.first {
            files = [first]
        }
    }
}

/// Outcome of processing one input file.
struct FileResult: Identifiable, Sendable {
    let id = UUID()
    let source: URL
    let output: URL?
    let detail: String?
    let isSkipped: Bool
    let error: String?

    init(
        source: URL,
        output: URL?,
        error: String?,
        detail: String? = nil,
        isSkipped: Bool = false
    ) {
        self.source = source
        self.output = output
        self.detail = detail
        self.isSkipped = isSkipped
        self.error = error
    }
}

/// Runs `work` for each file off the main actor, collecting outputs and errors.
func processFiles(
    _ files: [URL],
    work: @escaping @Sendable (URL) throws -> URL
) async -> [FileResult] {
    await Task.detached(priority: .userInitiated) {
        files.map { url in
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            do {
                return FileResult(source: url, output: try work(url), error: nil)
            } catch {
                return FileResult(source: url, output: nil, error: error.localizedDescription)
            }
        }
    }.value
}

/// Summary of a batch with Show in Finder and optional per-file detail lines.
struct FileResultsView: View {
    let results: [FileResult]
    var summaryText: String? = nil
    var showsFinderButton: Bool = true

    var body: some View {
        if !results.isEmpty {
            let outputs = results.compactMap(\.output)
            let failures = results.filter { $0.error != nil }
            let details = results.filter { $0.error == nil && $0.detail != nil }

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    if let summaryText {
                        StatusMessage(failures.isEmpty ? .success : .warning, text: summaryText)
                    } else if failures.isEmpty, outputs.count == results.count {
                        let savedText = outputs.count == 1
                            ? L("Saved 1 file")
                            : L("Saved \(outputs.count) files")
                        StatusMessage(.success, text: savedText)
                    } else if !outputs.isEmpty {
                        let partialText = results.count == 1
                            ? L("Saved \(outputs.count) of 1 file")
                            : L("Saved \(outputs.count) of \(results.count) files")
                        StatusMessage(.warning, text: partialText)
                    }
                    Spacer()
                    if showsFinderButton, !outputs.isEmpty {
                        Button(L("Show in Finder")) {
                            NSWorkspace.shared.activateFileViewerSelecting(outputs)
                        }
                    }
                }

                if !details.isEmpty || !failures.isEmpty {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(results) { result in
                                if let error = result.error {
                                    ErrorMessage(text: "\(result.source.lastPathComponent): \(error)")
                                } else if let detail = result.detail {
                                    Text("\(result.source.lastPathComponent): \(detail)")
                                        .font(.callout.monospacedDigit())
                                        .foregroundStyle(result.isSkipped ? .secondary : .primary)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 160)
                }
            }
            .surfaceCard(padding: 12)
        }
    }
}

/// Image preview over a checkerboard so transparency is visible.
struct ImagePreview: View {
    let image: CGImage

    var body: some View {
        Image(decorative: image, scale: 1)
            .resizable()
            .interpolation(.high)
            .aspectRatio(contentMode: .fit)
            .background(Checkerboard().clipped())
            .clipShape(RoundedRectangle(cornerRadius: UITokens.cornerRadius))
            .overlay(
                RoundedRectangle(cornerRadius: UITokens.cornerRadius)
                    .strokeBorder(Color(nsColor: .separatorColor).opacity(0.6))
            )
    }
}

struct Checkerboard: View {
    var body: some View {
        Canvas { context, size in
            let tile: CGFloat = 10
            for row in 0..<Int(size.height / tile + 1) {
                for column in 0..<Int(size.width / tile + 1) where (row + column).isMultiple(of: 2) {
                    context.fill(
                        Path(CGRect(x: CGFloat(column) * tile, y: CGFloat(row) * tile, width: tile, height: tile)),
                        with: .color(.gray.opacity(0.18)))
                }
            }
        }
    }
}

/// Writes an image to the tool's dated output folder and returns its URL.
func saveImage(
    _ box: ImageBox, named baseName: String, format: ImageFormat = .png, output: OutputDirectory, tool: ToolID
) throws -> URL {
    try output.writeNewFile(for: tool, preferredName: "\(baseName).\(format.fileExtension)") {
        try ImageProcessor.write(box.cgImage, to: $0, format: format)
    }
}
