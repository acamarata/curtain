import Foundation
import XCTest

@testable import CurtainCore

/// `flock` locks belong to the open file description, so two claims inside one test
/// process conflict exactly as two separate processes would.
final class SingleInstanceTests: XCTestCase {
    private var lockURL: URL!

    override func setUp() {
        lockURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("curtain-lock-\(UUID().uuidString)/instance.lock")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: lockURL.deletingLastPathComponent())
    }

    func testFirstCopyIsPrimaryAndRecordsItsPID() throws {
        XCTAssertEqual(SingleInstance.claim(lockURL: lockURL, supervised: false), .primary(evictedPrevious: false))
        XCTAssertEqual(try String(contentsOf: lockURL, encoding: .utf8), "\(getpid())")
    }

    func testSecondUnsupervisedCopyYieldsWithoutTerminatingAnything() {
        _ = SingleInstance.claim(lockURL: lockURL, supervised: false)
        let role = SingleInstance.claim(lockURL: lockURL, supervised: false) { _ in
            XCTFail("an unsupervised copy must never terminate the holder")
        }
        guard case .yield(let age) = role else { return XCTFail("expected yield, got \(role)") }
        XCTAssertLessThan(age, 5)
    }

    func testSupervisedCopyEvictsTheHolder() {
        try? FileManager.default.createDirectory(
            at: lockURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let holder = open(lockURL.path, O_RDWR | O_CREAT, 0o600)
        XCTAssertEqual(flock(holder, LOCK_EX | LOCK_NB), 0)
        _ = "4242".withCString { pwrite(holder, $0, 4, 0) }

        var terminated: [pid_t] = []
        let role = SingleInstance.claim(lockURL: lockURL, supervised: true) {
            terminated.append($0)
            close(holder)  // the evicted process exiting releases its lock
        }
        XCTAssertEqual(role, .primary(evictedPrevious: true))
        XCTAssertEqual(terminated, [4242])
    }

    func testAgentStartStaysOutOnlyWhenNothingElseAsksForIt() {
        func stayOut(
            supervised: Bool = true, evicted: Bool = false, opensAtLogin: Bool = false, clean: Bool = true
        ) -> Bool {
            SingleInstance.shouldStayOut(
                supervised: supervised, evictedPrevious: evicted, opensAtLogin: opensAtLogin,
                lastExitClean: clean)
        }
        XCTAssertTrue(stayOut())
        XCTAssertFalse(stayOut(supervised: false), "the user started this copy")
        XCTAssertFalse(stayOut(evicted: true), "it replaced a running copy")
        XCTAssertFalse(stayOut(opensAtLogin: true))
        XCTAssertFalse(stayOut(clean: false), "crash relaunch")
    }

    func testSupervisedDetectionUsesTheLaunchdLabel() {
        XCTAssertTrue(
            SingleInstance.isSupervised(environment: ["XPC_SERVICE_NAME": "io.acamarata.curtain.supervisor"]))
        XCTAssertFalse(
            SingleInstance.isSupervised(
                environment: ["XPC_SERVICE_NAME": "application.io.acamarata.curtain.1.2"]))
        XCTAssertFalse(SingleInstance.isSupervised(environment: [:]))
    }
}
