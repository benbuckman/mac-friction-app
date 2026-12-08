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

    func testSignatureCheck() {
        // The tests run inside a Friction build. On the developer's Mac it's signed by the team.
        // In CI it's signed ad hoc, so only the rejections are checked there.
        if ProcessInfo.processInfo.environment["FRICTION_CI"] == nil {
            XCTAssertTrue(UpdateLogic.isSignedByTeam(appAt: Bundle.main.bundleURL))
        } else {
            XCTAssertFalse(UpdateLogic.isSignedByTeam(appAt: Bundle.main.bundleURL), "an ad hoc build isn't signed by the team")
        }
        XCTAssertFalse(UpdateLogic.isSignedByTeam(appAt: URL(fileURLWithPath: "/System/Applications/Calculator.app")))
    }
}
