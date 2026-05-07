@testable import Nusto
import Foundation

@MainActor
final class FakeHeartbeatClock: HeartbeatClock {
    private(set) var fakeNow: Date = Date(timeIntervalSince1970: 0)
    private var pending: [(deadline: TimeInterval, continuation: CheckedContinuation<Void, Never>)] = []

    func now() -> Date { fakeNow }

    func sleep(seconds: TimeInterval) async {
        await withCheckedContinuation { (cc: CheckedContinuation<Void, Never>) in
            pending.append((deadline: fakeNow.timeIntervalSince1970 + max(0, seconds), continuation: cc))
        }
    }

    /// Advances fake time by `seconds`. Resumes any sleep whose deadline is at or before the new time.
    func advance(by seconds: TimeInterval) {
        fakeNow = fakeNow.addingTimeInterval(seconds)
        let nowTS = fakeNow.timeIntervalSince1970
        var stillPending: [(deadline: TimeInterval, continuation: CheckedContinuation<Void, Never>)] = []
        for sleeper in pending {
            if sleeper.deadline <= nowTS {
                sleeper.continuation.resume()
            } else {
                stillPending.append(sleeper)
            }
        }
        pending = stillPending
    }
}
