import AppKit
import Testing

@testable import OpenToolboxApp

@MainActor
struct AppTerminationTests {
    @Test(arguments: [false, true])
    func quittingIgnoresWindowTeardownAndReopenRequests(menuBar: Bool) throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(menuBar, forKey: "ShowsMenuBarExtra")
        let model = AppModel(defaults: defaults, engines: EngineCenter(store: nil))
        var opened = 0
        let window = WindowModel()
        model.register(window) { opened += 1 }
        #expect(model.activationPolicy(hasOtherWindow: false) == .regular)
        model.unregister(window)
        #expect(model.activationPolicy(hasOtherWindow: false) == (menuBar ? .accessory : .regular))
        #expect(model.activationPolicy(hasOtherWindow: true) == .regular)

        model.register(window) { opened += 1 }
        model.beginTermination()
        model.unregister(window)
        #expect(model.activationPolicy(hasOtherWindow: false) == nil)
        #expect(model.activationPolicy(hasOtherWindow: true) == nil)
        model.showWindow()
        #expect(opened == 0)
    }

    @Test(.serialized, arguments: [true, false], [true, false])
    func closingTheLastWindowLeavesTheDockOnce(appObservesFirst: Bool, windowReferenceIsGone: Bool) throws {
        let app = NSApplication.shared
        let originalPolicy = app.activationPolicy()
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "ShowsMenuBarExtra")
        let model = AppModel(defaults: defaults, engines: EngineCenter(store: nil))
        let nsWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled, .closable],
            backing: .buffered, defer: false)
        nsWindow.isReleasedWhenClosed = false
        nsWindow.alphaValue = 0
        let window = WindowModel()
        window.window = nsWindow
        model.register(window) {}
        var policies: [NSApplication.ActivationPolicy] = []
        func observePolicy() {
            model.observeWindows {
                if policies.last != $0 { policies.append($0) }
            }
        }

        if appObservesFirst { observePolicy() }
        let token = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: nsWindow, queue: nil
        ) { _ in
            MainActor.assumeIsolated {
                if windowReferenceIsGone { window.window = nil }
                model.unregister(window)
                #expect(nsWindow.isVisible)
                model.showsMenuBarExtra = true
            }
        }
        defer { NotificationCenter.default.removeObserver(token) }
        if !appObservesFirst { observePolicy() }
        nsWindow.orderFront(nil)
        nsWindow.close()
        #expect(policies == [.regular, .accessory])
        model.showsMenuBarExtra = true
        #expect(policies == [.regular, .accessory])
        #expect(app.activationPolicy() == originalPolicy)
    }

    @Test
    func reopenedNonKeyWindowKeepsTheDockIcon() throws {
        let app = NSApplication.shared
        let originalPolicy = app.activationPolicy()
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "ShowsMenuBarExtra")
        let model = AppModel(defaults: defaults, engines: EngineCenter(store: nil))
        let main = WindowModel()
        model.register(main) {}
        var policy: NSApplication.ActivationPolicy?
        model.observeWindows { policy = $0 }

        let settings = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled, .closable],
            backing: .buffered, defer: false)
        settings.isReleasedWhenClosed = false
        settings.alphaValue = 0
        settings.orderFront(nil)
        settings.close()
        #expect(!settings.isVisible)
        settings.orderFront(nil)
        #expect(settings.isVisible && !settings.isKeyWindow)
        model.unregister(main)
        #expect(policy == .regular)
        settings.close()
        #expect(policy == .accessory)
        #expect(app.activationPolicy() == originalPolicy)
    }
}
