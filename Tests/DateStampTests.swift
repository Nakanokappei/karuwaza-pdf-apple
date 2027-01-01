import PDFKit
import XCTest
@testable import KaruwazaPDF

/// Date stamps and wax seals: the date, the layout, the light on the wax, seals kept by an earlier
/// version, and how both are put on a page (DateStamp.swift, WaxSeal.swift). All names are made up.
@MainActor
final class DateStampTests: XCTestCase {
    private func stamp(_ shape: Seal.Shape, _ organization: String, _ wording: String,
                       style: Seal.DateStyle = .yearMonthDay) -> Seal {
        var seal = Seal()
        seal.shape = shape
        seal.size = shape.usualSize
        seal.organization = organization
        seal.wording = wording
        seal.dateStyle = style
        seal.ink = .black
        return seal
    }

    private func wax(_ design: Seal.WaxDesign = .star, _ color: Seal.WaxColor = .red) -> Seal {
        var seal = Seal()
        seal.shape = .waxSeal
        seal.size = seal.shape.usualSize
        seal.waxDesign = design
        seal.waxColor = color
        return seal
    }

    private func moment(_ text: String) throws -> Date { try XCTUnwrap(ISO8601DateFormatter().date(from: text)) }

    /// Noon of a day where the tests run, so that it is that day whatever the time zone is.
    private func noon(_ year: Int, _ month: Int, _ day: Int) throws -> Date {
        try XCTUnwrap(Calendar(identifier: .gregorian).date(from: DateComponents(year: year, month: month, day: day, hour: 12)))
    }

    private func words(_ seal: Seal, on date: Date) -> String { String(seal.places(on: date).map(\.character)) }

    private func reread(_ document: PDFDocument) throws -> PDFDocument {
        try XCTUnwrap(document.dataRepresentation().flatMap(PDFDocument.init(data:)))
    }

    // MARK: - The date

    /// One moment is another day in another place, and a stamp says the day of where the person is.
    func testDateIsTheDayWhereThePersonIs() throws {
        let tokyo = try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo")), newYork = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let evening = try moment("2026-12-31T15:30:00Z")
        XCTAssertEqual(Seal.DateStyle.yearMonthDay.text(for: evening, in: tokyo), "2027.1.1")
        XCTAssertEqual(Seal.DateStyle.yearMonthDay.text(for: evening, in: newYork), "2026.12.31")
        XCTAssertEqual(Seal.DateStyle.dayMonthYear.text(for: evening, in: tokyo), "1 JAN 2027")
        XCTAssertEqual(Seal.DateStyle.dayMonthYear.text(for: evening, in: newYork), "31 DEC 2026")
        XCTAssertEqual(Seal.DateStyle.japaneseEra.text(for: evening, in: tokyo), "令和9.1.1")
        XCTAssertEqual(Seal.DateStyle.japaneseEra.text(for: evening, in: newYork), "令和8.12.31")
        // An era begins in the middle of a year, and its first year is 元.
        XCTAssertEqual(Seal.DateStyle.japaneseEra.text(for: try moment("2019-04-30T03:00:00Z"), in: tokyo), "平成31.4.30")
        XCTAssertEqual(Seal.DateStyle.japaneseEra.text(for: try moment("2019-05-01T03:00:00Z"), in: tokyo), "令和元.5.1")
    }

    /// A stamp kept one day and used on another has the other day's date, and nothing of the first.
    func testKeptStampHasTheDateItIsPressedOn() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        var made = stamp(.roundDateStamp, "みほん商事", "受領", style: .japaneseEra)
        made.madeAt = try noon(2026, 12, 28)
        XCTAssertEqual(words(made, on: try noon(2026, 12, 28)), "みほん商事令和8.12.28受領")
        XCTAssertNotNil(FillInPicture.seal(made, on: try noon(2026, 12, 28)))
        try SealStore(folder: folder).save(made)
        let kept = try XCTUnwrap(SealStore(folder: folder).load().first)
        XCTAssertEqual(kept, made)
        XCTAssertEqual(words(kept, on: try noon(2027, 1, 5)), "みほん商事令和9.1.5受領")
        let first = try XCTUnwrap(kept.picture(on: try noon(2026, 12, 28))?.dataProvider?.data as Data?)
        let later = try XCTUnwrap(FillInPicture.seal(kept, on: try noon(2027, 1, 5))?.image.dataProvider?.data as Data?)
        XCTAssertNotEqual(first, later)
        XCTAssertEqual(later, try XCTUnwrap(kept.picture(on: try noon(2027, 1, 5))?.dataProvider?.data as Data?))
    }

    // MARK: - Layout

    /// The name above the lines, the date between them, the word below, and all inside the frame.
    func testBandsHoldTheirOwnTextInsideTheFrame() throws {
        let date = try noon(2026, 12, 28)
        for shape in [Seal.Shape.roundDateStamp, .rectangularDateStamp] {
            let band = shape == .roundDateStamp ? 0.135 : 0.105
            for organization in ["みほん", "株式会社みほん製作所東日本営業本部", "株式会社みほん製作所／総務部", "Sample Trading and Shipping Company"] {
                for style in Seal.DateStyle.allCases {
                    let seal = stamp(shape, organization, "RECEIVED", style: style), places = seal.places(on: date)
                    let nameLength = Seal.lines(of: organization).joined().count, dateLength = style.text(for: date).count
                    XCTAssertEqual(places.count, nameLength + dateLength + 8)
                    for (index, place) in places.enumerated() {
                        let message = "\(shape), \(organization), \(style), \(place.character)"
                        let box = CGRect(x: place.center.x - place.size.width / 2 - 0.5, y: place.center.y - place.size.height / 2 - 0.5,
                                         width: place.size.width, height: place.size.height)
                        if index < nameLength {
                            XCTAssertGreaterThan(box.minY, band, message)
                        } else if index < nameLength + dateLength {
                            XCTAssertLessThan(max(abs(box.minY), abs(box.maxY)), band, message)
                        } else {
                            XCTAssertLessThan(box.maxY, -band, message)
                        }
                        let far = CGPoint(x: max(abs(box.minX), abs(box.maxX)), y: max(abs(box.minY), abs(box.maxY)))
                        if shape == .roundDateStamp {
                            XCTAssertLessThan(hypot(far.x, far.y), 0.468, message)
                        } else {
                            XCTAssertLessThan(far.x, 0.468, message)
                            XCTAssertLessThan(far.y, 0.288, message)
                        }
                    }
                }
            }
        }
    }

    /// From the left, not over each other, two characters set apart; a long line gets smaller.
    func testLineRunsFromTheLeft() {
        let area = CGRect(x: 0, y: 0, width: 1, height: 0.1)
        func line(_ text: String) -> [Seal.Place] { Seal.places(ofLine: Array(text), in: area, font: SealGlyph.mincho) }
        for text in ["受領", "RECEIVED", "株式会社みほん製作所東日本営業本部"] {
            let places = line(text)
            XCTAssertEqual(String(places.map(\.character)), text)
            for (left, right) in zip(places, places.dropFirst()) {
                XCTAssertLessThanOrEqual(left.center.x + left.size.width / 2, right.center.x - right.size.width / 2 + 0.0001, text)
            }
            XCTAssertEqual(places[0].center.x - places[0].size.width / 2, 1 - (places.last!.center.x + places.last!.size.width / 2),
                           accuracy: 0.0001, "\(text) is in the middle")
        }
        let apart = line("受領")
        XCTAssertGreaterThan(apart[1].center.x - apart[0].center.x, apart[0].size.width * 1.4)
        XCTAssertLessThan(line("株式会社みほん製作所東日本営業本部")[0].size.height, 0.1)
        // A space stands between words and does not divide; the marks and line ends do.
        XCTAssertEqual(Seal.lines(of: " Sample Co. ／ Sales\nDesk/").map { String($0) }, ["Sample Co.", "Sales", "Desk"])
    }

    func testBlankAndNames() {
        XCTAssertTrue(stamp(.roundDateStamp, " ", "").isBlank)
        XCTAssertFalse(stamp(.roundDateStamp, "", "受領").isBlank)
        XCTAssertEqual(stamp(.rectangularDateStamp, "みほん／総務部", "受領").name, "みほん 総務部 受領")
        XCTAssertTrue(wax(.initials).isBlank)
        XCTAssertFalse(wax(.leaf).isBlank)
        var emoji = stamp(.roundDateStamp, "みほん😀", "")
        emoji.text = "🐟"
        XCTAssertEqual(emoji.charactersWithoutOutline, ["😀"], "only what this shape shows")
    }

    // MARK: - Seals kept before

    /// A file written before there were date stamps and wax seals is read, edited and kept again,
    /// and looks as it did.
    func testSealKeptByAnEarlierVersionIsRead() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let id = "11111111-2222-3333-4444-555555555555"
        let kept = #"{"id":"\#(id)","ink":"darkVermilion","madeAt":100,"pressing":77,"ringText":"株式会社アルファ","shape":"round","size":19,"text":"代表者印","texture":"faint"}"#
        try Data(kept.utf8).write(to: folder.appending(path: "\(id).json"))
        let store = SealStore(folder: folder)
        var expected = Seal()
        expected.id = try XCTUnwrap(UUID(uuidString: id))
        expected.madeAt = Date(timeIntervalSinceReferenceDate: 100)
        expected.shape = .round
        expected.text = "代表者印"
        expected.ringText = "株式会社アルファ"
        expected.ink = .vermilion
        expected.nthPressing = 3
        expected.pressing = 77
        expected.size = 19
        XCTAssertEqual(store.load(), [expected])
        expected.text = "役員之印"
        try store.save(expected)
        XCTAssertEqual(store.load(), [expected], "in place of the old file")
    }

    func testNewSealsAreKeptWithAllTheyAreMadeFrom() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = SealStore(folder: folder)
        var first = stamp(.rectangularDateStamp, "みほん", "受付", style: .dayMonthYear)
        first.madeAt = Date(timeIntervalSinceReferenceDate: 100)
        first.ink = .indigo
        var second = wax(.initials, .navy)
        second.initials = "KN"
        second.madeAt = Date(timeIntervalSinceReferenceDate: 200)
        try store.save(first)
        try store.save(second)
        XCTAssertEqual(store.load(), [first, second])
    }

    // MARK: - Wax

    /// Opaque in the middle, clear at the corners, and lit from the upper left; each color its own.
    func testWaxIsOpaqueAndLitFromTheUpperLeft() throws {
        let side = Seal.pictureSide
        var middles = Set<[UInt8]>()
        for color in Seal.WaxColor.allCases {
            let data = try XCTUnwrap(wax(.star, color).picture()?.dataProvider?.data as Data?), pixels = [UInt8](data)
            func pixel(_ x: Double, _ y: Double) -> [UInt8] {
                let start = (Int(y * Double(side)) * side + Int(x * Double(side))) * 4
                return Array(pixels[start..<start + 4])
            }
            func light(_ x: Double, _ y: Double) -> Int { pixel(x, y).prefix(3).reduce(0) { $0 + Int($1) } }
            for (x, y) in [(0.5, 0.5), (0.2, 0.5), (0.8, 0.5), (0.5, 0.2)] { XCTAssertEqual(pixel(x, y)[3], 255, "\(color)") }
            for (x, y) in [(0.02, 0.02), (0.98, 0.02), (0.02, 0.98)] { XCTAssertEqual(pixel(x, y)[3], 0, "\(color)") }
            // The outer slopes of the rim, facing the light and away from it.
            XCTAssertGreaterThan(light(0.215, 0.215), light(0.785, 0.785) * 3 / 2, "\(color)")
            middles.insert(pixel(0.5, 0.35))
        }
        XCTAssertEqual(middles.count, Seal.WaxColor.allCases.count)
    }

    /// Every design and the initials show; pressing again changes the lump, the same one stays.
    func testWaxDesignsDiffer() throws {
        func picture(_ design: Seal.WaxDesign, _ initials: String = "", pressing: UInt32 = 1) throws -> Data {
            var seal = wax(design)
            seal.initials = initials
            seal.pressing = pressing
            return try XCTUnwrap(seal.picture()?.dataProvider?.data as Data?)
        }
        var pictures = Set(try Seal.WaxDesign.allCases.map { try picture($0) })
        pictures.insert(try picture(.initials, "A"))
        pictures.insert(try picture(.initials, "髙"))
        XCTAssertEqual(pictures.count, Seal.WaxDesign.allCases.count + 2)
        XCTAssertEqual(try picture(.star), try picture(.star, "unused"))
        XCTAssertNotEqual(try picture(.star), try picture(.star, pressing: 2))
    }

    // MARK: - On a page

    /// Print shows through a date stamp's ink but not through wax, whichever way it is placed, also
    /// after saving.
    func testWaxCoversWhatIsPrintedAndInkDoesNot() throws {
        let plain = try XCTUnwrap(Fixtures.document(pages: [{ _ in }]).dataRepresentation())
        for (data, placement) in [(plain, FillInPlacement.annotation), (RestrictedFixture.allowingContentChanges, .page)] {
            for (seal, isCovering) in [(wax(), true), (stamp(.roundDateStamp, "■■■", "■■"), false)] {
                var seal = seal
                seal.ink = .vermilion
                let picture = try XCTUnwrap(FillInPicture.seal(seal))
                let (model, undoManager, file) = try Fixtures.open(data)
                XCTAssertEqual(model.fillInPlacement, placement)
                // Black under all of the seal.
                model.annotationTool = .fillSquare
                Fixtures.asOneStep(undoManager) {
                    model.fillIn(on: file.pdf.page(at: 0)!, from: CGPoint(x: 30, y: 30), to: CGPoint(x: 170, y: 170))
                }
                let page = try XCTUnwrap(file.pdf.page(at: 0)), center = CGPoint(x: 100, y: 100)
                // In the star, and on the upper band's middle ■.
                let inked = CGPoint(x: 100, y: 100 + (isCovering ? 0 : picture.largestSize.height * 0.24))
                XCTAssertLessThan(try Fixtures.color(of: page, at: inked).redComponent, 0.1)
                Fixtures.asOneStep(undoManager) {
                    if placement == .annotation {
                        model.placePicture(picture, on: page, centeredAt: center)
                    } else {
                        model.placePictureOnCurrentPage(picture)
                        model.fillIn(on: page, from: center, to: center)
                    }
                }
                for document in [file.pdf, try reread(file.pdf)] {
                    let red = try Fixtures.color(of: try XCTUnwrap(document.page(at: 0)), at: inked).redComponent
                    if isCovering { XCTAssertGreaterThan(red, 0.5, "\(placement)") } else { XCTAssertLessThan(red, 0.1, "\(placement)") }
                }
            }
        }
    }

    /// Upright, 40 mm wide and in proportion on a page turned any way, as an annotation or drawn
    /// into the page, also after saving twice; and one Undo takes it away.
    func testRectangularStampIsUprightAndLifeSizeOnATurnedPage() throws {
        // Only the upper band and the date have ink inside the frame.
        let picture = try XCTUnwrap(FillInPicture.seal(stamp(.rectangularDateStamp, "■■■■", "")))
        XCTAssertEqual(picture.image.width, 512)
        XCTAssertEqual(picture.image.height, 328)
        XCTAssertEqual(picture.largestSize.width, 40 / 25.4 * 72, accuracy: 0.001)
        XCTAssertEqual(picture.largestSize.height, 40 / 25.4 * 72 * 0.64, accuracy: 0.001, "the outline while it is dragged")
        // The frame reaches as far as it should; on the page its outermost pixels are too pale to be counted.
        let data = try XCTUnwrap(picture.image.dataProvider?.data as Data?), columns = (0..<512).filter { data[(164 * 512 + $0) * 4 + 3] > 0 }
        XCTAssertEqual(CGFloat(columns.last! - columns.first! + 1), 512 * 0.98, accuracy: 2)
        let width = 40 / 25.4 * 72 * 0.98, height = 40 / 25.4 * 72 * 0.62
        let plain = try XCTUnwrap(Fixtures.document(pages: [{ _ in }], mediaBox: CGRect(x: -12, y: 12, width: 300, height: 240))
            .dataRepresentation())
        for (data, placement) in [(plain, FillInPlacement.annotation), (RestrictedFixture.allowingContentChanges, .page)] {
            for rotation in [0, 90, 180, 270] {
                let (model, undoManager, file) = try Fixtures.open(data)
                XCTAssertEqual(model.fillInPlacement, placement)
                let page = try XCTUnwrap(file.pdf.page(at: 0))
                page.rotation = rotation
                let center = CGPoint(x: 130, y: 110)
                if placement == .annotation {
                    Fixtures.asOneStep(undoManager) { model.placePicture(picture, on: page, centeredAt: center) }
                } else {
                    model.placePictureOnCurrentPage(picture)
                    Fixtures.asOneStep(undoManager) { model.fillIn(on: page, from: CGPoint(x: 20, y: 30), to: center) }
                }
                let once = try reread(file.pdf)
                for (state, document) in [("placed", file.pdf), ("saved", once), ("saved twice", try reread(once))] {
                    let message = "\(placement), turned \(rotation), \(state)"
                    let shownPage = try XCTUnwrap(document.page(at: 0))
                    XCTAssertEqual(shownPage.annotations.count, placement == .annotation ? 1 : 0, message)
                    let drawn = try Picture(of: shownPage), ink = drawn.inkBox
                    XCTAssertEqual(ink.width, width, accuracy: 1.5, message)
                    XCTAssertEqual(ink.height, height, accuracy: 1.5, message)
                    let shown = center.applying(PageRedraw.shownSpace(of: shownPage).inverted())
                    XCTAssertEqual(ink.midX, shown.x, accuracy: 1, message)
                    XCTAssertEqual(ink.midY, shown.y, accuracy: 1, message)
                    func inkShare(_ part: ClosedRange<CGFloat>) -> Int {
                        stride(from: 0.1, through: 0.9, by: 0.02).filter { x in
                            stride(from: part.lowerBound, through: part.upperBound, by: 0.02).contains { drawn.isInk(in: ink, at: x, $0) }
                        }.count
                    }
                    XCTAssertGreaterThan(inkShare(0.75...0.88), 5, "\(message): the name is at the top")
                    XCTAssertEqual(inkShare(0.1...0.25), 0, "\(message): nothing at the bottom")
                }
                undoManager.undo()
                XCTAssertTrue(try Picture(of: try XCTUnwrap(file.pdf.page(at: 0))).inkBox.isNull)
            }
        }
    }

    /// Both are the seals the rest of the app knows: chosen again after reopening, resized in
    /// proportion, and offered no color, which would lose their look (canRecolor).
    func testPlacedStampAndWaxAreSealsWithoutAColor() throws {
        for seal in [stamp(.rectangularDateStamp, "みほん", "受領"), wax()] {
            let document = Fixtures.document(pages: [{ _ in }])
            let (first, undoFirst) = Fixtures.model(for: document, mode: .viewing)
            let picture = try XCTUnwrap(FillInPicture.seal(seal))
            Fixtures.asOneStep(undoFirst) { first.placePicture(picture, on: document.page(at: 0)!, centeredAt: CGPoint(x: 100, y: 100)) }
            let (model, undoManager, file) = try Fixtures.open(try XCTUnwrap(document.dataRepresentation()))
            let page = try XCTUnwrap(file.pdf.page(at: 0)), placed = try XCTUnwrap(page.annotations.first)
            XCTAssertEqual(FillInPicture.Kind(of: placed), .seal)
            XCTAssertTrue(model.canChange(placed))
            XCTAssertFalse(ViewerModel.canRecolor(placed))
            let before = try Picture(of: page).pixels
            model.setColor(.blue, of: placed)
            XCTAssertFalse(undoManager.canUndo)
            XCTAssertEqual(try Picture(of: page).pixels, before)

            let ratio = placed.bounds.height / placed.bounds.width
            XCTAssertEqual(ratio, seal.shape.aspect, accuracy: 0.002)
            model.annotationTool = .selectAnnotation
            model.selectedAnnotation = PlacedAnnotation(annotation: placed, page: page)
            let outline = CGRect(x: 10, y: 10, width: 60, height: 60 * ratio)
            let start = AnnotationDragStart(kind: .resize(anchor: outline.origin), rect: outline)
            let dragged = model.draggedRect(for: start, from: CGPoint(x: outline.maxX, y: outline.maxY), to: CGPoint(x: 200, y: outline.maxY + 20))
            XCTAssertEqual(dragged.height / dragged.width, ratio, accuracy: 0.0001)
            XCTAssertGreaterThan(dragged.width, 60)

            let old = placed.bounds
            Fixtures.asOneStep(undoManager) { model.setBounds(old.offsetBy(dx: 10, dy: 10), of: placed) }
            Fixtures.asOneStep(undoManager) { model.deleteComment(placed) }
            XCTAssertTrue(page.annotations.isEmpty)
            undoManager.undo()
            undoManager.undo()
            XCTAssertEqual(page.annotations.first?.bounds, old)
        }
    }

    // MARK: - Designs and typefaces of wax seals

    /// Every design has a picture of its own, which stays inside the line near the metal's edge.
    func testEveryWaxDesignIsDrawnInsideTheLine() throws {
        var seen: Set<[UInt8]> = []
        for design in Seal.WaxDesign.allCases where design != .initials {
            let face = try XCTUnwrap(wax(design).face())
            var farthest = 0.0
            for (index, covered) in face.covered.enumerated() where covered > 127 {
                farthest = max(farthest, hypot(Double(index % face.side) + 0.5 - Double(face.side) / 2, Double(index / face.side) + 0.5 - Double(face.side) / 2))
            }
            XCTAssertGreaterThan(farthest / Double(face.side), 0.12, "\(design)")
            XCTAssertLessThan(farthest / Double(face.side), 0.27, "\(design)")
            XCTAssertTrue(seen.insert(face.covered).inserted, "\(design) looks like another")
        }
        XCTAssertEqual(seen.count, 24)
    }

    /// Letters are in the chosen typeface, Japanese characters in Mincho whichever it is.
    func testInitialsInEachTypeface() throws {
        var seal = wax(.initials)
        for initials in ["A", "B&H", "Wq"] {
            seal.initials = initials
            var seen: Set<[UInt8]> = []
            for typeface in Seal.WaxTypeface.allCases {
                seal.waxTypeface = typeface
                let face = try XCTUnwrap(seal.face())
                XCTAssertTrue(seen.insert(face.covered).inserted, "\(initials) in \(typeface)")
                XCTAssertEqual(try JSONDecoder().decode(Seal.self, from: JSONEncoder().encode(seal)), seal)
            }
        }
        seal.initials = "山"
        XCTAssertFalse(seal.hasLatinInitials)
        let mincho = try XCTUnwrap(seal.face()).covered
        seal.waxTypeface = .roman
        XCTAssertEqual(try XCTUnwrap(seal.face()).covered, mincho)
    }

    /// The fonts are there, Blackletter with its license, and one kept before there was the choice is in Roman.
    func testFontsOfWaxTypefaces() throws {
        XCTAssertEqual(BundledFont.blackletter.font(size: 20).map { CTFontCopyPostScriptName($0) as String }, BundledFont.blackletter.name)
        XCTAssertNotNil(Bundle.main.url(forResource: "OFL", withExtension: "txt"))
        for typeface in Seal.WaxTypeface.allCases where typeface != .blackletter {
            XCTAssertEqual(CTFontCopyPostScriptName(CTFontCreateWithName(typeface.fontName as CFString, 20, nil)) as String, typeface.fontName)
        }
        XCTAssertEqual(Seal.WaxTypeface.allCases.map(\.rawValue), ["roman", "script", "copperplate", "blackletter"], "written into the kept files")
        var kept = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(wax(.initials))) as? [String: Any])
        kept["waxTypeface"] = nil
        XCTAssertEqual(try JSONDecoder().decode(Seal.self, from: JSONSerialization.data(withJSONObject: kept)).waxTypeface, .roman)
    }
}
