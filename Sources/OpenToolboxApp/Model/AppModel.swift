import AppKit
import Observation
import OpenToolboxCore

enum SidebarItem: Hashable {
    case catalog
    case engines
    case tool(ToolID)
}

struct SidebarSection: Identifiable {
    let category: ToolCategory
    let tools: [ToolDescriptor]
    var id: ToolCategory { category }
}

@MainActor
@Observable
final class AppModel {
    private(set) var preferences: ToolPreferences
    private(set) var outputBaseDirectory: URL
    let engines: EngineCenter

    private let defaults: UserDefaults
    private static let preferencesKey = "ToolPreferences"
    private static let outputDirectoryKey = "OutputBaseDirectory"
    private static let menuBarKey = "ShowsMenuBarExtra"
    private static let hotKeyKey = "QuickOpenHotKey"

    /// Shows the OpenToolbox menu in the menu bar. While it is on, closing the last window
    /// keeps OpenToolbox running there.
    var showsMenuBarExtra: Bool {
        didSet {
            guard showsMenuBarExtra != oldValue else { return }
            defaults.set(showsMenuBarExtra, forKey: Self.menuBarKey)
            updateActivationPolicy()
        }
    }

    /// Opens Quick Open from any app with ⌃⌥K.
    var usesQuickOpenHotKey: Bool {
        didSet {
            defaults.set(usesQuickOpenHotKey, forKey: Self.hotKeyKey)
            applyHotKey()
        }
    }

    private(set) var hotKeyUnavailable = false
    let loginItem = LoginItem()
    let finderActions: FinderActions

    func claimWelcome() -> Bool {
        guard !defaults.bool(forKey: "DidShowQuickAccessWelcome") else { return false }
        defaults.set(true, forKey: "DidShowQuickAccessWelcome")
        return true
    }

    private func removeFinderActionsIfNeeded(_ tools: [ToolDescriptor]) {
        guard tools.contains(where: { $0.id == "files.archive" }) else { return }
        finderActions.refresh()
        for action in finderActions.installed {
            finderActions.set(action, enabled: false)
            if let error = finderActions.error { engines.reportError(error) }
        }
    }

    @ObservationIgnored private(set) var isTerminating = false
    @ObservationIgnored private var windows: [ObjectIdentifier: WindowModel] = [:]
    @ObservationIgnored private weak var activeWindow: WindowModel?
    @ObservationIgnored private var pendingItem: SidebarItem?
    @ObservationIgnored private var pendingPalette = false
    @ObservationIgnored private var openMainWindow: (() -> Void)?
    @ObservationIgnored private var hotKey: GlobalHotKey?
    @ObservationIgnored private let closingWindows = NSMapTable<NSWindow, NSKeyValueObservation>.weakToStrongObjects()
    @ObservationIgnored private var setActivationPolicy: ((NSApplication.ActivationPolicy) -> Void)?
    @ObservationIgnored private let notifier = ToolNotifier()

    init(defaults: UserDefaults = .standard, engines: EngineCenter? = nil, finderActions: FinderActions = FinderActions()) {
        self.finderActions = finderActions
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.preferencesKey),
            let stored = try? JSONDecoder().decode(ToolPreferences.self, from: data)
        {
            preferences = stored
        } else {
            preferences = ToolPreferences()
        }
        if let path = defaults.string(forKey: Self.outputDirectoryKey) {
            outputBaseDirectory = URL(fileURLWithPath: path, isDirectory: true)
        } else {
            outputBaseDirectory = OutputDirectory.defaultBaseDirectory()
        }
        self.engines = engines ?? EngineCenter()
        showsMenuBarExtra = defaults.bool(forKey: Self.menuBarKey)
        usesQuickOpenHotKey = defaults.bool(forKey: Self.hotKeyKey)
    }

    /// Starts the parts that talk to the system once the app has finished launching.
    func start() {
        notifier.onOpen = { [weak self] tool, window in self?.reveal(tool, in: window) }
        notifier.start()
        RecordingSessions.onUnsaved = { [weak self] tool, message in
            self?.notifier.announceUnsavedRecording(tool, message: message)
        }
        loginItem.refresh()
        applyHotKey()
        observeWindows { policy in
            if NSApp.activationPolicy() != policy { NSApp.setActivationPolicy(policy) }
        }
    }

    func observeWindows(setActivationPolicy: @escaping (NSApplication.ActivationPolicy) -> Void) {
        self.setActivationPolicy = setActivationPolicy
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.willCloseNotification] {
            _ = NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                guard let window = note.object as? NSWindow else { return }
                MainActor.assumeIsolated {
                    if name == NSWindow.willCloseNotification, window.isVisible {
                        let observation = window.observe(\.isVisible, options: .new) { [weak self] window, change in
                            guard change.newValue == false else { return }
                            MainActor.assumeIsolated { self?.closingWindows.removeObject(forKey: window) }
                        }
                        self?.closingWindows.setObject(observation, forKey: window)
                    } else {
                        self?.closingWindows.removeObject(forKey: window)
                    }
                    self?.updateActivationPolicy()
                }
            }
        }
        updateActivationPolicy()
    }

    func setMainWindowOpener(_ open: @escaping () -> Void) {
        openMainWindow = open
    }

    func register(_ window: WindowModel, openWindow: @escaping () -> Void) {
        openMainWindow = openWindow
        window.onFinish = { [weak self] tool, window in self?.notifier.announce(tool, window: window.id) }
        windows[ObjectIdentifier(window)] = window
        if case .tool(let id) = window.selection, !isActive(id) { window.close(id) }
        if activeWindow == nil { activeWindow = window }
        if let item = pendingItem {
            window.open(item)
            pendingItem = nil
        }
        if pendingPalette {
            window.isCommandPaletteVisible = true
            pendingPalette = false
        }
        updateActivationPolicy()
    }

    func unregister(_ window: WindowModel) {
        windows[ObjectIdentifier(window)] = nil
        if activeWindow === window { activeWindow = windows.values.first }
        updateActivationPolicy()
    }

    func windowBecameKey(_ window: WindowModel) {
        activeWindow = window
        window.cameToFront()
    }

    private func isActive(_ id: ToolID) -> Bool {
        activeTools.contains { $0.id == id }
    }

    private func reveal(_ id: ToolID, in windowID: UUID?) {
        guard !isTerminating else { return }
        guard isActive(id) else { return showWindow() }
        if let window = windows.values.first(where: { $0.id == windowID }) {
            window.open(.tool(id))
            NSApp.activate()
            if let nsWindow = window.window {
                if nsWindow.isMiniaturized { nsWindow.deminiaturize(nil) }
                nsWindow.makeKeyAndOrderFront(nil)
            }
        } else {
            show(.tool(id))
        }
    }

    var hasOpenWindow: Bool { !windows.isEmpty }

    private var frontWindow: WindowModel? {
        if let activeWindow, windows[ObjectIdentifier(activeWindow)] != nil { return activeWindow }
        return windows.values.first
    }

    /// Brings a window forward, opening one if none is open.
    func showWindow() {
        guard !isTerminating else { return }
        NSApp.activate()
        if let window = frontWindow?.window {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        } else {
            openMainWindow?()
        }
    }

    /// Shows a tool or page in the front window, opening one if none is open.
    func show(_ item: SidebarItem) {
        var item = item
        if case .tool(let id) = item, !isActive(id) { item = .catalog }
        if let window = frontWindow {
            window.open(item)
        } else {
            pendingItem = item
        }
        showWindow()
    }

    func showQuickOpen() {
        if let window = frontWindow {
            window.isCommandPaletteVisible = true
        } else {
            pendingPalette = true
        }
        showWindow()
    }

    func beginTermination() {
        isTerminating = true
    }

    func activationPolicy(hasOtherWindow: Bool) -> NSApplication.ActivationPolicy? {
        guard !isTerminating else { return nil }
        return windows.isEmpty && showsMenuBarExtra && !hasOtherWindow ? .accessory : .regular
    }

    func updateActivationPolicy() {
        guard let app = NSApp else { return }
        let hasOtherWindow = app.windows.contains { window in
            closingWindows.object(forKey: window) == nil && (window.isVisible || window.isMiniaturized)
                && window.styleMask.contains(.titled) && !(window is NSPanel)
        }
        guard let policy = activationPolicy(hasOtherWindow: hasOtherWindow) else { return }
        setActivationPolicy?(policy)
    }

    private func applyHotKey() {
        if usesQuickOpenHotKey {
            let hotKey = hotKey ?? GlobalHotKey { [weak self] in self?.showQuickOpen() }
            self.hotKey = hotKey
            hotKeyUnavailable = !hotKey.register()
        } else {
            hotKey?.unregister()
            hotKeyUnavailable = false
        }
    }

    // MARK: Tools

    /// Tools shown in the sidebar and palette: implemented and enabled.
    var activeTools: [ToolDescriptor] {
        ToolCatalog.all.filter { $0.availability == .available && preferences.isEnabled($0) }
    }

    var sidebarSections: [SidebarSection] {
        let active = activeTools
        return ToolCategory.allCases.compactMap { category in
            let tools = ToolCatalog.tools(in: category, from: active)
            return tools.isEmpty ? nil : SidebarSection(category: category, tools: tools)
        }
    }

    func isEnabled(_ tool: ToolDescriptor) -> Bool {
        preferences.isEnabled(tool)
    }

    func setEnabled(_ enabled: Bool, for tool: ToolDescriptor) {
        preferences.setEnabled(enabled, for: tool)
        if let data = try? JSONEncoder().encode(preferences) {
            defaults.set(data, forKey: Self.preferencesKey)
        }
        if !enabled {
            removeFinderActionsIfNeeded([tool])
            for window in windows.values { window.close(tool.id) }
        }
    }

    func setEnabled(_ enabled: Bool, for tools: [ToolDescriptor]) {
        let available = tools.filter { $0.availability == .available }
        guard !available.isEmpty else { return }
        preferences.setEnabled(enabled, for: available)
        if let data = try? JSONEncoder().encode(preferences) {
            defaults.set(data, forKey: Self.preferencesKey)
        }
        if !enabled {
            removeFinderActionsIfNeeded(available)
            for tool in available {
                for window in windows.values { window.close(tool.id) }
            }
        }
    }

    @discardableResult
    func removeEngine(_ id: EngineID) -> Bool {
        guard engines.uninstall(id) else { return false }
        let dependentTools = ToolCatalog.tools(requiring: id).filter(isEnabled)
        if !dependentTools.isEmpty {
            setEnabled(false, for: dependentTools)
        }
        return true
    }

    // MARK: Output

    var outputDirectory: OutputDirectory {
        OutputDirectory(baseDirectory: outputBaseDirectory)
    }

    func setOutputBaseDirectory(_ url: URL?) {
        if let url {
            outputBaseDirectory = url
            defaults.set(url.path, forKey: Self.outputDirectoryKey)
        } else {
            outputBaseDirectory = OutputDirectory.defaultBaseDirectory()
            defaults.removeObject(forKey: Self.outputDirectoryKey)
        }
    }
}
