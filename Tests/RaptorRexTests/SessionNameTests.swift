import Foundation
import XCTest
@testable import RaptorRex

final class SessionNameTests: XCTestCase {
    func testSessionNameReadsTheCheckout() throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("raptor-name-\(UUID().uuidString)")
            .resolvingSymlinksInPath().path
        let repo = root + "/lendtracker"
        defer { try? FileManager.default.removeItem(atPath: root) }
        try FileManager.default.createDirectory(atPath: repo + "/sub", withIntermediateDirectories: true)
        func git(_ args: String...) throws {
            let r = try Rex.runCmd(dir: repo, timeout: 15, name: "git", args: ["-c", "user.name=t", "-c", "user.email=t@t"] + args)
            XCTAssertEqual(r.code, 0, r.stderr)
        }
        try git("init", "-q", "-b", "main")
        try git("commit", "-q", "--allow-empty", "-m", "init")
        try git("worktree", "add", "-q", "-b", "gnat", root + "/lendtracker.gnat")
        XCTAssertEqual(Rex.sessionName("", repo + "/sub"), "lendtracker-main")
        XCTAssertEqual(Rex.sessionName("", root + "/lendtracker.gnat"), "lendtracker-gnat")
        XCTAssertEqual(Rex.sessionName("", root), (root as NSString).lastPathComponent)
    }
}
