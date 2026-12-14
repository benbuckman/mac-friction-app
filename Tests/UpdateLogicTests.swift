import XCTest
@testable import Friction

final class UpdateLogicTests: XCTestCase {
    func testNewestBuildAmongReleases() {
        let json = Data("""
        [{"tagName":"friction-20261208.1945"},{"tagName":"friction-20261209.0101"},
         {"tagName":"lifting-v3"},{"tagName":"friction-notes"},{"tagName":"friction-20261101.2359"}]
        """.utf8)
        XCTAssertEqual(UpdateLogic.newestBuild(inReleaseList: json), "20261209.0101")
        XCTAssertNil(UpdateLogic.newestBuild(inReleaseList: Data("[]".utf8)))
        XCTAssertNil(UpdateLogic.newestBuild(inReleaseList: Data("not json".utf8)))
    }

    func testReleasesFromGitHubAPI() {
        let json = Data("""
        [{"tag_name":"friction-20261209.0101","assets":[
            {"name":"Friction-20261209.0101-no-icloud.zip","browser_download_url":"https://example.com/a.zip"},
            {"name":"install-friction.sh","browser_download_url":"https://example.com/i.sh"}]},
         {"tag_name":"v1.0","assets":[]},
         {"tag_name":"friction-draft","assets":[]}]
        """.utf8)
        let releases = UpdateLogic.releases(fromAPI: json)
        XCTAssertEqual(Array(releases.keys), ["20261209.0101"])
        XCTAssertEqual(releases["20261209.0101"]?["Friction-20261209.0101-no-icloud.zip"]?.absoluteString, "https://example.com/a.zip")
        XCTAssertEqual(UpdateLogic.releases(fromAPI: Data("{}".utf8)), [:])
    }

    func testUpdateSource() {
        XCTAssertEqual(UpdateSource.parse(nil), .none)
        XCTAssertEqual(UpdateSource.parse("  "), .none)
        XCTAssertEqual(UpdateSource.parse("someone/their-builds"), .gitHub(repo: "someone/their-builds"))
        XCTAssertEqual(UpdateSource.parse("https://example.com/friction/latest.json"),
                       .manifest(URL(string: "https://example.com/friction/latest.json")!))
        XCTAssertEqual(UpdateSource.parse("http://example.com/latest.json"), .none, "only https")
        XCTAssertEqual(UpdateSource.parse("not a repo"), .none)
    }

    func testReleasesFromManifest() {
        let json = Data("""
        {"build": "20261214.0224", "files": {"Friction-20261214.0224-no-icloud.zip": "https://example.com/a.zip"}}
        """.utf8)
        let releases = UpdateLogic.releases(fromManifest: json)
        XCTAssertEqual(releases["20261214.0224"]?["Friction-20261214.0224-no-icloud.zip"]?.absoluteString, "https://example.com/a.zip")
        XCTAssertEqual(UpdateLogic.releases(fromManifest: Data(#"{"build": "latest", "files": {}}"#.utf8)), [:])
    }

    func testIsNewer() {
        XCTAssertTrue(UpdateLogic.isNewer("20261209.0101", than: "20261208.1945"))
        XCTAssertFalse(UpdateLogic.isNewer("20261208.1945", than: "20261208.1945"))
        XCTAssertFalse(UpdateLogic.isNewer("20261208.1945", than: "20261209.0101"))
        XCTAssertTrue(UpdateLogic.isNewer("20261208.1945", than: "1"), "a build without a stamp counts as older")
        XCTAssertFalse(UpdateLogic.isNewer("latest", than: "20261208.1945"))
    }

    func testAssetNames() {
        XCTAssertEqual(UpdateLogic.assetName(build: "20261208.1945", sharedBudget: true), "Friction-20261208.1945-with-icloud.zip")
        XCTAssertEqual(UpdateLogic.assetName(build: "20261208.1945", sharedBudget: false), "Friction-20261208.1945-no-icloud.zip")
    }

    func testSignatureCheck() throws {
        // The tests run inside a Friction build. On the developer's Mac it's signed by the team.
        // In CI it's signed ad hoc, so only the rejections are checked there.
        let here = Bundle.main.bundleURL
        let bundleID = Bundle.main.bundleIdentifier ?? ""
        if ProcessInfo.processInfo.environment["FRICTION_CI"] == nil {
            let team = try XCTUnwrap(UpdateLogic.ownTeamID(), "a developer's build is signed by a team")
            XCTAssertTrue(UpdateLogic.isSigned(appAt: here, byTeam: team, bundleID: bundleID))
            XCTAssertFalse(UpdateLogic.isSigned(appAt: here, byTeam: "ABCDE12345", bundleID: bundleID), "another team")
            XCTAssertFalse(UpdateLogic.isSigned(appAt: here, byTeam: team, bundleID: "com.example.other"), "another app")
            let calculator = URL(fileURLWithPath: "/System/Applications/Calculator.app")
            XCTAssertFalse(UpdateLogic.isSigned(appAt: calculator, byTeam: team, bundleID: bundleID))
        } else {
            XCTAssertNil(UpdateLogic.ownTeamID(), "an ad hoc build has no team")
        }
        XCTAssertFalse(UpdateLogic.isSigned(appAt: here, byTeam: "A\" or anchor apple", bundleID: bundleID), "odd characters are refused")
    }
}
