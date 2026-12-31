import PDFKit
import XCTest
@testable import KaruwazaPDF

/// How the Annotate menu is divided into categories, and which of them each mode can use.
@MainActor
final class AnnotationCategoryTests: XCTestCase {
    /// Every tool is listed once: in a category, among the tools that select, or in a sheet.
    func testEveryToolIsListedOnce() {
        let listed = AnnotationTool.selecting + AnnotationCategory.allCases.flatMap(\.tools)
        let inSheets = AnnotationTool.allCases.filter(\.placesPicture)
        XCTAssertEqual((listed + inSheets).map(\.rawValue).sorted(), AnnotationTool.allCases.map(\.rawValue).sorted())
        XCTAssertEqual(AnnotationTool.selecting, [.selectText, .selectAnnotation])
        XCTAssertEqual(AnnotationCategory.allCases.flatMap(\.markups).map(\.rawValue).sorted(),
                       TextMarkup.allCases.map(\.rawValue).sorted())
    }

    /// A tool belongs to Fill In or Signature & Stamp exactly when it is one that fills in, as the
    /// mode that allows it is asked by category in the menu and by `isFillIn` when it is used.
    func testFillingInCategoriesMatchTheTools() {
        for tool in AnnotationTool.allCases {
            XCTAssertEqual(tool.isFillIn, tool.category == .fillIn || tool.category == .signatureAndSeal, tool.rawValue)
        }
    }

    /// Viewing fills in; Reviewing and Editing annotate; the color can always be chosen, and the layers seen.
    func testCategoriesFollowTheMode() {
        let annotating: Set<AnnotationCategory> = [.markers, .stickyNotes, .proofreading, .shapes, .color, .layers]
        let expected: [DocumentMode: Set<AnnotationCategory>] = [
            .viewing: [.fillIn, .signatureAndSeal, .color, .layers], .reviewing: annotating, .editing: annotating,
        ]
        for (mode, categories) in expected {
            let (model, _) = Fixtures.model(for: Fixtures.document(pages: [{ Fixtures.drawText("Text", in: $0) }]), mode: mode)
            XCTAssertEqual(Set(AnnotationCategory.allCases.filter(model.canUse)), categories, mode.rawValue)
        }
    }

    /// The tool strip lists the picked tool's category, and goes when the tool is ended.
    func testToolStripFollowsThePickedTool() {
        let (model, _) = Fixtures.model(for: Fixtures.document(pages: [{ Fixtures.drawText("Text", in: $0) }]), mode: .editing)
        for tool in AnnotationTool.allCases {
            model.annotationTool = tool
            XCTAssertEqual(model.toolStripCategory, tool.category, tool.rawValue)
            model.endAnnotationTool()
            XCTAssertEqual(model.annotationTool, .selectText, tool.rawValue)
            XCTAssertNil(model.toolStripCategory, tool.rawValue)
        }
    }

    /// While areas are marked for Black Out, drags do not reach the tool, so its strip stays away.
    func testToolStripStaysAwayFromBlackOut() {
        let (model, _) = Fixtures.model(for: Fixtures.document(pages: [{ Fixtures.drawText("Text", in: $0) }]), mode: .editing)
        model.startBlackOut()
        model.annotationTool = .rectangle
        XCTAssertTrue(model.isMarkingBlackOut)
        XCTAssertNil(model.toolStripCategory)
    }

    /// A tool offers the color that what it adds really gets.
    func testToolsOfferTheirOwnColors() {
        for tool in AnnotationTool.allCases {
            let expected: [AnnotationToolOption] = switch tool.category {
            case nil, .signatureAndSeal: []
            case .stickyNotes:
                tool == .arrowStickyNote ? [.stickyNoteColor, .pattern] : [.stickyNoteColor]
            default: [.color]
            }
            XCTAssertEqual(tool.options, expected, tool.rawValue)
        }
    }
}
