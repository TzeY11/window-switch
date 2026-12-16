import Foundation
import Testing
@testable import WindowSwitch

@MainActor
@Test(arguments: [false, true], [false, true])
func iconPreferencesAreIndependent(menuBar: Bool, dock: Bool) throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let settings = AppSettings(defaults: defaults)
    #expect(settings.showInMenuBar)
    #expect(!settings.showInDock)

    settings.showInMenuBar = menuBar
    settings.showInDock = dock
    let restored = AppSettings(defaults: defaults)
    #expect(restored.showInMenuBar == menuBar)
    #expect(restored.showInDock == dock)

    restored.showInMenuBar.toggle()
    #expect(restored.showInDock == dock)
    restored.showInDock.toggle()
    #expect(restored.showInMenuBar == !menuBar)
}
