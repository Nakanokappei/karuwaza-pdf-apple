# CLAUDE.md

Guidance for Claude Code, and for anyone else, when working in this repository.

Karuwaza PDF is a PDF viewer and editor for macOS 14+ and iOS/iPadOS 17+: one SwiftUI multiplatform app on Apple's PDFKit. PDFKit and Core Graphics parse, draw and save the PDFs; the features and the interface on top of them are written here.

This is a public repository. Code comments, documents, commit messages, issues and pull requests are in English.

## Commands

`project.yml` is the XcodeGen source; `KaruwazaPDF.xcodeproj` is generated from it. It globs `Sources/` and `Tests/`, so run `xcodegen generate` after adding or removing a file.

```sh
xcodegen generate
xcodebuild -project KaruwazaPDF.xcodeproj -scheme KaruwazaPDF -destination 'platform=macOS' -derivedDataPath build/dd build
xcodebuild -project KaruwazaPDF.xcodeproj -scheme KaruwazaPDF -destination 'generic/platform=iOS Simulator' -derivedDataPath build/dd build
xcodebuild -project KaruwazaPDF.xcodeproj -scheme KaruwazaPDF -destination 'platform=macOS' -derivedDataPath build/dd test
xcodebuild ... test -only-testing:KaruwazaPDFTests/BookmarkEditingTests   # one test class
```

Unit tests run on macOS only (the test bundle is hosted in the macOS app). Shared test PDFs are built in `Tests/Fixtures.swift`. Swift 6 language mode: models and edits are `@MainActor`.

To quit a macOS build, match its executable's full path. An app in the iOS Simulator is a Mac process with the same name, so `killall KaruwazaPDF` stops that too.

## Architecture

- On iOS, `KaruwazaPDFApp` is a `DocumentGroup` over `PDFFileDocument` (a `ReferenceFileDocument` holding one `PDFDocument`). On macOS the documents are `NSDocument`s holding the same `PDFFileDocument`, in windows of tabs (`TabbedWindow.swift`). Edits change the `PDFDocument` in place; save writes it out again, applying the window's `PasswordProtectionSetting`. A document with no pages is saved as the hand-written `emptyPDFData`, because Quartz would write a blank page.
- `ViewerModel` (`@Observable`, one per document view) owns the document, the `PDFView`, the current page, find results and the `UndoManager`. Each feature lives in its own file as `extension ViewerModel` plus its sheet and its buttons; the macOS menu and the iOS page menu use the same button view.
- Undoable changes are enums whose `apply` performs the change and returns its inverse: `PageEdit`, `AnnotationEdit`, `BookmarkEdit`. `ViewerModel.apply(_:actionName:)` registers the inverse with the undo manager. A new kind of edit follows this pattern.
- Changes that must become part of the page itself (Page Numbers & Watermark, Recognize Text's invisible text, Black Out's flattened image) go through `PageRedraw`: it draws the pages again into a new PDF, and `ViewerModel.replacePages(_:for:actionName:)` swaps them in as one `PageEdit.replace`. Keep the `PageRedraw.Result` holder alive until the pages are written.
- The Shortcuts actions (`ShortcutsActions.swift`) run without a window or `ViewerModel`: they call the same processing as the menus on a bare `PDFDocument` and return the saved data. A feature exposed there must not depend on the model or the view.
- The Lounge (`Lounge.swift`, its parts in `Lounge*.swift`) is the history of opened documents: on macOS the tab at the right end of each window, on iOS a sheet.
- Menu commands read the window's model through `@MenuViewerModel`, not `@FocusedValue` directly: on iPadOS the focused value never reaches `Commands`.

## Conventions

- Names follow the words of the interface. Strings go through `Sources/Localizable.xcstrings` with English as the key, plus a Japanese translation.
- Every edit is one undo step. Swap pages with `PageEdit.replace([PageReplacement])`, which also retargets bookmarks and link destinations, instead of calling `removePage`/`insert` directly.
- Anything placed or drawn on a page stays inside its crop box: reuse `ViewerModel.rect(_:keptInside:)` and `ViewerModel.point(_:keptInside:)`.
- Show lengths and text sizes through `LengthUnit` and `TextSizeUnit` (`MeasurementUnits.swift`).
- On macOS, clicking or drawing an annotation must call `ViewerModel.returnKeysToPages()`, or the Delete key still goes to the thumbnail list or the page number field.
- In an `async` XCTest, never write `try` inside an `XCTAssert…` argument; unwrap first with `let x = try XCTUnwrap(...)`. It crashes XCTest's task cleanup.
- Check a finished change on macOS and in the iOS Simulator, and read the saved file back. Say what was not checked.

## PDFKit behavior to know

- Saving rewrites the whole file, with a new Producer and new dates, and flattens the names of nested form fields.
- iOS PDFKit mixes its own OCR of scans into `PDFPage.string`.
- `removePage` clears the destinations of bookmarks and links that point to the page.
- Gradients in an annotation's appearance are broken on save, so notes are drawn in flat shapes.
- An annotation read from a file keeps its stored appearance when resized, so resizing drops it (`stretchDrawing`).
- iOS 26.2 returns a NaN caret on pages with notes (worked around in `CaretRectFix.swift`).
- `PDFView` draws strike-outs and underlines along the page's x axis only (worked around in `MarkupLineFix.swift`). Read the real quad points with `value(forAnnotationKey: .quadPoints)`, never `quadrilateralPoints`.
