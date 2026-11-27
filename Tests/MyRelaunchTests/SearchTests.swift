import XCTest
@testable import MyRelaunch

final class SearchTests: XCTestCase {
    func testPrefixRanksBeforeWordAndSubstringMatches() {
        let apps = [makeApp("system", name: "System Settings"), makeApp("settings", name: "Settings"), makeApp("other", name: "PreferencesSettings")]
        XCTAssertEqual(Search.rank("settings", in: apps).map(\.id), ["settings", "system", "other"])
    }

    func testInitialsMatchWords() {
        let apps = [makeApp("code", name: "Visual Studio Code"), makeApp("calendar", name: "Calendar")]
        XCTAssertEqual(Search.rank("vsc", in: apps).map(\.id), ["code"])
    }

    func testDiacriticsWidthAndWhitespaceAreFolded() {
        let apps = [makeApp("cafe", name: "Café"), makeApp("safari", name: "Ｓａｆａｒｉ")]
        XCTAssertEqual(Search.rank(" cafe ", in: apps).first?.id, "cafe")
        XCTAssertEqual(Search.rank("safari", in: apps).first?.id, "safari")
    }

    func testSubsequenceRequiresThreeCharacters() {
        let apps = [makeApp("safari", name: "Safari")]
        XCTAssertTrue(Search.rank("sf", in: apps).isEmpty)
        XCTAssertEqual(Search.rank("safri", in: apps).first?.id, "safari")
    }

    func testEmptyQueryReturnsNoResults() {
        XCTAssertTrue(Search.rank("   ", in: [makeApp("a")]).isEmpty)
    }
}
