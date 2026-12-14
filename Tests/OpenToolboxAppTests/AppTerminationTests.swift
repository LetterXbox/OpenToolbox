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
}
