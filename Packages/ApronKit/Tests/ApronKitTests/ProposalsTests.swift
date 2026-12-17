import Foundation
import XCTest
@testable import ApronKit

/// `proposals.json` holds an email address with each proposal, so an expired one leaves the disk,
/// not only the lookups.
@MainActor
final class ProposalsTests: XCTestCase {
    func testAnExpiredProposalIsDeletedFromDiskAtTheNextLoad() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "proposals-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let start = Date(timeIntervalSince1970: 1_000_000)
        let server = UUID()
        let proposals = Proposals(directory: directory, now: start)
        proposals.remember(Proposal(kind: .signIn, server: server, state: "old", email: "ada@chat.example", expires: start + 60), now: start)
        let file = directory.appending(path: "proposals.json")
        XCTAssertTrue(try String(contentsOf: file, encoding: .utf8).contains("ada@chat.example"))

        let later = Proposals(directory: directory, now: start + 61)
        XCTAssertNil(later.find("old", now: start + 61))
        XCTAssertFalse(try String(contentsOf: file, encoding: .utf8).contains("ada@chat.example"), "the address leaves the disk once expired")
    }
}
