import CoreImage
import CoreImage.CIFilterBuiltins
import ImageIO
import PDFKit
import UniformTypeIdentifiers
import XCTest
@testable import KaruwazaPDF

/// OCR sets a page's picture right, reads it with its structure, and writes what it read as
/// plain text or Markdown, or into the PDF. The pictures are really read with Vision here.
@MainActor
final class OCRTests: XCTestCase {
    private static let size = CGSize(width: 1240, height: 1754)
    private static let japanese = ["ja-JP", "en-US"]

    /// A scanned page: a title, two lines of text, a list, a table with rules, and a last line.
    private static func page() -> CGImage {
        let context = CGContext.paper(width: Int(size.width), height: Int(size.height))!
        func write(_ text: String, x: CGFloat, y: CGFloat, size: CGFloat = 28) {
            let font = CTFontCreateWithName("HiraginoSans-W3" as CFString, size, nil)
            context.textPosition = CGPoint(x: x, y: y)
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(
                string: text, attributes: [.init(kCTFontAttributeName as String): font])), context)
        }
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        write("四半期の売上報告", x: 110, y: 1580, size: 56)
        write("この報告書では、第三四半期の売上と今後の見通しについてまとめる。全体と", x: 110, y: 1480)
        write("して前年を上回り、とくに海外の伸びが大きかった。", x: 110, y: 1435)
        write("・在庫の管理", x: 130, y: 1330)
        write("・人員の不足", x: 130, y: 1280)
        write("・価格の見直し", x: 130, y: 1230)
        for (row, cells) in [["商品", "数量", "金額"], ["りんご", "12", "1,200"], ["みかん", "30", "2,400"]].enumerated() {
            for (column, cell) in cells.enumerated() {
                write(cell, x: 130 + CGFloat(column) * 320, y: 1085 - CGFloat(row) * 62)
            }
        }
        context.setLineWidth(2)
        for row in 0...3 { context.stroke(CGRect(x: 110, y: 1130 - CGFloat(row) * 62, width: 960, height: 0)) }
        for column in 0...3 { context.stroke(CGRect(x: 110 + CGFloat(column) * 320, y: 944, width: 0, height: 186)) }
        write("以上の表は税込みの金額である。最後に、来期の計画を付録に示すので参照。", x: 110, y: 800)
        write("計画は三つの段階に分けて進め、それぞれの担当者が毎月の結果を報告する。", x: 110, y: 700)
        return context.makeImage()!
    }

    private static func image(_ output: CIImage) -> CGImage {
        CIContext().createCGImage(output, from: output.extent.integral)!
    }

    /// The page read after straightening, and how many changes that took.
    private func read(_ picture: CGImage, areas: [OCRArea] = [], straightening: Straightening = Straightening()) async throws
        -> (page: OCRPage, steps: Int) {
        let straightened = PageStraightening.straighten(picture, straightening, languages: Self.japanese)
        return (try await OCRReading.read(straightened, areas: areas, languages: Self.japanese), straightened.steps.count)
    }

    /// The picture reads as the level page does, and its last line lands where it is on the picture
    /// as it was, given there in shares of the picture.
    private func assertReads(_ picture: CGImage, lastLineAt expected: (start: CGPoint, end: CGPoint),
                             line: UInt = #line) async throws {
        let (page, steps) = try await read(picture)
        let text = OCRTextFormat.plainText.text(of: page.blocks)
        XCTAssertGreaterThan(steps, 0, "something was set right", line: line)
        XCTAssertTrue(text.contains("売上と今後の見通しについてまとめる"), text, line: line)
        XCTAssertTrue(text.contains("海外の伸びが大きかった"), text, line: line)
        let last = try XCTUnwrap(page.lines.first { $0.text.contains("段階に分けて") }, line: line)
        XCTAssertEqual(last.corners.bottomLeft.x, expected.start.x, accuracy: 0.025, line: line)
        XCTAssertEqual(last.corners.bottomLeft.y, expected.start.y, accuracy: 0.025, line: line)
        XCTAssertEqual(last.corners.bottomRight.x, expected.end.x, accuracy: 0.025, line: line)
        XCTAssertEqual(last.corners.bottomRight.y, expected.end.y, accuracy: 0.025, line: line)
    }

    /// Where the last line starts and ends on the level page, in pixels.
    private static let lastLine = (start: CGPoint(x: 112, y: 697), end: CGPoint(x: 1060, y: 697))

    // MARK: Straightening

    func testALevelScanIsLeftAsItIs() async throws {
        let picture = Self.page()
        XCTAssertEqual(PageStraightening.straighten(picture, Straightening(), languages: Self.japanese).steps, [])
    }

    func testATurnedAndSlopingPageIsReadAndItsTextPlacedWhereItWas() async throws {
        // A quarter, a half and three quarters, each with some slope as well.
        for degrees in [4.0, 93, 177, 268] {
            let turn = CGAffineTransform(rotationAngle: degrees * .pi / 180)
            let turned = CIImage(cgImage: Self.page()).transformed(by: turn)
            let extent = turned.extent.integral
            func share(_ point: CGPoint) -> CGPoint {
                let moved = point.applying(turn)
                return CGPoint(x: (moved.x - extent.minX) / extent.width, y: (moved.y - extent.minY) / extent.height)
            }
            try await assertReads(Self.image(turned.composited(over: .white).cropped(to: extent)),
                                  lastLineAt: (share(Self.lastLine.start), share(Self.lastLine.end)))
        }
    }

    func testAPhotographedSheetLosesItsPerspective() async throws {
        let table = CGRect(x: 0, y: 0, width: 2000, height: 2500)
        let sheet = Corners(topLeft: CGPoint(x: 520 / 2000.0, y: 2300 / 2500.0), topRight: CGPoint(x: 1480 / 2000.0, y: 2260 / 2500.0),
                            bottomLeft: CGPoint(x: 240 / 2000.0, y: 300 / 2500.0), bottomRight: CGPoint(x: 1800 / 2000.0, y: 240 / 2500.0))
        let filter = CIFilter.perspectiveTransform()
        filter.inputImage = CIImage(cgImage: Self.page())
        func pixels(_ point: CGPoint) -> CGPoint { CGPoint(x: point.x * table.width, y: point.y * table.height) }
        (filter.topLeft, filter.topRight) = (pixels(sheet.topLeft), pixels(sheet.topRight))
        (filter.bottomLeft, filter.bottomRight) = (pixels(sheet.bottomLeft), pixels(sheet.bottomRight))
        let photo = Self.image(filter.outputImage!
            .composited(over: CIImage(color: CIColor(red: 0.35, green: 0.25, blue: 0.2))).cropped(to: table))
        let onPhoto = PictureMap(to: sheet)
        func share(_ point: CGPoint) -> CGPoint { onPhoto(CGPoint(x: point.x / Self.size.width, y: point.y / Self.size.height)) }
        try await assertReads(photo, lastLineAt: (share(Self.lastLine.start), share(Self.lastLine.end)))
    }

    /// How far the bent page rises above the level one at x, in pixels.
    private static func rise(_ x: CGFloat) -> CGFloat { let t = 2 * x / size.width - 1; return 35 - 70 * t * t }

    /// The page bent by moving narrow strips, as the page of an open book rises towards its middle.
    private static func bentPage() -> CGImage {
        let picture = CIImage(cgImage: page())
        var bent = CIImage.white.cropped(to: picture.extent)
        for x in stride(from: 0, to: size.width, by: 4) {
            bent = picture.cropped(to: CGRect(x: x, y: 0, width: 4, height: size.height))
                .transformed(by: CGAffineTransform(translationX: 0, y: rise(x + 2).rounded())).composited(over: bent)
        }
        return image(bent.cropped(to: picture.extent))
    }

    func testABentPageIsFlattenedAndItsTableRead() async throws {
        let image = Self.bentPage()
        func share(_ point: CGPoint) -> CGPoint {
            CGPoint(x: point.x / Self.size.width, y: (point.y + Self.rise(point.x)) / Self.size.height)
        }
        try await assertReads(image, lastLineAt: (share(Self.lastLine.start), share(Self.lastLine.end)))
        // The rows of the table stay together only on the flattened page.
        let area = OCRArea(box: CGRect(x: 0.05, y: 0.515, width: 0.9, height: 0.15), kind: .table)
        let table = try await read(image, areas: [area]).page.blocks
        XCTAssertEqual(table, [.table([["商品", "数量", "金額"], ["りんご", "12", "1,200"], ["みかん", "30", "2,400"]])])
    }

    func testOptionsTurnedOffChangeNothing() {
        let turned = Self.image(CIImage(cgImage: Self.page()).oriented(.left))
        XCTAssertEqual(PageStraightening.straighten(turned, .none).steps, [])
        var withoutDirection = Straightening()
        withoutDirection.correctsDirection = false
        XCTAssertEqual(PageStraightening.straighten(turned, withoutDirection, languages: Self.japanese).image.width, turned.width,
                       "the page stays on its side")
    }

    // MARK: Structure

    /// Vision tells the structure of a whole page only from macOS 26 on.
    func testAWholePageBecomesMarkdown() async throws {
        guard #available(macOS 26, *) else { throw XCTSkip("Vision's document reading is not there before macOS 26") }
        let page = try await read(Self.page()).page
        XCTAssertEqual(OCRTextFormat.markdown.text(of: page.blocks), """
        # 四半期の売上報告

        この報告書では、第三四半期の売上と今後の見通しについてまとめる。全体として前年を上回り、とくに海外の伸びが大きかった。

        - 在庫の管理
        - 人員の不足
        - 価格の見直し

        | 商品 | 数量 | 金額 |
        | --- | --- | --- |
        | りんご | 12 | 1,200 |
        | みかん | 30 | 2,400 |

        以上の表は税込みの金額である。最後に、来期の計画を付録に示すので参照。

        計画は三つの段階に分けて進め、それぞれの担当者が毎月の結果を報告する。
        """)
    }

    func testOnlyTheMarkedAreasAreReadInTheirOrder() async throws {
        let list = OCRArea(box: CGRect(x: 0.05, y: 0.69, width: 0.5, height: 0.09), kind: .list)
        let title = OCRArea(box: CGRect(x: 0.05, y: 0.88, width: 0.6, height: 0.07), kind: .text)
        let page = try await read(Self.page(), areas: [list, title]).page
        XCTAssertEqual(OCRTextFormat.plainText.text(of: page.blocks).replacingOccurrences(of: " ", with: ""),
                       "・在庫の管理\n・人員の不足\n・価格の見直し\n\n四半期の売上報告")
        let first = try XCTUnwrap(page.lines.first)
        XCTAssertEqual(first.normalizedBox.midY, 1340 / Self.size.height, accuracy: 0.01, "placed on the page, not in the area")
    }

    private func line(_ text: String, x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat = 0.02) -> RecognizedLine {
        RecognizedLine(text: text, normalizedBox: CGRect(x: x, y: y, width: width, height: height))
    }

    func testLinesBecomeParagraphsListsAndHeadingsWithoutVisionsHelp() {
        let blocks = OCRLayout.blocks(of: [
            line("Report", x: 0.1, y: 0.9, width: 0.3, height: 0.05),
            line("The first line runs on", x: 0.1, y: 0.80, width: 0.8),
            line("and ends here.", x: 0.1, y: 0.77, width: 0.3),
            line("Another paragraph.", x: 0.1, y: 0.70, width: 0.4),
            line("1. Plan", x: 0.12, y: 0.64, width: 0.2),
            line("2. Do", x: 0.12, y: 0.61, width: 0.2),
        ], aspectRatio: 0.7)
        XCTAssertEqual(blocks, [
            .heading("Report", level: 1), .paragraph("The first line runs on and ends here."), .paragraph("Another paragraph."),
            .list([OCRListItem(marker: "1.", text: "Plan"), OCRListItem(marker: "2.", text: "Do")]),
        ])
    }

    func testATableWithoutRulesIsToldByWhereItsTextStands() {
        let rows = OCRLayout.table(of: [
            line("Item", x: 0.1, y: 0.8, width: 0.1), line("Price", x: 0.7, y: 0.8, width: 0.1),
            line("Green apples", x: 0.1, y: 0.75, width: 0.3), line("120", x: 0.72, y: 0.752, width: 0.08),
            line("Pears", x: 0.1, y: 0.7, width: 0.1),
        ])
        XCTAssertEqual(rows, [["Item", "Price"], ["Green apples", "120"], ["Pears", ""]])
    }

    func testListItemsKeepTheirMarkersAndTakeUpTheirFurtherLines() {
        XCTAssertEqual(OCRLayout.listItems(of: [
            line("(1) Read the page", x: 0.1, y: 0.8, width: 0.4), line("twice", x: 0.13, y: 0.77, width: 0.1),
            line("(2) Save", x: 0.1, y: 0.74, width: 0.2),
        ]), [OCRListItem(marker: "(1)", text: "Read the page twice"), OCRListItem(marker: "(2)", text: "Save")])
        XCTAssertEqual(OCRLayout.listItem("3.14 is no item").marker, "")
        XCTAssertEqual(OCRLayout.listItem("１．計画").marker, "１．")
        XCTAssertEqual(OCRLayout.listItem("-5 degrees").marker, "")
    }

    func testMarkdownKeepsSignsFromMeaningSomething() {
        XCTAssertEqual(OCRTextFormat.markdown.text(of: [
            .paragraph("# not a heading *or* bold"), .paragraph("1. not a list"),
            .list([OCRListItem(marker: "３．", text: "third"), OCRListItem(marker: "●", text: "dot")]),
            .table([["a|b", "c"], ["two\nlines", ""]]),
        ]), "\\# not a heading \\*or\\* bold\n\n1\\. not a list\n\n3. third\n- dot\n\n| a\\|b | c |\n| --- | --- |\n| two<br>lines |  |")
        XCTAssertEqual(OCRTextFormat.plainText.text(of: [.table([["a", "b"], ["two\nlines", ""]])]), "a\tb\ntwo lines\t")
        XCTAssertEqual(OCRTextFormat.plainText.text(ofPages: [[.paragraph("1")], [.paragraph("2")]]), "1\n\u{000C}\n2")
    }

    // MARK: Languages

    func testThePersonsLanguagesAreFoundAmongVisionsWhateverTheRegion() {
        let supported = ["en-US", "zh-Hans", "zh-Hant", "ja-JP"]
        XCTAssertEqual(OCRSession.supportedLanguages(among: ["ja-US", "zh-TW", "en-JP", "xx"], supported: supported),
                       ["ja-JP", "zh-Hant", "en-US"])
    }

    /// A session with Japanese first, with what the person has chosen put back afterwards.
    private func session(_ source: SourceFile? = nil) -> OCRSession {
        let keys = ["OCRPrimaryLanguage", "OCROtherLanguages"]
        let kept = keys.map { UserDefaults.standard.object(forKey: $0) }
        addTeardownBlock { @MainActor in
            for (key, value) in zip(keys, kept) { UserDefaults.standard.set(value, forKey: key) }
        }
        let session = OCRSession(source: source)
        session.primaryLanguage = "ja-JP"
        session.otherLanguages = ["en-US", "ja-JP"]
        return session
    }

    func testThePrimaryLanguageComesFirstAndOnce() {
        XCTAssertEqual(session().languages, ["ja-JP", "en-US"])
        XCTAssertEqual(OCRSession().languages, ["ja-JP", "en-US"], "the choice is kept for the next time")
    }

    // MARK: Files and embedding

    /// An image file read and saved as a PDF: the text is found in it, where it is seen.
    func testTextOfAnImageFileIsEmbeddedInAPDF() async throws {
        let turned = Self.image(CIImage(cgImage: Self.page()).oriented(.left))
        let session = session()
        session.add(files: [AddedFile(name: "scan.png", data: try XCTUnwrap(turned.encoded(as: .png, quality: 1)))])
        XCTAssertEqual(session.source?.name, "scan")
        session.read()
        await session.reading?.value
        XCTAssertNil(session.notice)
        XCTAssertTrue(session.text.contains("四半期の売上報告"), session.text)

        let embedded = session.embedText()
        let file = try XCTUnwrap(embedded.first)
        XCTAssertEqual(file.contentType, .pdf)
        let saved = try XCTUnwrap(PDFDocument(data: file.data))
        let match = try XCTUnwrap(saved.findString("売上報告", withOptions: []).first)
        let page = try XCTUnwrap(saved.page(at: 0))
        let (found, box) = (match.bounds(for: page), page.bounds(for: .cropBox))
        XCTAssertLessThan(found.midX, box.midX, "the title stands at the left of the page lying on its side")
        XCTAssertGreaterThan(found.height, found.width, "and runs upwards")

        let again = session.embedText()
        XCTAssertEqual(again.count, 1, "it can be saved a second time")
    }

    /// A highlight in the file lets the page show through as before in the PDF with the text, which PDFKit
    /// writes and reads once on the way (PDFVersion.swift).
    func testAHighlightKeepsItsColorInThePDFWithText() async throws {
        let picture = try XCTUnwrap(Self.page().encoded(as: .png, quality: 1))
        let made = try XCTUnwrap(NewPages.pageImage(from: picture).flatMap { NewPages.pages(from: [$0]) })
        let page = try XCTUnwrap(made.holder.page(at: 0)), box = page.bounds(for: .mediaBox)
        // In the lower right corner, where the page is white.
        let area = CGRect(x: box.maxX - 50, y: box.minY + 10, width: 40, height: 20)
        page.addAnnotation(ViewerModel.markup(.highlight, covering: area, turn: 0, color: NSColor(srgbRed: 1, green: 0.5, blue: 0, alpha: 0.4)))
        let contents = try XCTUnwrap(made.holder.writtenAnew())

        func color(in data: Data) throws -> [UInt8] {
            let document = try XCTUnwrap(PDFDocument(data: data)), page = try XCTUnwrap(document.page(at: 0))
            var bytes = [UInt8](repeating: 255, count: 4)
            try bytes.withUnsafeMutableBytes { buffer in
                let context = try XCTUnwrap(CGContext(data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
                context.translateBy(x: box.minX - area.midX, y: box.minY - area.midY)
                page.draw(with: .mediaBox, to: context)
            }
            return Array(bytes.prefix(3))
        }
        let before = try color(in: contents)
        XCTAssertGreaterThan(before[2], 100, "the page shows through")
        XCTAssertLessThan(before[2], 200, "the highlight is there")

        let session = session()
        session.add(files: [AddedFile(name: "scan.pdf", data: contents)])
        session.read()
        await session.reading?.value
        let embedded = session.embedText()
        let file = try XCTUnwrap(embedded.first)
        let text = try XCTUnwrap(PDFDocument(data: file.data)?.string)
        XCTAssertTrue(text.contains("四半期の売上報告"), text)
        let after = try color(in: file.data)
        for (one, other) in zip(before, after) { XCTAssertEqual(Int(one), Int(other), accuracy: 3, "\(before) \(after)") }
    }

    /// The text of a bent line follows the bend: each letter lies on the one seen, and words are
    /// found all along the line, which stays one line without spaces put into it.
    func testTextEmbeddedInABentPageLiesOnItsWords() async throws {
        let session = session()
        session.add(files: [AddedFile(name: "book.png", data: try XCTUnwrap(Self.bentPage().encoded(as: .png, quality: 1)))])
        session.read()
        await session.reading?.value
        let embedded = session.embedText()
        let file = try XCTUnwrap(embedded.first)
        let saved = try XCTUnwrap(PDFDocument(data: file.data))
        let page = try XCTUnwrap(saved.page(at: 0))
        let line = "計画は三つの段階に分けて進め、それぞれの担当者が毎月の結果を報告する。"
        // PDFKit numbers the letters without the line ends its string has.
        let text = try XCTUnwrap(page.string).filter { !$0.isNewline } as NSString
        let place = text.range(of: line)
        XCTAssertNotEqual(place.location, NSNotFound, text as String)
        guard place.location != NSNotFound else { return }

        // The letters are 28 pixels wide, from 110 on, with their middle 10 above 700.
        let box = page.bounds(for: .cropBox)
        func middle(ofLetter index: Int) -> CGPoint {
            let x = 110 + 28 * (CGFloat(index) + 0.5)
            return CGPoint(x: x / Self.size.width * box.width, y: (710 + Self.rise(x)) / Self.size.height * box.height)
        }
        // Asked by place: characterBounds(at:) is wrong for text that slopes, even in a straight line.
        for (index, letter) in line.enumerated() where !"、。".contains(letter) {
            XCTAssertEqual(page.characterIndex(at: middle(ofLetter: index)), place.location + index, "\(letter) \(index)")
        }
        for start in 0...(line.count - 3) {
            let word = String(line.dropFirst(start).prefix(3))
            let match = try XCTUnwrap(saved.findString(word, withOptions: []).last, word)
            XCTAssertTrue(match.bounds(for: page).contains(middle(ofLetter: start + 1)), word)
        }
    }

    func testTextIsEmbeddedInAnOpenDocumentAsOneUndoStep() async throws {
        let made = try XCTUnwrap(NewPages.pageImage(from: try XCTUnwrap(Self.page().encoded(as: .png, quality: 1)))
            .flatMap { NewPages.pages(from: [$0, $0]) })
        let (model, undoManager) = Fixtures.model(for: made.holder, mode: .viewing)
        let session = session(SourceFile(open: model))
        XCTAssertEqual(session.pages, .currentPage)
        session.showPage(at: 1)
        XCTAssertEqual(try session.pageIndices.get(), [1], "the page the dialog shows")
        session.pages = .pageRanges
        session.pageRanges = "2"
        session.read()
        await session.reading?.value
        XCTAssertEqual(session.readPages.map(\.index), [1])

        XCTAssertTrue(session.embedText().isEmpty)
        XCTAssertTrue(session.isAskingToEdit, "Viewing changes no pages")
        XCTAssertTrue(TextRecognition.needsRecognition(made.holder.page(at: 1)!))

        Fixtures.asOneStep(undoManager) { _ = session.embedTextInEditing() }
        XCTAssertTrue(TextRecognition.needsRecognition(made.holder.page(at: 0)!), "the other page is left alone")
        XCTAssertFalse(TextRecognition.needsRecognition(made.holder.page(at: 1)!))
        undoManager.undo()
        XCTAssertTrue(TextRecognition.needsRecognition(made.holder.page(at: 1)!))
    }

    func testAClosedDocumentGetsNoText() async throws {
        let made = try XCTUnwrap(NewPages.pageImage(from: try XCTUnwrap(Self.page().encoded(as: .png, quality: 1)))
            .flatMap { NewPages.pages(from: [$0]) })
        let (model, _) = Fixtures.model(for: made.holder)
        let session = session(SourceFile(open: model) { false })
        session.read()
        await session.reading?.value
        XCTAssertTrue(session.hasText)
        XCTAssertTrue(session.embedText().isEmpty)
        XCTAssertNotNil(session.notice)
        XCTAssertTrue(TextRecognition.needsRecognition(made.holder.page(at: 0)!))
    }

    func testEveryPageOfAFaxIsRead() throws {
        let data = NSMutableData()
        let tiff = try XCTUnwrap(CGImageDestinationCreateWithData(data, UTType.tiff.identifier as CFString, 3, nil))
        for _ in 0..<3 { CGImageDestinationAddImage(tiff, Self.page(), nil) }
        XCTAssertTrue(CGImageDestinationFinalize(tiff))
        XCTAssertEqual(SourceFile(file: AddedFile(name: "fax.tiff", data: data as Data))?.document.pageCount, 3)
        XCTAssertNil(SourceFile(file: AddedFile(name: "a.txt", data: Data("text".utf8))))
    }

    // MARK: The list of files

    /// A picture with one word on it.
    private func scan(_ word: String) throws -> Data {
        let page = try XCTUnwrap(Fixtures.document(pages: [{ Fixtures.drawText(word, in: $0) }]).page(at: 0))
        return try XCTUnwrap(XCTUnwrap(TextRecognition.picture(of: page)).encoded(as: .png, quality: 1))
    }

    /// The text of all files is put together in the order of the list, and each gets a PDF of its own.
    func testSeveralFilesAreReadInTheOrderOfTheList() async throws {
        let session = session()
        session.add(files: [AddedFile(name: "one.png", data: try scan("Apple")), AddedFile(name: "text.txt", data: Data("text".utf8)),
                            AddedFile(name: "two.png", data: try scan("Orange"))])
        XCTAssertTrue(try XCTUnwrap(session.notice).contains("text.txt"))
        XCTAssertEqual(session.sources.map(\.name), ["one", "two"])
        XCTAssertEqual(session.source?.name, "one")
        session.notice = nil
        session.read()
        await session.reading?.value
        XCTAssertNil(session.notice)
        XCTAssertNotNil(session.lastReading)
        XCTAssertEqual(session.readPages.count, 2)
        func words() -> [String] { ["Apple", "Orange"].filter(session.text.contains) }
        XCTAssertEqual(words(), ["Apple", "Orange"])
        let (apple, orange) = (try XCTUnwrap(session.text.range(of: "Apple")), try XCTUnwrap(session.text.range(of: "Orange")))
        XCTAssertLessThan(apple.lowerBound, orange.lowerBound)
        session.moveSources(from: [1], to: 0)
        let first = try XCTUnwrap(session.readPages.first)
        XCTAssertEqual(first.sourceID, session.sources[0].id, "the text follows the list")
        XCTAssertTrue(session.textFile.name.hasPrefix("two"))

        let embedded = session.embedText()
        XCTAssertEqual(embedded.map(\.name), ["two OCR", "one OCR"])
        let saved = try XCTUnwrap(PDFDocument(data: embedded[0].data))
        XCTAssertTrue(try XCTUnwrap(saved.string).contains("Orange"))

        // Only the file chosen, for the choices other than All Pages.
        session.choose(session.sources[1].id)
        session.pages = .currentPage
        session.read()
        await session.reading?.value
        XCTAssertEqual(words(), ["Apple"])
        session.remove(session.sources[1].id)
        XCTAssertFalse(session.hasText)
        XCTAssertEqual(session.source?.name, "two", "the one left is chosen")
    }

    /// An open document starts with the page shown; with another file added, all is read. Neither is added twice.
    func testAddingToAnOpenDocument() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).png")
        try scan("Apple").write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let model = ViewerModel(document: Fixtures.document(pages: [{ Fixtures.drawPicture(in: $0) }]))
        let session = session(SourceFile(open: model))
        XCTAssertTrue(session.lists(OpenDocumentChoice(id: ObjectIdentifier(model.document), name: "", fileURL: nil) { _ in }))
        XCTAssertEqual(session.pages, .currentPage)
        session.add(files: [AddedFile(at: url), AddedFile(at: url)])
        XCTAssertEqual(session.sources.count, 2)
        XCTAssertEqual(session.pages, .allPages)
        XCTAssertTrue(session.lists(OpenDocumentChoice(id: ObjectIdentifier(PDFDocument()), name: "", fileURL: url) { _ in }))
    }

    /// Marked areas go with the page they were marked on, and away with another shape of it.
    func testAreasBelongToThePageAndItsShape() async throws {
        let made = try XCTUnwrap(NewPages.pageImage(from: try XCTUnwrap(Self.page().encoded(as: .png, quality: 1)))
            .flatMap { NewPages.pages(from: [$0, $0]) })
        let session = session(SourceFile(open: ViewerModel(document: made.holder)))
        await session.updatePreview()
        session.areaKind = .list
        session.mark(CGRect(x: 0.05, y: 0.69, width: 0.5, height: 0.09))
        session.mark(CGRect(x: 0.5, y: 0.5, width: 0.001, height: 0.001))
        XCTAssertEqual(session.areas(on: made.holder.page(at: 0)!).map(\.kind), [.list], "a slip of the hand marks nothing")
        XCTAssertEqual(session.areas(on: made.holder.page(at: 1)!), [])
        session.read()
        await session.reading?.value
        XCTAssertEqual(session.readPages.first?.content.blocks.count, 1)
        session.straightening.correctsSkew = false
        XCTAssertEqual(session.areas(on: made.holder.page(at: 0)!), [])
    }
}
