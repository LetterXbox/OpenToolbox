import AppKit
import OpenToolboxCore
import SwiftUI

/// Lists on-demand engines with size, license, verification status, and install/remove actions.
struct EngineManagerView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let engines = model.engines
        List {
            Section {
                if let storeError = engines.storeErrorMessage {
                    ErrorMessage(text: storeError)
                }
                HStack {
                    Text(L("Using \(engines.totalDiskUsage.formatted(.byteCount(style: .file))) on disk"))
                        .font(.callout)
                        .monospacedDigit()
                    Spacer()
                    if let root = engines.rootDirectory {
                        Button(L("Show in Finder")) {
                            try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                            NSWorkspace.shared.activateFileViewerSelecting([root])
                        }
                    }
                }
                .padding(.vertical, 2)
            } footer: {
                Text(L("Downloaded on demand, verified with SHA-256, shared across tools, removable any time."))
            }

            Section {
                ForEach(engines.manifests) { manifest in
                    EngineRow(manifest: manifest)
                }
            }
        }
        .navigationTitle(L("Engines"))
        .toolbar {
            let needed = engines.downloadableMissingEngines(for: model.activeTools)
            let allMissing = engines.downloadableMissingEngines()
            if !needed.isEmpty {
                let size = engines.downloadSize(of: needed).formatted(.byteCount(style: .file))
                Button(L("Download Needed (\(size))")) {
                    engines.install(needed)
                }
                .buttonStyle(.borderedProminent)
            } else if !allMissing.isEmpty {
                let size = engines.downloadSize(of: allMissing).formatted(.byteCount(style: .file))
                Button(L("Download All (\(size))")) {
                    engines.install(allMissing)
                }
            }
            Button {
                engines.refresh()
            } label: {
                Label(L("Refresh"), systemImage: "arrow.clockwise")
            }
        }
        .onAppear { engines.refresh() }
    }
}

private struct EngineRow: View {
    @Environment(AppModel.self) private var model
    let manifest: EngineManifest
    @State private var isConfirmingRemoval = false

    private var dependentTools: [ToolDescriptor] {
        ToolCatalog.tools(requiring: manifest.id).filter(model.isEnabled)
    }

    var body: some View {
        let engines = model.engines
        let status = engines.status(of: manifest.id)
        let users = ToolCatalog.tools(requiring: manifest.id)

        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(manifest.displayName).font(.headline)
                    if let version = manifest.version {
                        Text(version)
                            .font(.callout.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                Text(manifest.localizedSummary)
                    .foregroundStyle(.secondary)

                Label(manifest.license, systemImage: "doc.text")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 12) {
                    Link(destination: manifest.homepage) {
                        Label(L("Website"), systemImage: "safari")
                    }
                    if !users.isEmpty {
                        let usedBySummary = users.count == 1
                            ? L("Used by \(users[0].localizedTitle)")
                            : L("Used by \(users.count) tools")
                        let fullList = users.map(\.localizedTitle).formatted(.list(type: .and))
                        Label(usedBySummary, systemImage: "wrench.and.screwdriver")
                            .help(fullList)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)

                if let fraction = engines.progress[manifest.id] {
                    ProgressView(value: fraction)
                        .frame(maxWidth: 260)
                }
            }

            Spacer(minLength: 12)

            VStack(alignment: .trailing, spacing: 6) {
                statusBadge(status)
                actions(status)
            }
        }
        .padding(.vertical, 6)
        .confirmationDialog(
            L("Remove \(manifest.displayName)?"),
            isPresented: $isConfirmingRemoval
        ) {
            Button(L("Remove"), role: .destructive) { model.removeEngine(manifest.id) }
        } message: {
            if dependentTools.isEmpty {
                Text(L("You can download it again later."))
            } else if dependentTools.count == 1, let only = dependentTools.first {
                Text(
                    L("This will also turn off \(only.localizedTitle). You can turn it back on and download \(manifest.displayName) again later."))
            } else if dependentTools.count <= 3 {
                Text(
                    L("This will also turn off \(dependentTools.map(\.localizedTitle).formatted(.list(type: .and))). You can turn them back on and download \(manifest.displayName) again later."))
            } else {
                Text(
                    L("This will also turn off \(dependentTools.count) tools that use \(manifest.displayName). You can turn them back on and download \(manifest.displayName) again later."))
            }
        }
    }

    @ViewBuilder private func statusBadge(_ status: EngineStatus) -> some View {
        switch status {
        case .unavailable:
            Badge(text: L("Coming soon"), tint: .secondary)
        case .notInstalled(let artifact):
            Badge(text: L("\(artifact.sizeBytes.formatted(.byteCount(style: .file))) download"), tint: .blue)
        case .installed(let receipt):
            Badge(
                text: L("Installed · \(model.engines.diskUsage[receipt.engineID, default: 0].formatted(.byteCount(style: .file)))"),
                tint: .green)
        case .updateAvailable(_, let artifact):
            Badge(text: L("Update · \(artifact.sizeBytes.formatted(.byteCount(style: .file)))"), tint: .orange)
        case .damaged:
            Badge(text: L("Damaged"), tint: .red)
        }
    }

    @ViewBuilder private func actions(_ status: EngineStatus) -> some View {
        let engines = model.engines
        if engines.isInstalling(manifest.id) {
            Button(L("Cancel")) { engines.cancelInstall(manifest.id) }
        } else {
            switch status {
            case .unavailable:
                EmptyView()
            case .notInstalled:
                Button(L("Download")) { engines.install(manifest) }
                    .buttonStyle(.borderedProminent)
            case .installed:
                Button(L("Remove"), role: .destructive) { isConfirmingRemoval = true }
            case .updateAvailable:
                HStack {
                    Button(L("Remove"), role: .destructive) { isConfirmingRemoval = true }
                    Button(L("Update")) { engines.install(manifest) }
                        .buttonStyle(.borderedProminent)
                }
            case .damaged:
                HStack {
                    Button(L("Remove"), role: .destructive) {
                        if dependentTools.isEmpty {
                            model.removeEngine(manifest.id)
                        } else {
                            isConfirmingRemoval = true
                        }
                    }
                    if engines.canDownload(manifest) {
                        Button(L("Reinstall")) { engines.install(manifest) }
                    }
                }
            }
        }
    }
}
