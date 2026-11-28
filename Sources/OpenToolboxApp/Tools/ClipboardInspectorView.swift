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

    @State private var snapshot = ClipboardSnapshot(changeCount: 0, itemCount: 0, representations: [], plainText: nil)
    @State private var selectedID: String?
    @State private var previewMode: PreviewMode = .text
    @State private var previewImage: CGImage?
    @State private var message: String?

    private var selectedRepresentation: ClipboardRepresentation? {
        snapshot.representations.first { $0.id == selectedID }
    }

    var body: some View {
        ToolPage(tool: tool) {
            HStack {
                Button(L("Refresh"), systemImage: "arrow.clockwise") { refresh() }
                Button(L("Strip Formatting")) { stripFormatting() }
                    .disabled(snapshot.plainText == nil)
                Button(L("Clear Clipboard")) { clearClipboard() }
                    .disabled(snapshot.representations.isEmpty)
                Spacer()
                Badge(
                    text: L("\(snapshot.representations.count) types · #\(snapshot.changeCount)"),
                    tint: .secondary
                )
            }

            if let message {
                Label(message, systemImage: "checkmark.circle").foregroundStyle(.green)
            }

            if snapshot.representations.isEmpty {
                ContentUnavailableView(
                    L("Clipboard is empty"),
                    systemImage: "doc.on.clipboard"
                )
            } else {
                HSplitView {
                    List(snapshot.representations, selection: $selectedID) { rep in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(rep.typeIdentifier)
                                .font(.callout.monospaced())
                                .lineLimit(1)
                                .truncationMode(.middle)
                            HStack {
                                Text(rep.displayName)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Text(ByteCountFormatter.string(fromByteCount: Int64(rep.byteCount), countStyle: .file))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .tag(rep.id)
                    }
                    .frame(minWidth: 230, idealWidth: 280)

                    VStack(alignment: .leading, spacing: 10) {
                        if let rep = selectedRepresentation {
                            Pane(rep.typeIdentifier, accessory: {
                                if rep.textPreview != nil && !rep.isImage {
                                    Picker(L("Format"), selection: $previewMode) {
                                        ForEach(PreviewMode.allCases) { mode in
                                            Text(mode.title).tag(mode)
                                        }
                                    }
                                    .pickerStyle(.segmented)
                                    .labelsHidden()
                                    .frame(width: 110)
                                }
                                if let text = rep.textPreview, previewMode == .text {
                                    CopyButton(text: text)
                                } else {
                                    CopyButton(text: rep.hexPreview)
                                }
                            }) {
                                if rep.isImage, let previewImage {
                                    ImagePreview(image: previewImage)
                                        .frame(maxWidth: .infinity, maxHeight: 320)
                                } else if previewMode == .text, let text = rep.textPreview {
                                    CodeOutput(text: text)
                                } else {
                                    CodeOutput(text: rep.hexPreview, placeholder: L("Empty payload"))
                                }
                                if rep.isTruncated {
                                    Text(L("Preview truncated for large payload (\(rep.byteCount.formatted()) bytes)."))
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
        .onChange(of: selectedID) { loadImageForSelection() }
    }

    private func refresh() {
        message = nil
        snapshot = ClipboardInspector.capture()
        if selectedID == nil || !snapshot.representations.contains(where: { $0.id == selectedID }) {
            selectedID = snapshot.representations.first?.id
        }
        loadImageForSelection()
    }

    private func loadImageForSelection() {
        guard let rep = selectedRepresentation, rep.isImage else {
            previewImage = nil
            return
        }
        previewImage = ClipboardInspector.image(for: rep)
    }

    private func stripFormatting() {
        if ClipboardInspector.stripFormattingToPlainText() {
            refresh()
            message = L("Replaced clipboard with plain text.")
        }
    }

    private func clearClipboard() {
        ClipboardInspector.clear()
        refresh()
        message = L("Cleared clipboard.")
    }
}
