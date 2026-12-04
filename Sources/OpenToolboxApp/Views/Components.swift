import AppKit
import OpenToolboxCore
import SwiftUI

/// Runs `work` off the main actor. Cancelling the calling task (for example a `.task(id:)`
/// whose input changed) cancels `work` too, so it can stop early via `Task.isCancelled`.
func runOffMain<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
    let task = Task.detached(priority: .userInitiated) { work() }
    return await withTaskCancellationHandler {
        await task.value
    } onCancel: {
        task.cancel()
    }
}

/// Equality by exact UTF-8 bytes. Swift's `==` treats canonically equivalent strings
/// (`é` and `e` + combining acute) as equal even though their indices differ.
func sameBytes(_ a: String, _ b: String) -> Bool {
    a.utf8.elementsEqual(b.utf8)
}

/// Short pause before recomputing from typed input, so work runs once typing settles.
/// Returns `false` when the input changed again during the pause.
func debounce() async -> Bool {
    (try? await Task.sleep(for: .milliseconds(200))) != nil
}

extension EnvironmentValues {
    @Entry var isToolPageActive: Bool = true
}

enum UITokens {
    static let cornerRadius: CGFloat = 8
    static let pagePadding: CGFloat = 20
}

extension View {
    func primaryRunShortcut() -> some View {
        modifier(PrimaryRunShortcutModifier())
    }

    func surfaceCard(padding: CGFloat = 12, isHighlighted: Bool = false) -> some View {
        self
            .padding(padding)
            .background(
                isHighlighted
                    ? Color.accentColor.opacity(0.10)
                    : Color(nsColor: .controlBackgroundColor).opacity(0.6),
                in: RoundedRectangle(cornerRadius: UITokens.cornerRadius)
            )
            .overlay(
                RoundedRectangle(cornerRadius: UITokens.cornerRadius)
                    .strokeBorder(
                        isHighlighted
                            ? Color.accentColor.opacity(0.7)
                            : Color(nsColor: .separatorColor).opacity(0.65)
                    )
            )
    }

    func warningBanner(padding: CGFloat = 10) -> some View {
        self
            .padding(padding)
            .background(
                Color.orange.opacity(0.10),
                in: RoundedRectangle(cornerRadius: UITokens.cornerRadius)
            )
            .overlay(
                RoundedRectangle(cornerRadius: UITokens.cornerRadius)
                    .strokeBorder(Color.orange.opacity(0.35))
            )
    }
}

/// Standard page layout for a tool. The window title bar carries the tool's title.
struct ToolPage<Content: View, Footer: View>: View {
    let tool: ToolDescriptor
    var scrollable: Bool = false
    @ViewBuilder var content: Content
    @ViewBuilder var footer: Footer

    init(
        tool: ToolDescriptor,
        scrollable: Bool = false,
        @ViewBuilder content: () -> Content,
        @ViewBuilder footer: () -> Footer
    ) {
        self.tool = tool
        self.scrollable = scrollable
        self.content = content()
        self.footer = footer()
    }

    var body: some View {
        Group {
            if scrollable {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        content
                    }
                    .padding(UITokens.pagePadding)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                VStack(alignment: .leading, spacing: 14) {
                    content
                }
                .padding(UITokens.pagePadding)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if Footer.self != EmptyView.self {
                VStack(spacing: 0) {
                    Divider()
                    footer
                        .padding(.horizontal, UITokens.pagePadding)
                        .padding(.vertical, 12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .background(.bar)
            }
        }
    }
}

extension ToolPage where Footer == EmptyView {
    init(
        tool: ToolDescriptor,
        scrollable: Bool = false,
        @ViewBuilder content: () -> Content
    ) {
        self.init(
            tool: tool,
            scrollable: scrollable,
            content: content,
            footer: { EmptyView() }
        )
    }
}

/// Non-scrolling macOS column form housed inside a consistent surface card.
struct OptionsGroup<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        Form {
            content
        }
        .formStyle(.columns)
        .frame(maxWidth: .infinity, alignment: .leading)
        .surfaceCard(padding: 14)
    }
}

/// Standard bottom action bar for tools with a primary run action.
struct ToolActionBar<Leading: View>: View {
    let isWorking: Bool
    var progress: Double? = nil
    var progressText: String? = nil
    let buttonTitle: String
    let disabled: Bool
    var savedURLs: [URL] = []
    var savedMessage: String? = nil
    let onRun: () -> Void
    var onStop: (() -> Void)? = nil
    @ViewBuilder var leading: Leading

    init(
        isWorking: Bool,
        progress: Double? = nil,
        progressText: String? = nil,
        buttonTitle: String,
        disabled: Bool,
        savedURLs: [URL] = [],
        savedMessage: String? = nil,
        onRun: @escaping () -> Void,
        onStop: (() -> Void)? = nil,
        @ViewBuilder leading: () -> Leading
    ) {
        self.isWorking = isWorking
        self.progress = progress
        self.progressText = progressText
        self.buttonTitle = buttonTitle
        self.disabled = disabled
        self.savedURLs = savedURLs
        self.savedMessage = savedMessage
        self.onRun = onRun
        self.onStop = onStop
        self.leading = leading()
    }

    var body: some View {
        HStack(spacing: 12) {
            leading

            if isWorking {
                if let progress, progress > 0 {
                    ProgressView(value: progress)
                        .frame(width: 160)
                    Text(progress.formatted(.percent.precision(.fractionLength(0))))
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                } else {
                    ProgressView().controlSize(.small)
                }
                if let progressText, !progressText.isEmpty {
                    Text(progressText)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            } else if !savedURLs.isEmpty {
                let message = savedMessage ?? defaultSavedMessage
                StatusMessage(.success, text: message)
            }

            Spacer(minLength: 12)

            if !isWorking, !savedURLs.isEmpty {
                Button(L("Show in Finder")) {
                    NSWorkspace.shared.activateFileViewerSelecting(savedURLs)
                }
            }

            if isWorking, let onStop {
                Button(L("Stop"), action: onStop)
            } else {
                Button(buttonTitle, action: onRun)
                    .buttonStyle(.borderedProminent)
                    .disabled(disabled || isWorking)
                    .primaryRunShortcut()
            }
        }
    }

    private var defaultSavedMessage: String {
        if savedURLs.count == 1, let first = savedURLs.first {
            return L("Saved \(first.lastPathComponent)")
        }
        return L("Saved \(savedURLs.count) files")
    }
}

extension ToolActionBar where Leading == EmptyView {
    init(
        isWorking: Bool,
        progress: Double? = nil,
        progressText: String? = nil,
        buttonTitle: String,
        disabled: Bool,
        savedURLs: [URL] = [],
        savedMessage: String? = nil,
        onRun: @escaping () -> Void,
        onStop: (() -> Void)? = nil
    ) {
        self.init(
            isWorking: isWorking,
            progress: progress,
            progressText: progressText,
            buttonTitle: buttonTitle,
            disabled: disabled,
            savedURLs: savedURLs,
            savedMessage: savedMessage,
            onRun: onRun,
            onStop: onStop,
            leading: { EmptyView() }
        )
    }
}

/// A titled region with an optional item count and trailing accessory.
struct Pane<Content: View, Accessory: View>: View {
    let title: String
    var count: Int? = nil
    @ViewBuilder var accessory: Accessory
    @ViewBuilder var content: Content

    init(
        _ title: String,
        count: Int? = nil,
        @ViewBuilder accessory: () -> Accessory,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.count = count
        self.accessory = accessory()
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 6) {
                Text(title).font(.headline)
                if let count {
                    Text(count.formatted())
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Spacer()
                accessory
            }
            .frame(minHeight: 24)
            content
        }
    }
}

extension Pane where Accessory == EmptyView {
    init(_ title: String, count: Int? = nil, @ViewBuilder content: () -> Content) {
        self.init(title, count: count, accessory: { EmptyView() }, content: content)
    }
}

/// Compact capsule reserved for semantic status.
struct Badge: View {
    let text: String
    let tint: Color

    var body: some View {
        Text(text)
            .font(.caption.weight(.medium))
            .lineLimit(1)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .foregroundStyle(tint)
            .background(tint.opacity(0.12), in: Capsule())
            .fixedSize()
    }
}

/// Two-column inspector grid with right-aligned labels and selectable values.
struct MetricsGrid: View {
    struct Row: Identifiable {
        let id: Int
        let label: String
        let value: String?
        let copyValue: String?
        let monospaced: Bool

        init(id: Int, label: String, value: String?, copyValue: String? = nil, monospaced: Bool = false) {
            self.id = id
            self.label = label
            self.value = value
            self.copyValue = copyValue
            self.monospaced = monospaced
        }
    }

    let rows: [Row]

    init(rows: [(String, String?)], copyable: Bool = false, monospaced: Bool = false) {
        self.rows = rows.enumerated().map { index, pair in
            Row(
                id: index,
                label: pair.0,
                value: pair.1,
                copyValue: copyable ? pair.1 : nil,
                monospaced: monospaced
            )
        }
    }

    init(items: [Row]) {
        self.rows = items
    }

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
            ForEach(rows) { row in
                GridRow {
                    Text(row.label)
                        .foregroundStyle(.secondary)
                        .gridColumnAlignment(.trailing)
                    if row.monospaced {
                        Text(row.value ?? L("Unavailable"))
                            .font(.system(.body, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        Text(row.value ?? L("Unavailable"))
                            .monospacedDigit()
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if let copyValue = row.copyValue {
                        InlineCopyButton(text: copyValue)
                    }
                }
            }
        }
    }
}

/// Consistent status feedback alongside `ErrorMessage`.
struct StatusMessage: View {
    enum Level {
        case success
        case warning
        case info
    }

    let level: Level
    let text: String

    init(_ level: Level, text: String) {
        self.level = level
        self.text = text
    }

    var body: some View {
        Label(text, systemImage: symbolName)
            .font(.callout)
            .foregroundStyle(tint)
            .textSelection(.enabled)
    }

    private var symbolName: String {
        switch level {
        case .success: "checkmark.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .info: "info.circle"
        }
    }

    private var tint: Color {
        switch level {
        case .success: .green
        case .warning: .orange
        case .info: .secondary
        }
    }
}

/// Editable text area with consistent border and fill.
struct CodeEditor: View {
    @Binding var text: String
    var font: Font = .system(.body, design: .monospaced)
    var isEditable: Bool = true

    var body: some View {
        TextEditor(text: $text)
            .font(font)
            .autocorrectionDisabled()
            .scrollContentBackground(.hidden)
            .padding(8)
            .background(
                Color(nsColor: .textBackgroundColor),
                in: RoundedRectangle(cornerRadius: UITokens.cornerRadius)
            )
            .overlay(
                RoundedRectangle(cornerRadius: UITokens.cornerRadius)
                    .strokeBorder(Color(nsColor: .separatorColor))
            )
            .disabled(!isEditable)
    }
}

/// Read-only, selectable text output.
struct CodeOutput: View {
    let text: String
    var placeholder: String = ""
    var font: Font = .system(.body, design: .monospaced)

    var body: some View {
        ScrollView {
            Group {
                if text.isEmpty {
                    Text(placeholder).foregroundStyle(.tertiary)
                } else {
                    Text(text).textSelection(.enabled)
                }
            }
            .font(font)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .padding(10)
        }
        .background(
            Color(nsColor: .textBackgroundColor),
            in: RoundedRectangle(cornerRadius: UITokens.cornerRadius)
        )
        .overlay(
            RoundedRectangle(cornerRadius: UITokens.cornerRadius)
                .strokeBorder(Color(nsColor: .separatorColor))
        )
    }
}

struct CopyButton: View {
    let text: String
    var label: String? = nil

    var body: some View {
        Button {
            Clipboard.copy(text)
        } label: {
            Label(label ?? L("Copy"), systemImage: "doc.on.doc")
        }
        .disabled(text.isEmpty)
    }
}

/// Icon-only copy button for table rows.
struct InlineCopyButton: View {
    let text: String

    var body: some View {
        Button {
            Clipboard.copy(text)
        } label: {
            Image(systemName: "doc.on.doc")
        }
        .buttonStyle(.borderless)
        .help(L("Copy"))
        .disabled(text.isEmpty)
    }
}

struct ErrorMessage: View {
    let text: String

    var body: some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .font(.callout)
            .foregroundStyle(.red)
            .textSelection(.enabled)
    }
}

private struct PrimaryRunShortcutModifier: ViewModifier {
    @Environment(\.isToolPageActive) private var isToolPageActive
    @Environment(\.controlActiveState) private var controlActiveState

    func body(content: Content) -> some View {
        content.keyboardShortcut(
            isToolPageActive && controlActiveState == .key
                ? KeyboardShortcut(.return, modifiers: .command)
                : nil
        )
    }
}

enum Clipboard {
    @MainActor
    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    @MainActor
    static func string() -> String? {
        NSPasteboard.general.string(forType: .string)
    }
}
