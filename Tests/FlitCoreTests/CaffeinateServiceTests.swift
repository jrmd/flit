import Foundation
import Testing
@testable import FlitCore

private final class MockPowerAssertionBackend: PowerAssertionBackend, @unchecked Sendable {
    private let lock = NSLock()
    private var nextID: UInt32 = 1
    private var active: [UInt32: (type: String, name: String)] = [:]
    private var released: [UInt32] = []

    var activeCount: Int { lock.withLock { active.count } }
    var activeTypes: [String] { lock.withLock { active.values.map(\.type).sorted() } }
    var releasedIDs: [UInt32] { lock.withLock { released } }

    func createAssertion(type: String, name: String) throws -> UInt32 {
        lock.withLock {
            let id = nextID
            nextID += 1
            active[id] = (type, name)
            return id
        }
    }

    func releaseAssertion(id: UInt32) {
        lock.withLock {
            active.removeValue(forKey: id)
            released.append(id)
        }
    }
}

private final class MutableClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(_ start: Date) { self.current = start }

    var now: Date { lock.withLock { current } }
    func advance(by seconds: TimeInterval) { lock.withLock { current = current.addingTimeInterval(seconds) } }
}

@Suite("CaffeinateService")
struct CaffeinateServiceTests {
    @Test("Start, remaining status, Stop-first ordering, and stop release all assertions")
    func startStatusStopLifecycle() async throws {
        let backend = MockPowerAssertionBackend()
        let baseDate = Date(timeIntervalSince1970: 1_700_000_000)
        let clock = MutableClock(baseDate)

        let service = CaffeinateService(
            backend: backend,
            assertionName: "Flit Test",
            nowProvider: { clock.now }
        )

        let initialStatus = await service.status()
        #expect(initialStatus.isActive == false)
        #expect(backend.activeCount == 0)

        let duration = CaffeinateDuration(id: "30m", title: "30 minutes", seconds: 1_800)
        let started = try await service.start(duration: duration)
        #expect(started.isActive == true)
        #expect(started.endsAt == baseDate.addingTimeInterval(1_800))
        #expect(started.remainingSeconds(relativeTo: clock.now) == 1_800)
        #expect(backend.activeCount == 2)
        #expect(backend.activeTypes == [
            CaffeinateService.preventDisplaySleepType,
            CaffeinateService.preventSystemSleepType,
        ])

        clock.advance(by: 600)
        let remaining = started.remainingSeconds(relativeTo: clock.now)
        #expect(remaining == 1_200)

        // When active, Stop target must appear first.
        let action = service.actions()[0]
        let targets = await service.targets(for: action, query: "")
        #expect(targets.first?.title == "Stop")

        let stopped = await service.stop()
        #expect(stopped.isActive == false)
        #expect(backend.activeCount == 0)
        #expect(backend.releasedIDs.count == 2)
    }

    @Test("Timed session auto-expires and releases assertions")
    func timedAutoExpiration() async throws {
        let backend = MockPowerAssertionBackend()
        let service = CaffeinateService(
            backend: backend,
            assertionName: "Flit Expiry Test",
            sleepHandler: { _ in
                try await Task.sleep(for: .milliseconds(40))
            }
        )

        let started = try await service.start(duration: CaffeinateDuration(id: "short", title: "Short", seconds: 10))
        #expect(started.isActive == true)
        #expect(backend.activeCount == 2)

        let deadline = ContinuousClock.now + .seconds(1)
        var current = await service.status()
        while current.isActive && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
            current = await service.status()
        }

        #expect(current.isActive == false)
        #expect(backend.activeCount == 0)
    }
}
