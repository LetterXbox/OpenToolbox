import AppKit
import OpenToolboxCore
import SwiftUI

struct FinderArchiveView: View {
    @Environment(AppModel.self) private var model
    let request: FinderRequest
    var failure: String?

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
                    ArchiveToolView(tool: tool, request: request, failure: failure)
                        .environment(\.isToolPageActive, true)
                }
            }
        }
        .frame(minWidth: 560, idealWidth: 640, minHeight: 420, idealHeight: 560)
    }
}

/// Runs archives opened from Finder, showing a window only when one needs an answer.
@MainActor
final class ArchiveRequests: NSObject, NSWindowDelegate {
    private var windows: [NSWindow] = []
    private let jobs = WindowlessArchiveJobs()
    private let onIdle: () -> Void
    private var isQuitting = false

    /// `onIdle` runs when a windowless run ends and leaves no other archive work open.
    init(onIdle: @escaping () -> Void) {
        self.onIdle = onIdle
    }

    var hasWindowlessJobs: Bool { !jobs.isEmpty }

    func stopForQuit() async {
        isQuitting = true
        await jobs.cancelAll()
        isQuitting = false
    }

    func open(_ urls: [URL], model: AppModel) {
        guard let request = FinderRequest(action: .extract, files: urls) else {
            NSApp.activate()
            let alert = NSAlert()
            alert.messageText = L("Choose supported archive files.")
            alert.runModal()
            endIfIdle()
            return
        }
        open(request, model: model)
    }

    func open(_ request: FinderRequest, model: AppModel) {
        model.engines.refresh()
        guard let job = request.windowlessJob(model: model) else {
            return showWindow(request, model: model)
        }
        jobs.start(job) { [self] completed, failure in
            if let failure {
                showWindow(request.remaining(after: completed), failure: failure, model: model)
            } else {
                endIfIdle()
            }
        }
    }

    private func endIfIdle() {
        if !isQuitting, jobs.isEmpty, windows.isEmpty { onIdle() }
    }

    private func showWindow(_ request: FinderRequest, failure: String? = nil, model: AppModel) {
        let view = FinderArchiveView(request: request, failure: failure).environment(model)
        let window = NSWindow(contentViewController: NSHostingController(rootView: view))
        window.title = request.action == .extract ? L("Extract Archives") : L("Zip & Unzip")
        window.isReleasedWhenClosed = false
        window.delegate = self
        windows.append(window)
        window.center()
        NSApp.setActivationPolicy(.regular)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        windows.removeAll { $0 === window }
    }
}

struct FinderJobApp: App {
    @NSApplicationDelegateAdaptor(FinderJobDelegate.self) private var delegate

    var body: some Scene {
        Settings { EmptyView() }
            .commands {
                CommandGroup(replacing: .appSettings) {}
            }
    }
}

@MainActor
final class FinderJobDelegate: NSObject, NSApplicationDelegate {
    private let model = AppModel()
    private let archives = ArchiveRequests { NSApp.terminate(nil) }

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let request = FinderRequest(arguments: CommandLine.arguments) else { return NSApp.terminate(nil) }
        archives.open(request, model: model)
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        archives.open(urls, model: model)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard archives.hasWindowlessJobs else { return .terminateNow }
        Task {
            await archives.stopForQuit()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !archives.hasWindowlessJobs
    }
}
