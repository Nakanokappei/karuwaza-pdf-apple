import PDFKit
import XCTest
@testable import KaruwazaPDF

/// What Find matches: the spaces PDFKit reads from the layout of Japanese text do not hide a word,
/// while the spaces between English words still count.
@MainActor
final class FindTextTests: XCTestCase {
    /// The parts of `original` that Find shows for `query`.
    private func found(_ query: String, in original: String) -> [String] {
        FindableText(original).ranges(of: FindableText(query)).map { (original as NSString).substring(with: $0) }
    }

    /// The gap beside a number, letter-spaced headings and line breaks do not matter, whether or
    /// not they are typed, and the match covers them.
    func testSpacesBesideJapaneseAreIgnored() {
        XCTAssertEqual(found("令和7年", in: "（令和 7 年中）"), ["令和 7 年"])
        XCTAssertEqual(found("令和 7年", in: "令和7年と令和 7 年"), ["令和7年", "令和 7 年"])
        XCTAssertEqual(found("58万円", in: "見積額が 58 万円以下"), ["58 万円"])
        XCTAssertEqual(found("確定申告", in: "確 定 申 告、確定\n申告"), ["確 定 申 告", "確定\n申告"])
    }

    /// Between other characters a space or line break is a space, and no space is none.
    func testSpacesBetweenEnglishWordsCount() {
        XCTAssertEqual(found("therapist", in: "the rapist"), [])
        XCTAssertEqual(found("the rapist", in: "therapist"), [])
        XCTAssertEqual(found("ease of use", in: "Ease of\nUse"), ["Ease of\nUse"])
        XCTAssertEqual(found("12", in: "1 2"), [], "two numbers side by side are not one")
    }

    /// Full and half width, upper and lower case, and joined letters are the same.
    func testWidthAndCaseAreIgnored() {
        XCTAssertEqual(found("令和7年", in: "令和７年"), ["令和７年"])
        XCTAssertEqual(found("ＰＤＦ", in: "pdf"), ["pdf"])
        XCTAssertEqual(found("office", in: "o\u{FB03}ce"), ["o\u{FB03}ce"])
    }

    /// Characters of two UTF-16 units do not shift the place of a match behind them.
    func testPlacesAreCountedInTheOriginalText() {
        XCTAssertEqual(found("令和7", in: "𠮷 野 😀 令和 7"), ["令和 7"])
        XCTAssertEqual(found("𠮷野", in: "𠮷 野"), ["𠮷 野"])
    }

    func testNothingToLookFor() {
        XCTAssertEqual(found(" \n", in: "a b"), [])
        XCTAssertEqual(found("a", in: ""), [])
    }

    /// On a page: the match is the text with its spaces, on its own page.
    func testFindOnAPage() throws {
        let document = Fixtures.document(pages: [
            { Fixtures.drawText("apple", in: $0) },
            { Fixtures.drawText("令和 7 年", in: $0) },
        ])
        let (model, _) = Fixtures.model(for: document)
        model.findText = "令和7年"
        model.find()
        XCTAssertEqual(model.findMatches.count, 1)
        let match = try XCTUnwrap(model.findMatches.first)
        XCTAssertEqual(match.string, "令和 7 年")
        XCTAssertEqual(match.pages, [document.page(at: 1)])
    }
}
