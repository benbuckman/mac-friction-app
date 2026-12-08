import XCTest
@testable import Friction

final class BlockMatcherTests: XCTestCase {
    private func match(_ title: String, _ marker: String = "🛑") -> BlockMatcher.Match? {
        BlockMatcher.match(title: title, marker: marker)
    }

    func testStopSignWithKind() {
        XCTAssertEqual(match("🛑 🏃 Run"), .init(kind: .run, label: "🏃 Run"))
        XCTAssertEqual(match("🛑🧘 Sit")?.kind, .meditation)
        XCTAssertEqual(match("🛑 🏋️ Lift")?.kind, .lift)
    }

    func testStopSignAloneIsAGeneralBlock() {
        XCTAssertEqual(match("🛑 Off the computer"), .init(kind: nil, label: "Off the computer"))
        XCTAssertEqual(match("🛑"), .init(kind: nil, label: ""))
    }

    func testIgnoresVariationMarkerGenderAndSkinTone() {
        XCTAssertNotNil(match("🛑\u{FE0F} Run"))
        XCTAssertNotNil(match("🛑 Run", "🛑\u{FE0F}"))
        XCTAssertEqual(match("🛑 🧘🏽‍♀️ Sit")?.kind, .meditation)
        XCTAssertEqual(match("🛑 🏃‍♂️ Run")?.kind, .run)
    }

    func testLeadingSpacesInTheTitle() {
        XCTAssertNotNil(match("   🛑 Run"))
    }

    func testMarkerMustStartTheTitle() {
        XCTAssertNil(match("Run 🛑"))
        XCTAssertNil(match("🏃 Turkey Trot"))
        XCTAssertNil(match("Lunch"))
    }

    func testTextKeyword() {
        XCTAssertEqual(match("Block: 🚴 ride", "block")?.kind, nil, "the kind must come right after the marker")
        XCTAssertNotNil(match("BLOCK ride", "block"))
        XCTAssertNotNil(match("[F] run", "[F]"))
        XCTAssertEqual(match("block 🚴 ride", "block")?.kind, .ride)
    }

    func testTextKeywordEndsAtAWordBoundary() {
        XCTAssertNil(match("Blockchain call", "block"))
        XCTAssertNotNil(match("Block-time", "block"))
    }

    func testEmptyMarkerMatchesNothing() {
        XCTAssertNil(match("🛑 Run", ""))
        XCTAssertNil(match("🛑 Run", "   "))
    }

    // Kinds: several emoji and words per kind.

    func testEveryEmojiInTheLists() {
        XCTAssertEqual(match("🛑 🚲 Commute")?.kind, .ride)
        XCTAssertEqual(match("🛑 💪🏽 Upper body")?.kind, .lift)
        XCTAssertEqual(match("🛑 🙆 Morning")?.kind, .yoga)
        XCTAssertEqual(match("🛑 🪷 Sit")?.kind, .meditation)
    }

    func testWordsAfterTheMarker() {
        XCTAssertEqual(match("🛑 Run along the river")?.kind, .run)
        XCTAssertEqual(match("🛑 bike")?.kind, .ride)
        XCTAssertEqual(match("🛑 GYM: legs")?.kind, .lift)
        XCTAssertEqual(match("🛑 strength")?.kind, .lift)
        XCTAssertEqual(match("🛑 Stretch")?.kind, .yoga)
        XCTAssertEqual(match("🛑 meditate")?.kind, .meditation)
    }

    func testWordsMatchOnlyAsWholeWords() {
        XCTAssertNil(match("🛑 Running errands")?.kind)
        XCTAssertNil(match("🛑 Gymnastics meet")?.kind)
        XCTAssertNil(match("🛑 Off the computer")?.kind)
    }
}
