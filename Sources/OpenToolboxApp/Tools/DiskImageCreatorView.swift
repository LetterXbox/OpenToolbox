import AppKit
import OpenToolboxCore
import SwiftUI

struct DiskImageCreatorView: View {
    @Environment(AppModel.self) private var model
    let tool: ToolDescriptor

    @State private var sourceFolder: URL?
    @State private var volumeName = ""
    @State private var format: DiskImageFormat = .compressed
    @State private var encrypt = false
    @State private var passphrase = ""
    @State private var confirmPassphrase = ""
    @State private var isCreating = false
    @State private var isTargeted = false
    @State private var createdURL: URL?
    @State private var error: String?
    @State private var createTask: Task<Void, Never>?

    private var canCreate: Bool {
        guard sourceFolder != nil,
              !volumeName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !isCreating
        else { return false }
        if encrypt {
            return !passphrase.isEmpty && passphrase == confirmPassphrase
        }
        return true
    }

    var body: some View {
        ToolPage(tool: tool) {
            HStack(spacing: 12) {
                if let sourceFolder {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: sourceFolder.path))
                        .resizable()
                        .frame(width: 40, height: 40)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(sourceFolder.lastPathComponent).font(.headline)
                        Text(sourceFolder.path)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                } else {
                    Image(systemName: "folder.badge.plus").font(.title2).foregroundStyle(.secondary)
                    Text(L("Drop a folder to package into a .dmg disk image"))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(L("Choose Folder…"), action: chooseFolder)
                    .disabled(isCreating)
            }
            .padding(12)
            .background(
                (isTargeted ? Color.accentColor.opacity(0.12) : Color.secondary.opacity(0.06)),
                in: RoundedRectangle(cornerRadius: 8)
            )
            .dropDestination(for: URL.self) { urls, _ in
                guard let first = urls.first, first.isFileURL, !isCreating else { return false }
                selectFolder(first)
                return true
            } isTargeted: { isTargeted = $0 }

            Form {
                TextField(L("Volume name"), text: $volumeName)
                Picker(L("Format"), selection: $format) {
                    ForEach(DiskImageFormat.allCases) { option in
                        Text(option.localizedTitle).tag(option)
                    }
                }
                Toggle(L("Encrypt with AES-256"), isOn: $encrypt)
                if encrypt {
                    SecureField(L("Password"), text: $passphrase)
                    SecureField(L("Confirm password"), text: $confirmPassphrase)
                }
            }
            .formStyle(.grouped)
            .disabled(isCreating)
            .frame(maxWidth: 560, maxHeight: encrypt ? 260 : 180)

            if encrypt && !passphrase.isEmpty && !confirmPassphrase.isEmpty && passphrase != confirmPassphrase {
                ErrorMessage(text: L("Passwords do not match."))
            }

            HStack {
                Button(L("Create Disk Image")) { createImage() }
                    .buttonStyle(.borderedProminent)
                    .disabled(!canCreate)

                if isCreating {
                    Button(L("Cancel")) { createTask?.cancel() }
                    ProgressView().controlSize(.small)
                }
            }

            if let error {
                ErrorMessage(text: error)
            }

            if let createdURL {
                HStack {
                    Label(L("Created \(createdURL.lastPathComponent)"), systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Spacer()
                    Button(L("Show in Finder")) {
                        NSWorkspace.shared.activateFileViewerSelecting([createdURL])
                    }
                }
            }
        }
        .onChange(of: encrypt) {
            if !encrypt {
                passphrase = ""
                confirmPassphrase = ""
            }
        }
        .onDisappear {
            passphrase = ""
            confirmPassphrase = ""
            createTask?.cancel()
        }
        .reportsActivity(isCreating)
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = L("Choose")
        if panel.runModal() == .OK, let url = panel.url {
            selectFolder(url)
        }
    }

    private func selectFolder(_ url: URL) {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else {
            error = L("Select a folder, not a single file.")
            return
        }
        sourceFolder = url.standardizedFileURL
        volumeName = url.lastPathComponent
        error = nil
        createdURL = nil
    }

    private func createImage() {
        guard let sourceFolder, canCreate else { return }
        let targetVolumeName = volumeName
        let targetFormat = format
        let secret = encrypt ? passphrase : nil
        let output = model.outputDirectory

        isCreating = true
        error = nil
        createdURL = nil

        createTask = Task {
            defer { isCreating = false }
            let accessing = sourceFolder.startAccessingSecurityScopedResource()
            defer { if accessing { sourceFolder.stopAccessingSecurityScopedResource() } }
            do {
                createdURL = try await DiskImageCreator.create(
                    from: sourceFolder,
                    volumeName: targetVolumeName,
                    format: targetFormat,
                    passphrase: secret,
                    output: output
                )
            } catch is CancellationError {
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
