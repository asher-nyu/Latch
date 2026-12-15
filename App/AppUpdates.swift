import Combine
import Sparkle
import SwiftUI

/// Only the host app checks for updates. Neither extension links Sparkle.
@MainActor
final class AppUpdates: ObservableObject {
    private let controller: SPUStandardUpdaterController
    @Published private(set) var canCheck = false
    @Published private(set) var automatic: Bool

    init() {
        let controller = SPUStandardUpdaterController(
            startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil
        )
        self.controller = controller
        let updater = controller.updater
        // Sparkle resolves the default in Info.plist and any explicit opt-out.
        automatic = updater.automaticallyChecksForUpdates && updater.automaticallyDownloadsUpdates
        updater.publisher(for: \.canCheckForUpdates)
            .receive(on: RunLoop.main).assign(to: &$canCheck)
        updater.publisher(for: \.automaticallyChecksForUpdates)
            .combineLatest(updater.publisher(for: \.automaticallyDownloadsUpdates))
            .map { $0 && $1 }.receive(on: RunLoop.main).assign(to: &$automatic)
    }

    func check() {
        controller.checkForUpdates(nil)
    }

    func setAutomatic(_ enabled: Bool) {
        let updater = controller.updater
        updater.automaticallyChecksForUpdates = enabled
        updater.automaticallyDownloadsUpdates = enabled
        automatic = updater.automaticallyChecksForUpdates && updater.automaticallyDownloadsUpdates
    }
}
