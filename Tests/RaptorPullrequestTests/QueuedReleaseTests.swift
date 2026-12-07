import XCTest
import RaptorRex
@testable import RaptorPullrequest

/// Deferred selection for a Rex action whose app waits on it: Open saves the
/// destination without selecting or releasing; only releaseQueued, carrying the
/// same durable IDs, releases the setup runner.
final class QueuedReleaseTests: XCTestCase {
    func testDeferredOpenReleasesOnlyOnMatchingQueuedConfirmation() throws {
        for target in ["session", "tab"] {
            subtest(target) {
                let env = TestEnv()
                defer { env.restore() }
                let (repo, path) = try fixture(env)
                _ = try Pullrequest.prepare(repo: repo, input: "42")
                let ctx = Ctx(session: "s1", client: "client")
                let opened = try Pullrequest.open(path: path, target: target, ctx: ctx, select: false)
                XCTAssertEqual(opened.sessionID, "s1")
                XCTAssertEqual(opened.windowID, "w1")
                XCTAssertEqual(opened.blockID, "b1")
                XCTAssertFalse(try RaptorPullrequest.load(path).released, "released before the selection was queued")

                // Interrupted before the queue: a retry reuses the destination.
                let retry = try Pullrequest.open(path: path, target: target, ctx: ctx, select: false)
                XCTAssertEqual(retry, opened)
                XCTAssertFalse(try RaptorPullrequest.load(path).released)

                var wrong = opened
                wrong.windowID = "w2"
                XCTAssertThrowsError(try Pullrequest.releaseQueued(path: path, target: target, result: wrong, ctx: ctx))
                XCTAssertThrowsError(try Pullrequest.releaseQueued(path: path, target: target == "tab" ? "session" : "tab",
                                                                   result: opened, ctx: ctx))
                XCTAssertFalse(try RaptorPullrequest.load(path).released, "a mismatched confirmation released setup")

                try Pullrequest.releaseQueued(path: path, target: target, result: opened, ctx: ctx)
                XCTAssertTrue(try RaptorPullrequest.load(path).released)
                let calls = try readLog(env)
                XCTAssertEqual(calls.components(separatedBy: "\n").filter {
                    $0.hasPrefix("rex new ") || $0.hasPrefix("rex window new ")
                }.count, 1, "retry recreated the destination: \(calls)")
                XCTAssertFalse(calls.contains("rex -C "), "the backend selected the waiting client: \(calls)")
            }
        }
    }
}
