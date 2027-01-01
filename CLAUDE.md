# CLAUDE.md

Guidance for Claude Code, and for anyone else, when working in this repository.

Karuwaza PDF is a PDF viewer and editor for macOS 14+ and iOS/iPadOS 17+: one SwiftUI multiplatform app on Apple's PDFKit. PDFKit and Core Graphics parse, draw and save the PDFs; the features and the interface on top of them are written here.

This is a public repository. Code comments, documents, commit messages, issues and pull requests are in English.

## Commands

`project.yml` is the XcodeGen source; `KaruwazaPDF.xcodeproj` is generated from it. It globs `Sources/` and `Tests/`, so run `xcodegen generate` after adding or removing a file. The generated project is tracked: commit it together with the change.

```sh
xcodegen generate
xcodebuild -project KaruwazaPDF.xcodeproj -scheme KaruwazaPDF -destination 'platform=macOS' -derivedDataPath build/dd build
xcodebuild -project KaruwazaPDF.xcodeproj -scheme KaruwazaPDF -destination 'generic/platform=iOS Simulator' -derivedDataPath build/dd build
xcodebuild -project KaruwazaPDF.xcodeproj -scheme KaruwazaPDF -destination 'platform=macOS' -derivedDataPath build/dd test
xcodebuild ... test -only-testing:KaruwazaPDFTests/BookmarkEditingTests   # one test class
```

Unit tests run on macOS only (the test bundle is hosted in the macOS app). Shared test PDFs are built in `Tests/Fixtures.swift`. A few tests use PDFs from `../Karuwaza-assets`, which is not published, and are skipped without it; report skipped tests as not checked. Swift 6 language mode: models and edits are `@MainActor`.

To quit a macOS build, match its executable's full path. An app in the iOS Simulator is a Mac process with the same name, so `killall KaruwazaPDF` stops that too.

To raise the version, follow `docs/versioning.md`; `VersionNumberTests` checks that the two numbers in `project.yml` match.

## Architecture

"Finding your way around" in `README.md` lists which files hold which feature.

- On iOS, `KaruwazaPDFApp` is a `DocumentGroup` over `PDFFileDocument` (a `ReferenceFileDocument` holding one `PDFDocument`). On macOS the documents are `NSDocument`s holding the same `PDFFileDocument`, in windows of tabs (`TabbedWindow.swift`). Edits change the `PDFDocument` in place; save writes it out again, applying the window's `PasswordProtectionSetting`. On macOS only Save writes the file (`autosavesInPlace` is false), so AppKit asks on closing and on Quit whether to save the changes; iOS saves by itself, except what cannot be added to the file. A document with no pages is saved as the hand-written `emptyPDFData`, because Quartz would write a blank page.
- Saving keeps the file as read where it can (`FileAsRead.swift`, `AppendedSave.swift`): an unchanged document is saved byte for byte, and changes are added after the bytes as an incremental update, for which `PDFStructure.swift` reads the object numbers PDFKit does not tell. `FileAsRead` belongs to the `PDFDocument` and decides: `registerUndo` takes every edit for one PDFKit has to write unless it says `isAddedToFile`. It holds on to the annotations, bookmarks and pages as they were read, and tells by their identity which object in the file each one is, so call `annotationsWillChange`, `bookmarksWillChange` or `pagesWillChange` before changing them.
- Never add to a file to remove something (Black Out, a deleted page, an emptied field): the version before stays readable in it. Deleted annotations and bookmarks are the exceptions, and the README says so. An edit that redraws pages to take something out passes `removesContent` to `replacePages`, and says before it where the original stays, as `blackOutConsequences` does.
- What is added keeps every object of the file and every entry nobody here knows. `AppendedAnnotations.swift` has PDFKit write the document in memory, takes the added annotations out of that, and gives a changed one only the entries PDFKit writes differently than before; a new way to change an annotation in place has to be in `AnnotationEdit.changedInPlace`. `AppendedPages.swift` moves pages within the page tree and gives a page drawn again its new drawing under its old object, so links and named places go on leading to it; page labels move with their pages. `AppendedBookmarks.swift` writes names and links between bookmarks itself. `AppendedForms.swift` compares the fields with the file, as PDFKit fills them in by itself, and takes the names of checked states from the file: PDFKit garbles those that are not ASCII.
- What is added to an encrypted file is encrypted with the file's own key (`PDFEncryption.swift`), for which `FileAsRead` keeps the password the document was opened with, in memory only. When a file cannot be added to (`PDFFileDocument.isOnlyWrittenAnew`), it stays as it is, and the PDF can only be saved under another name. `savedData(keepingFile:)` refuses to write over the file. Nothing is said of it on opening or while editing: on the Mac, Save says it and opens the save panel (`TabbedDocument.saveAsNewFile`), and the new file is one written here (`mayBeWrittenAnew`), saved in place from then on. On iOS the automatic save fails without a word, and closing asks (`mayClose` in `DocumentClosing.swift`), so every way of closing a document has to go through that.
- Page objects (`PageObject.swift`) are the shapes and texts of the vertical toolbar. In a file they are part of the page's content; open, each is a Stamp with its description under `/KaruwazaObject`, so moving, resizing, undo and printing are those of annotations. `PageObjectFile` changes one into the other on the bytes: `liftedOut` when a file is opened, `drawnIntoPages` on everything that is written, so call it wherever a new output is added. A file saved unchanged stays byte for byte. Lists and tools of annotations leave out `isPageObject`; changing one needs `canEditDocument`. Their order on the page is part of the drawing, so `AnnotationEdit` keeps it (`objectsAbove`) and `AppendedAnnotations` writes it.
- `ViewerModel` (`@Observable`, one per document view) owns the document, the `PDFView`, the current page, find results and the `UndoManager`. Each feature lives in its own file as `extension ViewerModel` plus its sheet and its buttons; the macOS menu and the iOS page menu use the same button view.
- Undoable changes are enums whose `apply` performs the change and returns its inverse: `PageEdit`, `AnnotationEdit`, `BookmarkEdit`. `ViewerModel.apply(_:actionName:)` (`applyBookmarkEdit` for bookmarks) checks that the change is allowed and registers the inverse. A new kind of edit follows this pattern. Every edit to the document registers its undo through `ViewerModel.registerUndo`, which also raises `revision` so that views refresh; Document Info, Password Protection and Clear Form call it directly.
- `DocumentMode.swift` alone decides what each mode allows: Viewing (fill in and sign), Reviewing (annotations) and Editing (pages, page objects, the document and annotations). Menus, buttons and keys ask `canFillForms`, `canAnnotate`, `canEditDocument` or `fillInPlacement`, and the edit itself asks again before it changes anything. Bookmarks a reader puts on pages can be changed in every mode, and Undo and Redo are never refused.
- Changes that must become part of the page itself (Page Numbers & Watermark, Recognize Text's invisible text, Black Out's flattened image) go through `PageRedraw`: it draws the pages again into a new PDF, and `ViewerModel.replacePages(_:for:actionName:)` swaps them in as one `PageEdit.replace`. Marks, text and signatures drawn into a page in Viewing go through `drawIntoPage` and `replaceFilledInPage` instead. Both ways keep the `PageRedraw.Result` holder alive with the document (`keepAlive`); when redrawn pages go anywhere else, such as into another document, keep the holder alive until that document is written.
- Organize & Combine Pages (`OrganizePagesSession.swift`) lays out copies of the pages in a document with a `ViewerModel` of its own, so it uses the sidebar's `ThumbnailList` and `PageEdit`s with an Undo of its own. The list of files is read from the order of the pages, and bookmarks and links are recorded when a file is taken up, as moving its pages clears them. The pages are only ever written to a file: a new one, or in the place of a file of the list. On the Mac a tab that has that file open keeps its version (`TabbedDocument.isFileReplaced`): it is not read again, is not saved by itself, and asks on closing and on Quit; on iOS UIKit reads the file again. It shares its window or sheet and its list of files with OCR and Compress PDF (`FilesDialog.swift`, `FileListPane.swift`; `FilesSession` for the latter two): on the Mac the app has one window for them, which is modal; on iOS each is a sheet.
- Compress PDF (`PDFCompression.swift`) works on the bytes PDFKit writes, not on any file: `PDFObjects` reads only that plain kind (one table, no packed objects), changes the pictures and packs the rest. Colors are never converted; ImageIO writes four-color JPEGs upside down, so their values are turned first. Images chosen from a list (`DiscardableImages.swift`) are replaced by an empty drawing, so what draws them still finds something. A result that is not smaller is not offered, unless such an image was taken out of it.
- On the Mac each window has a horizontal toolbar (`HorizontalToolbar`) and a vertical one (`VerticalToolbar`). `Toolbars` (`ToolbarDocking.swift`) holds where they are, for all windows; a floating one is a `FloatingPanel` like an annotation panel. `DockedToolbars` keeps the document's view the same view wherever they dock, as another would make a new `PDFView`. One tool is picked at a time: `annotationTool` or `pageObjectTool`.
- The menu bar's Tools menu has the tools of the vertical toolbar and those that fill in, and a submenu Annotate with what is for annotations only.
- The Shortcuts actions (`ShortcutsActions.swift`) run without a window or `ViewerModel`: they call the same processing as the menus on a bare `PDFDocument` and return the saved data. A feature exposed there must not depend on the model or the view.
- The Lounge (`Lounge.swift`, its parts in `Lounge*.swift`) is the history of opened documents: on macOS the tab at the right end of each window, on iOS a sheet.
- `GitHubList` is the only code that connects to the internet. `LoungeView.readNews` has it ask GitHub when the Lounge is really before the person (`ShownAction`: on macOS every window has a hidden Lounge), at most once an hour, and it keeps the answer; a section turned off under Show in Lounge is not asked for; nothing about the person or their documents goes into a request. Its sections at the end of the Lounge's list share `GitHubListSection`. Release notes are shown with `MarkdownText`, which loads no pictures and drops links that `LinkPolicy` does not open; titles and names of discussions are shown as plain text (`Text(verbatim:)`), and their pages are opened by number, never by an address from the answer.
- Menu commands read the window's model through `@MenuViewerModel`, not `@FocusedValue` directly: on iPadOS the focused value never reaches `Commands`.

## Conventions

- Names follow the words of the interface; `docs/glossary.md` lists where they differ, such as "Stamp", which is `Seal` in the code. Strings go through `Sources/Localizable.xcstrings` with English as the key, plus a Japanese translation.
- Every edit is one undo step. Swap pages with `PageEdit.replace([PageReplacement])`, which also retargets bookmarks and link destinations, instead of calling `removePage`/`insert` directly.
- Anything placed or drawn on a page stays inside `page.shownArea` (the crop box, or less while Hide Margins is on): reuse `ViewerModel.rect(_:keptInside:)` and `ViewerModel.point(_:keptInside:)`.
- Show lengths and text sizes through `LengthUnit` and `TextSizeUnit` (`MeasurementUnits.swift`).
- On macOS, clicking or drawing an annotation must call `ViewerModel.returnKeysToPages()`, or the Delete key still goes to the thumbnail list or the page number field.
- In an `async` XCTest, never write `try` inside an `XCTAssert…` argument; unwrap first with `let x = try XCTUnwrap(...)`. It crashes XCTest's task cleanup.
- Check a finished change on macOS and in the iOS Simulator, and read the saved file back. Say what was not checked.

## PDFKit behavior to know

- When PDFKit saves, it rewrites the whole file, with a new Producer and new dates, flattens the names of nested form fields, and drops what it does not know: attached files, scripts, layers, page labels, tags, output intents, named destinations and more (`InformationFixture` in the tests lists them).
- Given back an entry of `documentAttributes` it does not know, PDFKit saves none of them, the title included.
- iOS PDFKit mixes its own OCR of scans into `PDFPage.string`.
- Writing a page moves the corner of its media box to (0, 0), and its content along. A page drawn again from the written bytes is moved back by `PageRedraw.Source.draw(in:)`: use that, never `drawPDFPage(source.drawing)`.
- PDFKit and ImageIO drop JPEG 2000 pictures with a palette of one or four colors in their container. `PDFDocument(contents:)` (`JPEG2000Palettes.swift`) gives PDFKit a copy of the file without these palettes, of the same length, and `FileAsRead` keeps the bytes as they were read. Open every file whose pages are shown or taken over with it, not with `PDFDocument(data:)` or `PDFDocument(url:)`. A file that needs an open password is read as it is.
- `removePage` clears the destinations of bookmarks and links that point to the page.
- Gradients in an annotation's appearance are broken on save, so notes are drawn in flat shapes.
- An annotation read from a file keeps its stored appearance when resized, so resizing drops it (`stretchDrawing`).
- iOS 26.2 returns a NaN caret on pages with notes (worked around in `CaretRectFix.swift`).
- `PDFView` draws strike-outs and underlines along the page's x axis only (worked around in `MarkupLineFix.swift`). Read the real quad points with `value(forAnnotationKey: .quadPoints)`, never `quadrilateralPoints`.
