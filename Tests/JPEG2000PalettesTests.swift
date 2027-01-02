import ImageIO
import PDFKit
import XCTest
@testable import KaruwazaPDF

/// JPEG 2000 pictures with a palette in their container, which PDFKit leaves out, are shown and stay as they
/// are in the file.
@MainActor
final class JPEG2000PalettesTests: XCTestCase {
    private static let side = 64

    /// A dark JPEG 2000 picture whose container has a palette of so many colors, or none.
    private func picture(paletteColors: Int?) throws -> Data {
        let side = Self.side
        let context = try XCTUnwrap(CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side,
                                              space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        context.setFillColor(CGColor(gray: 0.2, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, "public.jpeg-2000" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        // The picture itself starts with these four bytes, inside its box.
        let written = data as Data
        let start = try XCTUnwrap(written.range(of: Data([0xFF, 0x4F, 0xFF, 0x51]))?.lowerBound)
        let codestream = Data(written[start...])

        func number(_ value: Int, _ count: Int) -> Data { Data((0..<count).reversed().map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }) }
        func box(_ type: String, _ content: Data) -> Data { number(content.count + 8, 4) + Data(type.utf8) + content }
        var header = box("ihdr", number(side, 4) + number(side, 4) + Data([0, 1, 7, 7, 0, 0]))
        if let colors = paletteColors {
            let space = [1: 17, 3: 16, 4: 12][colors]!
            header += box("colr", Data([1, 0, 0]) + number(space, 4))
            header += box("pclr", number(256, 2) + number(colors, 1) + Data(repeating: 7, count: colors)
                          + Data((0..<256).flatMap { value in (0..<colors).map { _ in UInt8(value) } }))
            header += box("cmap", Data((0..<colors).flatMap { [0, 0, 1, UInt8($0)] }))
        } else {
            header += box("colr", Data([1, 0, 0]) + number(17, 4))
        }
        return box("jP  ", Data([0x0D, 0x0A, 0x87, 0x0A])) + box("ftyp", Data("jp2 ".utf8) + number(0, 4) + Data("jp2 ".utf8))
            + box("jp2h", header) + box("jp2c", codestream)
    }

    /// A page with the picture in its middle, from 100 to 200 across and 50 to 150 up.
    private func file(with picture: Data, colorSpace: String?) throws -> Data {
        let content = "q 100 0 0 100 100 50 cm /I Do Q"
        // The bytes of the picture are put in afterwards, as the objects are text.
        let place = String(repeating: "~", count: picture.count)
        var file = Fixtures.handWrittenPDF(objects: [
            "<< /Type /Catalog /Pages 2 0 R >>", "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 200] /Contents 4 0 R /Resources << /XObject << /I 5 0 R >> >> >>",
            "<< /Length \(content.count) >>\nstream\n\(content)\nendstream",
            """
            << /Type /XObject /Subtype /Image /Width \(Self.side) /Height \(Self.side) /BitsPerComponent 8 /Filter /JPXDecode
            \(colorSpace.map { "/ColorSpace \($0)" } ?? "") /Length \(picture.count) >>
            stream\n\(place)\nendstream
            """,
            // The palette of the PDF: every value is a full red.
            "[/Indexed /DeviceRGB 255 <\(String(repeating: "FF0000", count: 256))>]",
        ])
        let range = try XCTUnwrap(file.range(of: Data(place.utf8)))
        file.replaceSubrange(range, with: picture)
        return file
    }

    /// Red, green and blue in the middle of the page, from 0 to 255.
    private func middle(of document: PDFDocument?) throws -> [Int] {
        let page = try XCTUnwrap(document?.page(at: 0)?.pageRef)
        let context = try XCTUnwrap(CGContext(data: nil, width: 300, height: 200, bitsPerComponent: 8, bytesPerRow: 1200,
                                              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 300, height: 200))
        context.drawPDFPage(page)
        let pixel = try XCTUnwrap(context.data).advanced(by: 100 * 1200 + 150 * 4)
        return (0..<3).map { Int(pixel.load(fromByteOffset: $0, as: UInt8.self)) }
    }

    private func assertIsRed(_ document: PDFDocument?, _ message: String = "", line: UInt = #line) throws {
        let color = try middle(of: document)
        XCTAssertTrue(color[0] > 200 && color[1] < 80 && color[2] < 80, "\(message) \(color)", line: line)
    }

    func testPicturesWithAPaletteInTheirContainerAreShown() throws {
        for colors in [1, 4] {
            let contents = try file(with: picture(paletteColors: colors), colorSpace: "6 0 R")
            // What this works around; when this fails, the system has learned to read them.
            let unrepaired = try middle(of: PDFDocument(data: contents))
            XCTAssertEqual(unrepaired, [255, 255, 255], "\(colors)")
            try assertIsRed(PDFDocument(contents: contents), "\(colors)")
            let repaired = try XCTUnwrap(JPEG2000Palettes.removed(from: contents))
            XCTAssertEqual(repaired.count, contents.count)
            XCTAssertNil(JPEG2000Palettes.removed(from: repaired))
        }
    }

    func testOtherPicturesAreLeftAlone() throws {
        XCTAssertNil(JPEG2000Palettes.removed(from: try file(with: picture(paletteColors: nil), colorSpace: "6 0 R")))
        XCTAssertNil(JPEG2000Palettes.removed(from: try file(with: picture(paletteColors: 3), colorSpace: "6 0 R")))
        // Without an indexed color space the palette of the container may be what counts.
        for space in [nil, "/DeviceGray", "/DeviceCMYK"] {
            XCTAssertNil(JPEG2000Palettes.removed(from: try file(with: picture(paletteColors: 4), colorSpace: space)), space ?? "none")
        }
    }

    func testDamagedPicturesAreLeftAlone() throws {
        let whole = try picture(paletteColors: 4)
        XCTAssertNotNil(JPEG2000Palettes.withoutPalette(whole))
        for length in 0..<min(whole.count, 1200) { _ = JPEG2000Palettes.withoutPalette(whole.prefix(length)) }
        for place in 0..<min(whole.count, 1200) {
            for value in [UInt8(0), 1, 0xFF] {
                var damaged = whole
                damaged[place] = value
                if let result = JPEG2000Palettes.withoutPalette(damaged) { XCTAssertEqual(result.count, damaged.count) }
            }
        }
    }

    /// Save adds to the file as it was read, not to what PDFKit was given.
    func testSavingKeepsThePictureOfTheFile() throws {
        let contents = try file(with: picture(paletteColors: 4), colorSpace: "6 0 R")
        let (model, undoManager, file) = try Fixtures.open(contents)
        try assertIsRed(model.document)
        XCTAssertEqual(try file.savedData(keepingFile: false), contents)
        var info = model.documentInfo
        info.title = "After"
        Fixtures.asOneStep(undoManager) { model.setDocumentInfo(info) }
        let saved = try file.savedData(keepingFile: false)
        XCTAssertGreaterThan(saved.count, contents.count)
        XCTAssertTrue(saved.starts(with: contents))
        try assertIsRed(PDFDocument(contents: saved))
    }

    func testPicturesInEncryptedFilesAreShown() throws {
        for (kind, base64) in Self.encryptedFiles {
            let contents = try XCTUnwrap(Data(base64Encoded: base64, options: .ignoreUnknownCharacters))
            let unrepaired = try XCTUnwrap(PDFDocument(data: contents))
            XCTAssertTrue(unrepaired.isEncrypted, kind)
            XCTAssertEqual(try middle(of: unrepaired), [255, 255, 255], kind)
            try assertIsRed(PDFDocument(contents: contents), kind)
        }
    }

    /// Files like the one of `file(with:colorSpace:)` that open without a password, made with pypdf, whose
    /// encryption shares nothing with the app's. The palette of the picture's container has four colors.
    private static let encryptedFiles = [
        (kind: "RC4 128", base64: """
            JVBERi0xLjMKJeLjz9MKMSAwIG9iago8PAovUHJvZHVjZXIgPDVjYTg0ZmE4ZTU+Cj4+CmVuZG9iagoyIDAgb2JqCjw8Ci9UeXBlIC9QYWdlcwovQ291bn
            QgMQovS2lkcyBbIDQgMCBSIF0KPj4KZW5kb2JqCjMgMCBvYmoKPDwKL1R5cGUgL0NhdGFsb2cKL1BhZ2VzIDIgMCBSCj4+CmVuZG9iago0IDAgb2JqCjw8
            Ci9UeXBlIC9QYWdlCi9SZXNvdXJjZXMgPDwKL1hPYmplY3QgPDwKL0kgNSAwIFIKPj4KPj4KL01lZGlhQm94IFsgMC4wIDAuMCAzMDAgMjAwIF0KL1Bhcm
            VudCAyIDAgUgovQ29udGVudHMgNiAwIFIKPj4KZW5kb2JqCjUgMCBvYmoKPDwKL1R5cGUgL1hPYmplY3QKL1N1YnR5cGUgL0ltYWdlCi9XaWR0aCAxNgov
            SGVpZ2h0IDE2Ci9CaXRzUGVyQ29tcG9uZW50IDgKL0ZpbHRlciAvSlBYRGVjb2RlCi9Db2xvclNwYWNlIFsgL0luZGV4ZWQgL0RldmljZVJHQiAwIDw2Mz
            E4YTc+IF0KL0xlbmd0aCAyNzQKPj4Kc3RyZWFtCpwYp1g1gNd0AXw4lLfdjcA4RJFturs3BQll3X54GwZ5H6/0YpgmcG9oYIxdyxIhLHEWWEonzdqior6C
            v5tSUdzK8Y+ZgpRmw+cXoyXC9G6fBWsFKGf374xM+7n6Wc2IU3YgynWH3ezueU57BB6WP3OKxxu2aQh00ci2UTUa6g+zF6mx30rTB9lycLsgZe2ay/uuuc
            kizuc5uM1jQT3ffDoFp/YQEJSU4CX3NPNSbuX4JbrGBw8pplItUA6Jy271NY+tQDLnf+1Cv3UhKqaJxp7cBYiRQJT2V7ojxwDYbg4fSII5EzFpj863bykX
            T0tfNIHVeTOT/lDdwWlqnIBh4ZyRmuRhGM/EHUxrVBOwgaR+wtIKZW5kc3RyZWFtCmVuZG9iago2IDAgb2JqCjw8Ci9MZW5ndGggMzEKPj4Kc3RyZWFtCh
            pUvM0hMiKVJEN2stki6hWwRXISM/WF334LPmfW3FMKZW5kc3RyZWFtCmVuZG9iago3IDAgb2JqCjw8Ci9WIDIKL1IgMwovTGVuZ3RoIDEyOAovUCA0Mjk0
            OTY3MjkyCi9GaWx0ZXIgL1N0YW5kYXJkCi9PIDw1NjZmYTg3M2VlMzNjNzk3Y2QzYjkwNGZkYWRmODE0YWZhMzRkZjlhMzhmNmVkNDFiOTg0ZTJjNmRhMm
            FhNmY1PgovVSA8NjAxYmVmN2IwZWY3MDI2ZGE0YzEzNzEzZTA5YTIyNWEyOGJmNGU1ZTRlNzU4YTQxNjQwMDRlNTZmZmZhMDEwOD4KPj4KZW5kb2JqCnhy
            ZWYKMCA4CjAwMDAwMDAwMDAgNjU1MzUgZiAKMDAwMDAwMDAxNSAwMDAwMCBuIAowMDAwMDAwMDU5IDAwMDAwIG4gCjAwMDAwMDAxMTggMDAwMDAgbiAKMD
            AwMDAwMDE2NyAwMDAwMCBuIAowMDAwMDAwMzAxIDAwMDAwIG4gCjAwMDAwMDA3NjQgMDAwMDAgbiAKMDAwMDAwMDg0NSAwMDAwMCBuIAp0cmFpbGVyCjw8
            Ci9TaXplIDgKL1Jvb3QgMyAwIFIKL0luZm8gMSAwIFIKL0lEIFsgPDY2MzA2NDMzMzYzMzY0NjU2NDY1NjY2MzY1NjIzNjM1MzczNTY0NjMzMTM1Mzk2NT
            M0MzQzNzYyMzk2MzYzMzM+IDw2NjMwNjQzMzM2MzM2NDY1NjQ2NTY2NjM2NTYyMzYzNTM3MzU2NDYzMzEzNTM5NjUzNDM0Mzc2MjM5NjM2MzMzPiBdCi9F
            bmNyeXB0IDcgMCBSCj4+CnN0YXJ0eHJlZgoxMDYwCiUlRU9GCg==
            """),
        (kind: "AES-128", base64: """
            JVBERi0xLjMKJeLjz9MKMSAwIG9iago8PAovUHJvZHVjZXIgPDZkZjY0ZDI2NjY4YWQzMDE3OTc0NzIyM2JiOTUxMjFiZTk5MGE2NTAwMGUzY2MwNWVlOG
            VjODA5YzM2YTc1NzQ+Cj4+CmVuZG9iagoyIDAgb2JqCjw8Ci9UeXBlIC9QYWdlcwovQ291bnQgMQovS2lkcyBbIDQgMCBSIF0KPj4KZW5kb2JqCjMgMCBv
            YmoKPDwKL1R5cGUgL0NhdGFsb2cKL1BhZ2VzIDIgMCBSCj4+CmVuZG9iago0IDAgb2JqCjw8Ci9UeXBlIC9QYWdlCi9SZXNvdXJjZXMgPDwKL1hPYmplY3
            QgPDwKL0kgNSAwIFIKPj4KPj4KL01lZGlhQm94IFsgMC4wIDAuMCAzMDAgMjAwIF0KL1BhcmVudCAyIDAgUgovQ29udGVudHMgNiAwIFIKPj4KZW5kb2Jq
            CjUgMCBvYmoKPDwKL1R5cGUgL1hPYmplY3QKL1N1YnR5cGUgL0ltYWdlCi9XaWR0aCAxNgovSGVpZ2h0IDE2Ci9CaXRzUGVyQ29tcG9uZW50IDgKL0ZpbH
            RlciAvSlBYRGVjb2RlCi9Db2xvclNwYWNlIFsgL0luZGV4ZWQgL0RldmljZVJHQiAwIDwwYjQ4NTRiZDk1ZjdmM2FlNDdlZDUzNzVhN2Q4MTBjMmMzNzlk
            YjkzMTZlZmFhNDI1NDJiNTkxYmYyYmM0NmM4PiBdCi9MZW5ndGggMzA0Cj4+CnN0cmVhbQpaIw+OKrqFQl5/v14eo0Z8xP8YN9A4hXQQGkezPKCt4vfep5
            RiJ6wIv3rP20yufmnFAnsjFOD8cKVXkDYxbaT/GWiNfNvpDoGGjUnyfEy0w2vDxGyNb4l8OWaUyiq7Qx38eJNNNmwZAUQtPRWHkVxvML0m+eMvRRYYwc1g
            sIWZdw7143fwtH4nRvSoh5lOR541hMle15vQCn0TmF5dHjnxwg3+lF3oFnpuZ4kjM9jNG0elH6RcWObFd9agacoArgLWDVuSX5nCBP4fhZaBkl9e6flLbf
            IhESdgtyG6yCcyqiY7Yev1BUrs7/uhXJhiMOZe15qLYfgt9nMRGE2wDHH4xrGqcOdKBCz4whD3ckY+qltFm7NWOK5fAUY7EdH4lYccb/BAVH1N5MkSRoJy
            W324CmVuZHN0cmVhbQplbmRvYmoKNiAwIG9iago8PAovTGVuZ3RoIDQ4Cj4+CnN0cmVhbQqjId8+EEqYLzcFFFV6TmojP3Z/81hibDGeLoTFBb/aTWCMFO
            MnBEnevzSEYA/Psh0KZW5kc3RyZWFtCmVuZG9iago3IDAgb2JqCjw8Ci9WIDQKL1IgNAovTGVuZ3RoIDEyOAovUCA0Mjk0OTY3MjkyCi9GaWx0ZXIgL1N0
            YW5kYXJkCi9PIDw1NjZmYTg3M2VlMzNjNzk3Y2QzYjkwNGZkYWRmODE0YWZhMzRkZjlhMzhmNmVkNDFiOTg0ZTJjNmRhMmFhNmY1PgovVSA8NjAxYmVmN2
            IwZWY3MDI2ZGE0YzEzNzEzZTA5YTIyNWEyOGJmNGU1ZTRlNzU4YTQxNjQwMDRlNTZmZmZhMDEwOD4KL0NGIDw8Ci9TdGRDRiA8PAovQXV0aEV2ZW50IC9E
            b2NPcGVuCi9DRk0gL0FFU1YyCi9MZW5ndGggMTYKPj4KPj4KL1N0bUYgL1N0ZENGCi9TdHJGIC9TdGRDRgo+PgplbmRvYmoKeHJlZgowIDgKMDAwMDAwMD
            AwMCA2NTUzNSBmIAowMDAwMDAwMDE1IDAwMDAwIG4gCjAwMDAwMDAxMTMgMDAwMDAgbiAKMDAwMDAwMDE3MiAwMDAwMCBuIAowMDAwMDAwMjIxIDAwMDAw
            IG4gCjAwMDAwMDAzNTUgMDAwMDAgbiAKMDAwMDAwMDkwNiAwMDAwMCBuIAowMDAwMDAxMDA0IDAwMDAwIG4gCnRyYWlsZXIKPDwKL1NpemUgOAovUm9vdC
            AzIDAgUgovSW5mbyAxIDAgUgovSUQgWyA8NjYzMDY0MzMzNjMzNjQ2NTY0NjU2NjYzNjU2MjM2MzUzNzM1NjQ2MzMxMzUzOTY1MzQzNDM3NjIzOTYzNjMz
            Mz4gPDY2MzA2NDMzMzYzMzY0NjU2NDY1NjY2MzY1NjIzNjM1MzczNTY0NjMzMTM1Mzk2NTM0MzQzNzYyMzk2MzYzMzM+IF0KL0VuY3J5cHQgNyAwIFIKPj
            4Kc3RhcnR4cmVmCjEzMTEKJSVFT0YK
            """),
        (kind: "AES-256", base64: """
            JVBERi0xLjMKJeLjz9MKMSAwIG9iago8PAovUHJvZHVjZXIgPGIwMzBiZjMyMzNmNjA1YjcxYmM5Nzk2MmU1ZGQ0ZmI1YTQwYjljZmJlN2QxNzU3NzkxZT
            BiZDU3MTlhZmRjOTc+Cj4+CmVuZG9iagoyIDAgb2JqCjw8Ci9UeXBlIC9QYWdlcwovQ291bnQgMQovS2lkcyBbIDQgMCBSIF0KPj4KZW5kb2JqCjMgMCBv
            YmoKPDwKL1R5cGUgL0NhdGFsb2cKL1BhZ2VzIDIgMCBSCj4+CmVuZG9iago0IDAgb2JqCjw8Ci9UeXBlIC9QYWdlCi9SZXNvdXJjZXMgPDwKL1hPYmplY3
            QgPDwKL0kgNSAwIFIKPj4KPj4KL01lZGlhQm94IFsgMC4wIDAuMCAzMDAgMjAwIF0KL1BhcmVudCAyIDAgUgovQ29udGVudHMgNiAwIFIKPj4KZW5kb2Jq
            CjUgMCBvYmoKPDwKL1R5cGUgL1hPYmplY3QKL1N1YnR5cGUgL0ltYWdlCi9XaWR0aCAxNgovSGVpZ2h0IDE2Ci9CaXRzUGVyQ29tcG9uZW50IDgKL0ZpbH
            RlciAvSlBYRGVjb2RlCi9Db2xvclNwYWNlIFsgL0luZGV4ZWQgL0RldmljZVJHQiAwIDxiZGUxOTJmMjg5M2Y2YjYxMTA1NDhmNTEzMmI3MjhjY2FlMWFh
            MTExZTkyYmI3NWZkOTQ3MDI0ZDlhZjFiMTVlPiBdCi9MZW5ndGggMzA0Cj4+CnN0cmVhbQpRO0ffLduSRIgbtklXB7x8b3AjtskDPpdr7fZ1Qg3tOhd05G
            Pz/M5gmKOpudXYHu/Ge8cAIwD5bloHC+/eORQZhermjCHsT+pCP0nPeEfe3nMdA1I63dKjfkq8CslvdU+1Fk9LdOMfOid0kxQHTBmQj47nIMUawXtoxwME
            MUlCurxEcWTdyc9R8fKWpZjfOxm+aVrahPIDgAVyGumd4Fs/Qotj8CwgRMcjGn4KBQCTKqsiCrT45GH19O3VH1GJcFwQv8K5R3cGNCXhUZFInzIfE9Ku3g
            VyYjPdShitW8kuHkymqhcFHpkq0qrgAgTgexJukfz5pv8s1sPhYhp38yO0iCv8yYVAYUrvlab6NlXGRq5OlYxqLaLM4vsakzKyckCMkG+hjDujvAKDeaxh
            SPEhCmVuZHN0cmVhbQplbmRvYmoKNiAwIG9iago8PAovTGVuZ3RoIDQ4Cj4+CnN0cmVhbQrXtlj7cxBHQsVgIiiyWTfrUENGMH7TdXwMzb76ZRKqycWOoj
            2Hay1M9U5MDWMgH5gKZW5kc3RyZWFtCmVuZG9iago3IDAgb2JqCjw8Ci9WIDUKL1IgNgovTGVuZ3RoIDI1NgovUCA0Mjk0OTY3MjkyCi9GaWx0ZXIgL1N0
            YW5kYXJkCi9PIDw2OTJmZDFkNjMzOWZjMDU4ZThmMDc3NzgyNTkxNjk3NWE0MzkzNzk5YWFkNjExYWM2OThkMGQ2MDViNThkNDU2ZmYyODUzZThjZjU5Mm
            Y1NTM5NTRmMDYxOTg3MzA2MmI+Ci9VIDw0Yzk0YzdiMDUxNTE0MDRiOWNkMmFmYTM5M2JjY2RkMzVlYjZkYWE0ZjVmNzM4NDhiNTdjZmUxM2I3ZjRkMzE2
            M2MzZjZhMzE0MWFhMGQ4OTkyYTQ1YmQ0NjJkZmM0MDg+Ci9DRiA8PAovU3RkQ0YgPDwKL0F1dGhFdmVudCAvRG9jT3BlbgovQ0ZNIC9BRVNWMwovTGVuZ3
            RoIDMyCj4+Cj4+Ci9TdG1GIC9TdGRDRgovU3RyRiAvU3RkQ0YKL09FIDxjM2RlZTgxZWVjOTQ3YjdmMzY1MmI1N2Q3ZmNkNTE0MWNjMzg5NDA5MjM2ZGFi
            ZTY3ZGE3YWU0NGEwN2U3Y2I1PgovVUUgPDQ4ZDUxYWVlYTMyNDkzZDExZDU3MjBhMzIwNDQ2ZTljNzlkM2I2NWUxN2VmNzNiN2ZlNjA5YTFkMTNhYmM0YW
            Q+Ci9QZXJtcyA8MjA3OGM5M2QzYTVlNzEwOGRiMWUxMGM4ODM2YTcxMzk+Cj4+CmVuZG9iagp4cmVmCjAgOAowMDAwMDAwMDAwIDY1NTM1IGYgCjAwMDAw
            MDAwMTUgMDAwMDAgbiAKMDAwMDAwMDExMyAwMDAwMCBuIAowMDAwMDAwMTcyIDAwMDAwIG4gCjAwMDAwMDAyMjEgMDAwMDAgbiAKMDAwMDAwMDM1NSAwMD
            AwMCBuIAowMDAwMDAwOTA2IDAwMDAwIG4gCjAwMDAwMDEwMDQgMDAwMDAgbiAKdHJhaWxlcgo8PAovU2l6ZSA4Ci9Sb290IDMgMCBSCi9JbmZvIDEgMCBS
            Ci9JRCBbIDw2NjMwNjQzMzM2MzM2NDY1NjQ2NTY2NjM2NTYyMzYzNTM3MzU2NDYzMzEzNTM5NjUzNDM0Mzc2MjM5NjM2MzMzPiA8NjYzMDY0MzMzNjMzNj
            Q2NTY0NjU2NjYzNjU2MjM2MzUzNzM1NjQ2MzMxMzUzOTY1MzQzNDM3NjIzOTYzNjMzMz4gXQovRW5jcnlwdCA3IDAgUgo+PgpzdGFydHhyZWYKMTU1OQol
            JUVPRgo=
            """),
    ]

    func testInsertedPagesShowTheirPictures() throws {
        let contents = try file(with: picture(paletteColors: 4), colorSpace: "6 0 R")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).pdf")
        try contents.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let (model, undoManager, _) = try Fixtures.open(PDFFileDocument.emptyPDFData)
        Fixtures.asOneStep(undoManager) { model.insertPages(from: [url]) }
        Fixtures.asOneStep(undoManager) { model.insertPages(fromFileContents: [(name: "a.pdf", data: contents)], inGap: 1) }
        XCTAssertEqual(model.document.pageCount, 2)
        let written = try XCTUnwrap(model.document.dataRepresentation())
        try assertIsRed(PDFDocument(data: written))
    }

    /// A real file, encrypted with AES-256, that has two such pictures on its sixth page.
    func testARealEncryptedFile() throws {
        let contents = try Data(contentsOf: copyOfAssetsFile("fixtures/nta_shikata_r08.pdf"))
        let structure = try XCTUnwrap(PDFStructure(contents))
        XCTAssertNotNil(structure.encryption)
        let repaired = try XCTUnwrap(JPEG2000Palettes.removed(from: contents))
        XCTAssertEqual(repaired.count, contents.count)
        let after = try XCTUnwrap(PDFStructure(repaired))
        let before = structure.encodedStreams(withFilter: "JPXDecode")
        var changed = 0
        for picture in before where structure.bytes.subdata(in: picture.range) != after.bytes.subdata(in: picture.range) {
            changed += 1
            // The picture itself is the same.
            let old = try XCTUnwrap(structure.decrypted(picture)), new = try XCTUnwrap(after.decrypted(picture))
            let mark = Data([0xFF, 0x4F, 0xFF, 0x51])
            XCTAssertEqual(old[try XCTUnwrap(old.range(of: mark)).lowerBound...], new[try XCTUnwrap(new.range(of: mark)).lowerBound...])
        }
        XCTAssertEqual(changed, 2)

        let (model, undoManager, file) = try Fixtures.open(contents)
        XCTAssertEqual(try file.savedData(keepingFile: false), contents)
        // Its permissions allow nobody this without their password, which is not known, so the model is gone around.
        var info = model.documentInfo
        info.title += " (After)"
        file.pdf.documentAttributes = info.applied(to: file.pdf.documentAttributes ?? [:])
        Fixtures.asOneStep(undoManager) { model.registerUndo(actionName: "Document Info", isAddedToFile: true) { _ in } }
        let saved = try file.savedData(keepingFile: false)
        XCTAssertGreaterThan(saved.count, contents.count)
        XCTAssertTrue(saved.starts(with: contents))

        // The saved file shows the pictures when it is opened again, and not without the repair.
        let shown = try darkShare(of: PDFDocument(contents: contents), page: 5)
        XCTAssertGreaterThan(shown, try darkShare(of: PDFDocument(data: contents), page: 5) + 0.01)
        XCTAssertEqual(try darkShare(of: PDFDocument(contents: saved), page: 5), shown, accuracy: 0.001)
    }

    /// How much of a page is not white, from 0 to 1.
    private func darkShare(of document: PDFDocument?, page: Int) throws -> Double {
        let page = try XCTUnwrap(document?.page(at: page)?.pageRef), box = page.getBoxRect(.cropBox)
        let width = Int(box.width), height = Int(box.height)
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                              space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.translateBy(x: -box.minX, y: -box.minY)
        context.drawPDFPage(page)
        let pixels = UnsafeRawBufferPointer(start: try XCTUnwrap(context.data), count: width * height)
        return Double(pixels.count { $0 < 250 }) / Double(pixels.count)
    }
}
