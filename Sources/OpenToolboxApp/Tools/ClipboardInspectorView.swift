import CoreGraphics
import OpenToolboxCore
import SwiftUI

struct ClipboardInspectorView: View {
    let tool: ToolDescriptor

    private enum PreviewMode: String, CaseIterable, Identifiable {
        case text
        case hex

        var id: String { rawValue }
        var title: String {
            switch self {
            case .text: L("Text")
            case .hex: L("Hex")
            }
        }
    }

    @State private var snapshot = ClipboardSnapshot(changeCount: 0, itemCount: 0, entries: [], hasPlainText: false)
    @State private var selectedID: String?
    @State private var previewMode: PreviewMode = .text
    @State private var loadedPreview: ClipboardPayloadPreview?
    @State private var previewImage: CGImage?
    @State private var message: String?
    @State private var warning: String?

    private var selectedEntry: ClipboardTypeEntry? {
        snapshot.entries.first { $0.id == selectedID }
    }

    var body: some View {
        ToolPage(tool: tool) {
            HStack {
                Button(L("Refresh"), systemImage: "arrow.clockwise") { refresh() }
                Button(L("Strip Formatting")) { stripFormatting() }
                    .disabled(!snapshot.hasPlainText)
                Button(L("Clear Clipboard")) { clearClipboard() }
                    .disabled(snapshot.entries.isEmpty)
                Spacer()
                let typeCount = snapshot.entries.count == 1
                    ? L("1 type")
                    : L("\(snapshot.entries.count) types")
                Text("\(typeCount) · #\(String(snapshot.changeCount))")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            if let message {
                StatusMessage(.success, text: message)
            }
            if let warning {
                StatusMessage(.warning, text: warning)
            }

            if snapshot.entries.isEmpty {
                ContentUnavailableView(
                    L("Clipboard is empty"),
                    systemImage: "doc.on.clipboard"
                )
            } else {
                HSplitView {
                    List(snapshot.entries, selection: $selectedID) { entry in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.typeIdentifier)
                                .font(.callout.monospaced())
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Text(entry.displayName)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .tag(entry.id)
                    }
                    .frame(minWidth: 230, idealWidth: 280)

                    VStack(alignment: .leading, spacing: 10) {
                        if let entry = selectedEntry, let preview = loadedPreview {
                            Pane(entry.typeIdentifier, accessory: {
                                Text(ByteCountFormatter.string(
                                    fromByteCount: Int64(preview.byteCount), countStyle: .file
                                ))
                                .font(.callout.monospacedDigit())
                                .foregroundStyle(.secondary)
                                if preview.textPreview != nil && !entry.isImage {
                                    Picker(L("Format"), selection: $previewMode) {
                                        ForEach(PreviewMode.allCases) { mode in
                                            Text(mode.title).tag(mode)
                                        }
                                    }
                                    .pickerStyle(.segmented)
                                    .labelsHidden()
                                    .frame(width: 110)
                                }
                                if let text = preview.textPreview, previewMode == .text {
                                    CopyButton(text: text)
                                } else {
                                    CopyButton(text: preview.hexPreview)
                                }
                            }) {
                                if entry.isImage, let previewImage {
                                    ImagePreview(image: previewImage)
                                        .frame(maxWidth: .infinity, maxHeight: 320)
                                } else if previewMode == .text, let text = preview.textPreview {
                                    CodeOutput(text: text)
                                } else {
                                    CodeOutput(text: preview.hexPreview, placeholder: L("Empty payload"))
                                }
                                if preview.isTruncated {
                                    Text(L("Preview truncated for large payload (\(preview.byteCount.formatted()) bytes)."))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        } else {
                            ContentUnavailableView(
                                L("Select a representation"),
                                systemImage: "doc.text.magnifyingglass"
                            )
                        }
                    }
                    .padding(.leading, 12)
                    .frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            }
        }
        .onAppear { refresh() }
        .onChange(of: selectedID) { loadSelectedPreview() }
    }

    private func refresh(preservingWarning: String? = nil, preservingMessage: String? = nil) {
        message = preservingMessage
        warning = preservingWarning
        snapshot = ClipboardInspector.capture()
        if selectedID == nil || !snapshot.entries.contains(where: { $0.id == selectedID }) {
            selectedID = snapshot.entries.first?.id
        }
        loadSelectedPreview()
    }

    private func loadSelectedPreview() {
        guard let entry = selectedEntry else {
            loadedPreview = nil
            previewImage = nil
            return
        }
        switch ClipboardInspector.loadPreview(for: entry, expectedChangeCount: snapshot.changeCount) {
        case .loaded(let preview, let image):
            loadedPreview = preview
            previewImage = image
        case .clipboardChanged:
            loadedPreview = nil
            previewImage = nil
            refresh(preservingWarning: L("Clipboard changed in another app. Showing updated contents."))
        case .unavailable:
            loadedPreview = nil
            previewImage = nil
        }
    }

    private func stripFormatting() {
        switch ClipboardInspector.stripFormattingToPlainText(expectedChangeCount: snapshot.changeCount) {
        case .succeeded:
            refresh(preservingMessage: L("Replaced clipboard with plain text."))
        case .clipboardChanged:
            refresh(preservingWarning: L("Clipboard changed in another app. Review the updated contents and click again."))
        case .noPlainText:
            refresh(preservingWarning: L("The current clipboard item has no plain text representation."))
        }
    }

    private func clearClipboard() {
        switch ClipboardInspector.clear(expectedChangeCount: snapshot.changeCount) {
        case .succeeded:
            refresh(preservingMessage: L("Cleared clipboard."))
        case .clipboardChanged:
            refresh(preservingWarning: L("Clipboard changed in another app. Review the updated contents and click again."))
        case .noPlainText:
            break
        }
    }
}
