import AppKit
import OpenToolboxCore
import SwiftUI

struct FinderArchiveView: View {
    @Environment(AppModel.self) private var model
    let request: FinderRequest

    var body: some View {
        Group {
            if let tool = ToolCatalog.tool("files.archive") {
                if !model.isEnabled(tool) {
                    ContentUnavailableView {
                        Label(L("Zip & Unzip is off"), systemImage: "archivebox")
                    } description: {
                        Text(L("Enable this tool to open the selected archives."))
                    } actions: {
                        Button(L("Enable Zip & Unzip")) { model.setEnabled(true, for: tool) }
                    }
                } else if !model.engines.allEnginesInstalled(for: tool) {
                    let engines = model.engines
                    let id = EngineCatalog.sevenZipID
                    let missing = engines.downloadableMissingEngines(for: [tool])
                    ContentUnavailableView {
                        Label(L("7-Zip is required"), systemImage: "archivebox")
                    } description: {
                        Text(engines.errorMessage ?? engines.storeErrorMessage ?? L("Your selection will be kept."))
                    } actions: {
                        if engines.isInstalling(id) {
                            ProgressView(value: engines.downloadProgress(for: tool))
                                .frame(width: 220)
                            Button(L("Cancel")) { engines.cancelInstall(id) }
                        } else if !missing.isEmpty {
                            let size = engines.downloadSize(of: missing).formatted(.byteCount(style: .file))
                            Button(L("Download 7-Zip (\(size))")) {
                                engines.dismissErrors(ids: engines.activeErrorIDs)
                                engines.install(missing)
                            }
                            .buttonStyle(.borderedProminent)
                        }
                    }
                } else {
                    ArchiveToolView(tool: tool, request: request)
                        .environment(\.isToolPageActive, true)
                }
            }
        }
        .frame(minWidth: 560, idealWidth: 640, minHeight: 420, idealHeight: 560)
    }
}

@MainActor
final class ArchiveWindows: NSObject, NSWindowDelegate {
    private var windows: [NSWindow] = []

    func open(_ urls: [URL], model: AppModel) {
        guard let request = FinderRequest(action: .extract, files: urls) else {
            let alert = NSAlert()
            alert.messageText = L("Choose supported archive files.")
            alert.runModal()
            return
        }
        model.engines.refresh()
        let view = FinderArchiveView(request: request).environment(model)
        let window = NSWindow(contentViewController: NSHostingController(rootView: view))
        window.title = L("Extract Archives")
        window.isReleasedWhenClosed = false
        window.delegate = self
        windows.append(window)
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        windows.removeAll { $0 === window }
    }
}

struct FinderJobApp: App {
    @NSApplicationDelegateAdaptor(FinderJobDelegate.self) private var delegate

    var body: some Scene {
        Window(L("Zip & Unzip"), id: "finder-job") {
            if let request = FinderRequest(arguments: CommandLine.arguments) {
                FinderArchiveView(request: request)
                    .environment(delegate.model)
            }
        }
        .restorationBehavior(.disabled)
        .defaultSize(width: 640, height: 560)
    }
}

@MainActor
final class FinderJobDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()
    private let archives = ArchiveWindows()

    func application(_ application: NSApplication, open urls: [URL]) {
        archives.open(urls, model: model)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
