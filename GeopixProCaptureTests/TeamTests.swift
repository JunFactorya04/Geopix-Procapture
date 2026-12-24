import XCTest
@testable import GeopixProCapture

/// Invitation and router rules. TeamLab/check.sh covers malformed links and lost replies.
final class TeamTests: XCTestCase {
    private func session() -> TeamSession { TeamSession(name: "Taipei", end: Date().addingTimeInterval(3600)) }

    func testInvitationCarriesNoSecret() throws {
        let member = try session().make("Minh", occupied: [])
        for text in [member.invite.message, member.invite.publicLink, member.invite.link, member.invite.code] {
            XCTAssertFalse(text.contains(member.key))
            XCTAssertFalse(text.contains("Minh"))
            XCTAssertEqual(try TeamInvite.parse(text), member.invite)
        }
        XCTAssertThrowsError(try TeamInvite.parse(member.invite.link, now: member.invite.end))
        XCTAssertThrowsError(try TeamInvite.parse(member.invite.publicLink.replacingOccurrences(of: "geopix.tw", with: "geopix.tw.fake")))
    }

    func testIsolationTestBelongsToOneRouter() throws {
        var account = TeamAccount()
        account.verified = true
        XCTAssertFalse(account.verified, "no router yet")
        account.pin = "aa"
        account.verified = true
        XCTAssertTrue(account.verified)
        account = try JSONDecoder().decode(TeamAccount.self, from: JSONEncoder().encode(account))
        XCTAssertTrue(account.verified)
        account.pin = "bb"
        XCTAssertFalse(account.verified)
    }

    func testRemovingOneGuestKeepsTheOthers() async throws {
        let router = TeamRouter(api: TeamDemo())
        var shoot = session()
        for name in ["A", "B"] {
            let member = try shoot.make(name, occupied: [])
            shoot.members.append(member)
            try await router.issue(member)
        }
        try await router.issue(shoot.members[0]) // asking twice adds nothing
        var rows = try await router.inspect()
        XCTAssertEqual(rows.count, 3)
        try await router.revoke(shoot.members[0])
        rows = try await router.inspect()
        XCTAssertFalse(router.matches(shoot.members[0], rows))
        XCTAssertTrue(router.matches(shoot.members[1], rows))
        XCTAssertTrue(rows.contains { $0["comment"] == "GPX-OWNER" })
    }
}
