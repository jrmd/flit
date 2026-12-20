import Foundation
import Observation

#if canImport(Sparkle)
import Combine
import Sparkle
#endif

/// Wraps Sparkle 2's `SPUStandardUpdaterController` with a clean `@Observable` API.
/// Falls back to a no-op stub when built via SwiftPM without the Sparkle dependency.
@MainActor
@Observable
public final class UpdateController {
    public private(set) var canCheckForUpdates: Bool = false
    public private(set) var lastUpdateCheckDate: Date?

    public var automaticallyChecksForUpdates: Bool {
        didSet {
            #if canImport(Sparkle)
            if controller.updater.automaticallyChecksForUpdates != automaticallyChecksForUpdates {
                controller.updater.automaticallyChecksForUpdates = automaticallyChecksForUpdates
            }
            #endif
        }
    }

    public var isSparkleAvailable: Bool {
        #if canImport(Sparkle)
        true
        #else
        false
        #endif
    }

    #if canImport(Sparkle)
    private let controller: SPUStandardUpdaterController
    private var observations = Set<AnyCancellable>()
    #endif

    public init() {
        #if canImport(Sparkle)
        #if DEBUG
        let shouldStart = false
        #else
        let shouldStart = true
        #endif
        let controller = SPUStandardUpdaterController(
            startingUpdater: shouldStart,
            updaterDelegate: nil,
            userDriverDelegate: nil
        )
        self.controller = controller
        self.automaticallyChecksForUpdates = controller.updater.automaticallyChecksForUpdates
        self.canCheckForUpdates = controller.updater.canCheckForUpdates
        self.lastUpdateCheckDate = controller.updater.lastUpdateCheckDate

        controller.updater.publisher(for: \.canCheckForUpdates)
            .receive(on: RunLoop.main)
            .sink { [weak self] value in
                self?.canCheckForUpdates = value
            }
            .store(in: &observations)

        controller.updater.publisher(for: \.lastUpdateCheckDate)
            .receive(on: RunLoop.main)
            .sink { [weak self] value in
                self?.lastUpdateCheckDate = value
            }
            .store(in: &observations)

        controller.updater.publisher(for: \.automaticallyChecksForUpdates)
            .receive(on: RunLoop.main)
            .sink { [weak self] value in
                if let self, self.automaticallyChecksForUpdates != value {
                    self.automaticallyChecksForUpdates = value
                }
            }
            .store(in: &observations)
        #else
        self.automaticallyChecksForUpdates = false
        #endif
    }

    public func checkForUpdates() {
        #if canImport(Sparkle)
        controller.checkForUpdates(nil)
        #endif
    }
}
