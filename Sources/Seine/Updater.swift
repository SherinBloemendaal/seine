import Combine
import Foundation
import Sparkle

/// Sparkle, which checks the GitHub releases for a newer Seine once a day and installs it.
///
/// The feed and the public key that every update must be signed with are in Info.plist. The
/// updater only starts when both are there: a build that is not an app bundle (`swift run`)
/// has no Info.plist, and a build without the key could not verify an update. Without it the
/// update controls are greyed out.
@Observable
final class AppUpdater {
    let isAvailable: Bool
    private(set) var canCheckForUpdates = false
    private(set) var lastCheck: Date?

    @ObservationIgnored private let controller: SPUStandardUpdaterController
    @ObservationIgnored private var subscriptions: Set<AnyCancellable> = []

    init() {
        let key = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String ?? ""
        let feed = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String ?? ""
        isAvailable = Bundle.main.bundleURL.pathExtension == "app" && !key.isEmpty && !feed.isEmpty
        controller = SPUStandardUpdaterController(
            startingUpdater: isAvailable,
            updaterDelegate: nil,
            userDriverDelegate: nil
        )
        guard isAvailable else { return }
        let updater = controller.updater
        updater.publisher(for: \.canCheckForUpdates)
            .sink { [weak self] in self?.canCheckForUpdates = $0 }
            .store(in: &subscriptions)
        updater.publisher(for: \.lastUpdateCheckDate)
            .sink { [weak self] in self?.lastCheck = $0 }
            .store(in: &subscriptions)
    }

    /// Shows Sparkle's window: up to date, or what is new with Install and Skip.
    func checkForUpdates() {
        guard isAvailable else { return }
        controller.checkForUpdates(nil)
    }

    var checksAutomatically: Bool {
        get {
            access(keyPath: \.checksAutomatically)
            return isAvailable && controller.updater.automaticallyChecksForUpdates
        }
        set {
            guard isAvailable else { return }
            withMutation(keyPath: \.checksAutomatically) {
                controller.updater.automaticallyChecksForUpdates = newValue
            }
        }
    }

    var downloadsAutomatically: Bool {
        get {
            access(keyPath: \.downloadsAutomatically)
            return isAvailable && controller.updater.automaticallyDownloadsUpdates
        }
        set {
            guard isAvailable else { return }
            withMutation(keyPath: \.downloadsAutomatically) {
                controller.updater.automaticallyDownloadsUpdates = newValue
            }
        }
    }
}
