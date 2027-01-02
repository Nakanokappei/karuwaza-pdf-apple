# Karuwaza PDF

A PDF viewer and editor for macOS 14 or later and iOS / iPadOS 17 or later. It is one SwiftUI app for all three, in English and Japanese.

Karuwaza PDF is built on Apple's PDFKit. PDFKit and Core Graphics parse, draw and save the PDFs; the features and the interface on top of them are written here. It has no third-party dependencies.

Adobe Acrobat is a reference point for which features a PDF editor should have. This project is not affiliated with or endorsed by Adobe.

This repository is for the Apple platforms. The current version is 0.5.0, still before a first release.

## Features

**Reading**

- Single page or two-up, continuous scrolling, zoom, Actual Size, rulers, and Hide Margins, which enlarges the content without changing the file
- The Hand Tool, in use until another tool is picked: on the Mac a drag moves the page, and on all systems a click or tap selects no annotation, so nothing is changed by mistake
- Find in the document, which ignores the difference between full-width and half-width characters and the spaces and line breaks beside Japanese text
- Thumbnails, bookmarks and a list of comments in the sidebar, which on the Mac are panels like those with tools
- Panels on the Mac: any of them can be a tab beside any other, stand above or below others at the left or right of the pages, be folded to its heading, or float. They show the same in every mode, and what cannot be used in it is dimmed. View > Show Panels hides and shows them all at once. Where a window is narrow, those at the right are icons that open them
- Tabs on the Mac: several PDFs in one window, dragged between windows, and back after Quit
- The Lounge: the documents opened before, with stars, pins, notes, folders, an activity history, and search by name or by the text inside. This record stays on the device
- Release Notes, under Developer Community, below the documents in the Lounge: what changed in each version, read from this repository's releases
- Discussions, below them: the list of this repository's discussions. Reading one and writing a new one happen in your browser

**Editing pages**

- Rotate, delete, reorder, insert and extract pages, all with Undo
- Organize & Combine Pages: the pages of open files, other PDFs and images side by side, with a large preview of the page chosen, to put in order and save as a new file or in the place of one of the files. On the Mac it is a window of its own
- Pages from images, photos and other PDFs; Split File
- Page numbers, headers, footers and watermarks
- Black Out, which turns the marked pages into images so that the text under the black areas is not left on the page

**Drawing on the page** (Mac, in Editing)

- A vertical toolbar with a Selection tool, rectangles, rounded rectangles, stars, lines, ellipses and polygons, text on a line or in an area, horizontal or vertical, and an eyedropper, a measuring tool, Fill and Stroke
- What is drawn becomes part of the page, not an annotation, and can still be selected and changed when the file is opened again
- The vertical toolbar docks at the left or right edge of the window and the horizontal toolbar at the top or bottom; dragged by its grip, either one floats
- Every panel and toolbar has a button at its left that closes it and a menu at its right with its options; View > Panels opens a closed one where it was
- Elements, a panel that lists what is on the current page by what it is: digital signatures, signatures and stamps, what was filled in, annotations, form fields and objects
- Layers, a panel beside it: what lies on the current page, the topmost first, form fields, links and signed signature fields included, with what the file says of each: what it is saved as, and whether it is locked, hidden or printed. Annotations and objects are dragged to another place, or moved with the context menu, and Page Content opens to show what the page itself is made of: containers, drawings, text, pictures and paths, to look at only. Text is listed with its first words, and a click on a part frames it on the page. A layer can be hidden or locked on this screen only, which changes neither the file nor what is printed, and given a name, which is saved with it. The context menu also takes off a lock that the file has, and Flatten into Page makes annotations part of the page, one or all under a heading. For a PDF with layers of its own (optional content), PDF Layers at its end lists them as the file does, and shows or hides them on this screen only

**Marking up and filling in**

- Highlights, underlines, shapes and freehand drawing
- Paper, arrow and film sticky notes, and callouts
- Proofreading marks: insert, replace and delete
- PDF forms, and marks, text on one line and text in boxes for forms without fields
- A signature, drawn or taken from a picture, and stamps: Japanese seals, date stamps, wax seals, and stamps made from a picture. These are pictures, not digital signatures

**Text and output**

- Recognize Text, which adds a searchable text layer to scanned pages, and OCR of one or several files to plain text or Markdown, both with Apple's Vision
- Compress PDF: lower the resolution of images, turn them into JPEGs, take out images chosen from a list, and discard what is not needed
- Export as images or text, and Print
- Password Protection and Document Info
- Shortcuts actions: Rotate Pages, Insert Pages, Recognize Text and Export Text

## Limits

- The app does not check digital signatures. Changes are saved by adding them to the end of the file where that is possible. Where it is not, the whole file is written again, which makes the signature of a signed PDF invalid. The app says so when such a file is opened.
- When a change cannot be added to a PDF, the PDF can only be saved under another name, and the original file stays as it is. On the Mac, Save asks for the name. On iOS, which otherwise saves by itself, the app asks when the document is closed. Until then such a change is in no file, and is lost if the app quits.
- Password Protection writes AES-256. Apps from before about 2010 cannot open such a file. A file that was protected before keeps its encryption and all its passwords until Password Protection is changed.
- After a page is deleted, Black Out, or a form field or a field of Document Info is emptied, and when the password protection is changed, the whole file is written anew, without what was removed. Attached files, scripts, layers, page labels and accessibility tags stay, with these exceptions: Black Out takes out attached files, scripts, metadata and what other apps keep in the file, as they may tell what was under the black areas; the accessibility tags of a deleted or blacked out page go, and all tags where they cannot be told apart.
- A file whose structure is broken is written anew by PDFKit, which leaves out attached files, scripts, layers, page labels and accessibility tags, and encrypts with AES-128.
- A page taken out with Extract Page, Split File or Organize & Combine Pages comes without the scripts, attached files and information of its document.
- What an annotation, a bookmark or a form field was before it was changed, and annotations and bookmarks that were deleted, stay in the saved file, as changes are added to the end. So does the drawing of a page from before Recognize Text, Page Numbers & Watermark, Fill In or Flatten into Page drew it again. None of it is shown, but it can be recovered from the file.
- Pages drawn again by Recognize Text, Page Numbers & Watermark, Fill In or Flatten into Page are added to the file as a whole, so it grows by about their size.
- Black Out leaves bookmark names, Document Info and comments on other pages as they are. Check those yourself.
- On the Mac, the document as it was before each save is kept outside the file, on the same disk, for File > Revert To > Browse All Versions. After Black Out this still holds what was under the black areas. It is not in the PDF itself.
- PDFKit leaves out JPEG 2000 pictures that have a palette of one or four colors in their own container. The app makes them readable as it opens a file, but not in a PDF that needs a password to open. Saving a change by adding it to the file leaves these pictures as they are.
- Existing text in a PDF cannot be edited. JavaScript in PDFs, XFA forms and PDF/A are not supported.
- Only shapes and text drawn with the vertical toolbar can be selected and changed as objects, on the Mac only; iPhone and iPad show them. In a file with an open password they are plain page content once it is opened again, as they are after another app has rewritten the page, or when the page is inserted into another document. Find does not find their text while they are objects. What one was before it was changed or deleted stays in the saved file, as for annotations.
- Page Content in Layers, on the Mac, lists the parts of the page's own content as the file has them, the topmost first. They cannot be changed there, and text that lies together and paths drawn one after the other are one row. Text is listed without words where its font does not tell which letters it shows, and letters only some of which are known have � for the others. Containers are what the app that made the PDF marked, often nothing. The list is not the reading order for screen readers.
- PDF Layers, on the Mac, switches what the page view shows. Thumbnails, pictures, prints and saved files have the layers the file shows, and text on a hidden layer can still be found and selected. A page drawn again, as by Page Numbers & Watermark, keeps the layers it was drawn with.
- Until a layer is switched in PDF Layers, and in everything but the page view, PDFKit shows what the file hides by a combination of layers or as a picture or drawing that belongs to a hidden layer as a whole. An annotation that belongs to a layer is always shown.
- An annotation that the file says is locked or read-only cannot be changed or deleted here until Unlock in the File takes that off, in Layers on the Mac. There is no such command on iPhone and iPad, and no command that locks an annotation in the file.
- What is hidden or locked on this screen only is shown and unlocked again when the document is next opened. Thumbnails go on showing what is hidden.
- The names given in Layers are only known to this app.
- Flatten into Page, on the Mac in Editing, leaves out links, form fields, and annotations that are hidden or locked. What is flattened lies under everything that stays on the page. Text that is not drawn on the page, such as that of a note, is not kept on it. An annotation that has no look in the file yet, such as a highlight just made, gets the one it would be saved with, which can differ a little from the screen.
- An object always lies under the annotations, as it becomes part of the page. Form fields and links keep their place in the stacking order, and so does an annotation that lies under a form field.
- On the Mac, PDFKit shows annotations and form fields that the file says are hidden, except in thumbnails. Layers marks them.
- Links open only places in the document, web pages and email addresses.

## Internet connection

The app connects to the internet for two things, both shown in the Lounge: this repository's releases, for Release Notes, and the list of its discussions. It reads each from `api.github.com` while the Lounge is on screen, at most once an hour, and keeps the answer on the device; if that fails, it may try again sooner. On the Mac the Lounge can be the first thing you see, and then the app connects at launch. It does not connect in the background. To stop it, turn off Release Notes and Discussions under Show in Lounge, at the top of the Lounge. It sends no file names, no history and nothing else about you or your documents; GitHub sees what any connection shows, such as your IP address. Links to web pages, and the discussions themselves, open in your browser.

## Building

You need Xcode and [XcodeGen](https://github.com/yonaskolb/XcodeGen). `KaruwazaPDF.xcodeproj` is generated from `project.yml`.

```sh
xcodegen generate
xcodebuild -project KaruwazaPDF.xcodeproj -scheme KaruwazaPDF -destination 'platform=macOS' -derivedDataPath build/dd build
open "build/dd/Build/Products/Debug/Karuwaza PDF.app"
```

For the iOS Simulator, use `-destination 'generic/platform=iOS Simulator'`. To run on a device, choose your own team and bundle identifier.

The macOS build is signed to run locally. The Shortcuts app runs the actions only from a build signed with a Team ID.

For a Mac app that other people can download, `scripts/build-mac-for-distribution.sh` makes a Release build signed with the "Developer ID Application" certificate in your keychain, and checks the signature. `scripts/notarize-mac-dmg.sh` then has Apple notarize the app and makes the disk image to download.

## Tests

```sh
xcodebuild -project KaruwazaPDF.xcodeproj -scheme KaruwazaPDF -destination 'platform=macOS' -derivedDataPath build/dd test
```

The tests run on macOS and make their own PDFs. A few also use PDFs that are not in this repository, and are skipped without them.

## Finding your way around

| Files in `Sources/` | What they hold |
|---|---|
| `KaruwazaPDFApp`, `PDFFileDocument`, `ViewerModel`, `DocumentView`, `PDFKitView` | The app, reading and saving, and the window of a document |
| `TabbedWindow`, `TabBar`, `TabsMenu`, `TabDragging`, `TabbedWindowRestoration`, `OpenFileLimit` | Windows and tabs on the Mac |
| `Lounge*`, `OpenHistory`, `FolderAccess`, `DocumentTextSearch` | The Lounge |
| `ReleaseNotes`, `Discussions`, `LoungeNews`, `GitHubListSection`, `GitHubList`, `MarkdownText` | Release Notes and Discussions, and reading and keeping lists from GitHub |
| `FileAsRead`, `AppendedSave`, `AppendedAnnotations`, `AnnotationEntries`, `AnnotationLook`, `QuartzLook`, `AppendedBookmarks`, `AppendedPages`, `InsertedPage`, `PageSource`, `AppendedForms`, `FormFieldLook`, `FormFieldBackground`, `PDFStructure`, `PDFVersion`, `PDFEncryption` | Saving changes by adding them to the file, also to an encrypted one |
| `WrittenAnew`, `ContentRemoval` | Writing the whole file anew, without what was removed, and pages as files of their own |
| `JPEG2000Palettes` | Showing pictures PDFKit leaves out |
| `Annotations`, `AnnotationViews`, `ToolPanels`, `AnnotationToolStrip` | Annotation tools and their panels |
| `HandTool` | The Hand Tool, which moves the pages and is in use until another tool is picked |
| `Panel`, `Panels`, `PanelArrangement`, `PanelDocks` | The panels of the Mac: which there are, where each is, and the columns and tabs they are in |
| `PanelHeading`, `PanelDragging`, `FloatingPanel` | What all panels and toolbars of the Mac share: closing, options, dragging and floating |
| `ElementsPanel` | The Elements panel |
| `PageObject*`, `VerticalToolbar` | The shapes and texts drawn into pages, and their tools |
| `LayersPanel`, `Layer`, `PageContentTree`, `PageContentFont`, `LayersOnThisScreen`, `PDFLayers`, `AnnotationFlags` | The Layers panel, what the content of a page is made of, the layers of the PDF itself, what is hidden or locked on this screen only, and what a file says of an annotation: locked, hidden, printed, its name |
| `StackingOrder` | What lies over what on a page |
| `Flattening` | Flatten into Page: making annotations part of the page |
| `HorizontalToolbar`, `ToolbarDocking` | The horizontal toolbar, and docking and floating both toolbars |
| `StickyNote`, `PaperStickyNote`, `ArrowStickyNote`, `FilmStickyNote`, `Callout`, `Proofreading` | The kinds of notes and marks |
| `FillIn*`, `FillMark`, `OneLineText`, `TextInBoxes`, `Signature`, `Seal*`, `InstalledFonts`, `InkPressSettings`, `StampImpression`, `StampInHand`, `DateStamp`, `WaxSeal`, `WaxFigure`, `FacePicture`, `DarkParts`, `PictureChoice` | Filling in, signatures and stamps |
| `PageRedraw`, `BlackOut`, `PageNumbersAndWatermark`, `TextRecognition` | Changes that become part of the page |
| `OCR*`, `PageStraightening` | OCR |
| `OrganizePages*`, `PageDestinations` | Organize & Combine Pages |
| `CompressPDF*`, `PDFCompression`, `DiscardableImages`, `ImagePlacement`, `PDFObjects` | Compress PDF |
| `FilesDialog`, `FilesSession`, `FileListPane`, `OpenDocumentChoice` | The window or sheet, the list of files, open documents and dropped files of Compress PDF, OCR and Organize & Combine Pages |
| `ShortcutsActions` | Shortcuts actions |
| `Fonts` | The fonts of the typefaces Clerical and Blackletter, with their terms |
| `Localizable.xcstrings` | Interface text in English and Japanese |

[CLAUDE.md](CLAUDE.md) describes the architecture and the PDFKit behavior worth knowing before a change. [docs/glossary.md](docs/glossary.md) lists the words of the interface that the code calls something else. [docs/file-format.md](docs/file-format.md) describes what the app writes into a PDF beyond what every PDF has. [docs/versioning.md](docs/versioning.md) has the rule for version numbers.

The app icon is a placeholder, made with ChatGPT.

## License

Copyright 2026 Nakano Kappei. Licensed under the [Apache License 2.0](LICENSE).

The license covers the code. It does not give permission to use the name "Karuwaza PDF" for your own version, beyond saying where it came from.

It does not cover the typeface Clerical of the stamps either, the free font Aoyagi Reisho Shimo (青柳隷書しも), written by the calligrapher Aoyagi Kozan and made into a font by SIMO, who holds the copyright. It is in [`Sources/Fonts`](Sources/Fonts) as it was published, with the two documents its author asks to pass on together with it. By its terms it may be used for any purpose, commercial ones too, and given to others free of charge, but not for a fee. To sell a version of this app, take the font out of it first.

Nor does it cover the typeface Blackletter of the wax seals, UnifrakturCook by j. 'mach' wust and Peter Wiegel. It is there too, unchanged, under the [SIL Open Font License 1.1](Sources/Fonts/UnifrakturCook/OFL.txt).
