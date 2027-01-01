# What Karuwaza PDF writes into a file

A file saved by Karuwaza PDF is an ordinary PDF that every app can show. Some of what the app adds also has an entry of its own, which says what it is, so that it can be changed again after the file was saved and opened. This document describes those entries and the rules of saving, for every version of Karuwaza PDF on any system.

`Tests/FileFormatTests.swift` makes sample PDFs with everything listed here and reads them back. The values shown as examples below are the ones in the samples; a test fails when one of them is missing here. Change this document together with the code.

## In general

- Each annotation described here brings its own look (`/AP`). Apps that do not know the private entry show that look. The look is what counts when a file is shown; the private entry is used only to draw it again, in another size, color or wording.
- A private entry is a text string in the annotation's dictionary. Its key starts with `Karuwaza`.
- The words in a value are in English, whatever the language of the interface, and never change. They are separated by one space.
- `/T`, the author, is the name of the person's account on the Mac where the app gives none, as PDFKit fills it in. PDFKit does not write it for a Caret. It means nothing for what is described here.
- Places and sizes are in points, in the page's own space, unless it says *as shown*.

### Turned pages

Most values have a *rotation*: the page's `/Rotate` when the annotation was placed, as 0, 90, 180 or 270. The drawing is turned against it, to be upright on the page as shown then. It stays as it is when the page is turned later.

For an annotation with the rectangle from (x0, y0) to (x1, y1), a point of the upright drawing, measured from its own lower left, is taken to the page by this matrix:

| Rotation | Matrix |
|---|---|
| 0 | `1 0 0 1 x0 y0` |
| 90 | `0 1 -1 0 x1 y0` |
| 180 | `-1 0 0 -1 x1 y1` |
| 270 | `0 -1 1 0 x0 y1` |

With 90 and 270, the drawing is as wide as the rectangle is high.

### Values that cannot be read

An annotation whose value has an unknown word, or more or fewer words than listed here, is treated as one from another app: it is shown by its look and kept as it is, with its entry. Nothing is guessed.

So a word cannot be added to a value without older versions taking the annotation for a foreign one. What a later version has to say in addition goes under a new key, which older versions keep but do not read. They drop it only when they draw the annotation anew.

## Annotations

| Key | `/Subtype` | What it is |
|---|---|---|
| `KaruwazaMark` | Stamp | A mark of Fill In |
| `KaruwazaOneLineText` | Stamp | Fit Text on One Line |
| `KaruwazaTextInBoxes` | Stamp | Fit Text in Boxes |
| `KaruwazaSignature` | Stamp | A signature, as a picture |
| `KaruwazaSeal` | Stamp | What Add Stamp places, as a picture |
| `KaruwazaPaperStickyNote` | FreeText | Paper sticky note |
| `KaruwazaFilmStickyNote` | FreeText | Film sticky note |
| `KaruwazaArrowStickyNote` | FreeText | Arrow sticky note |
| `KaruwazaCallout` | FreeText | Callout |
| `KaruwazaProofreading` | Caret, StrikeOut | Insert Text and Replace Text |
| `KaruwazaObject` | Stamp | A page object; see [Page objects](#page-objects) |

Highlights, underlines, struck out text, notes, shapes, lines and freehand drawings are the standard annotations of PDF, without a private entry.

### KaruwazaMark

*mark* *rotation* *direction*, such as `Check 0 Horizontal` or `StrikeLine 90 Rising`.

- *mark*: `Check`, `FillSquare`, `FillCircle`, `CircleAround`, `RoundedBoxAround` or `StrikeLine`
- *direction*: which way a strike line runs through the rectangle, in the page's own space: `Horizontal`, `Vertical`, `Rising` (from the lower left to the upper right) or `Falling`. It is written for every mark and means something for `StrikeLine` only.

The color is the annotation's `/C`. Of the marks, only the check is turned by the rotation.

### KaruwazaOneLineText

*rotation* *text*, such as `0 山田 花子`. The text is everything after the first space and may have spaces itself. It is on one line, as large as the rectangle allows, from its left edge and in the middle of its height. The color is `/C`.

### KaruwazaTextInBoxes

*rotation* *number of boxes* *alignment* *hyphens* *text*, such as `0 8 right withoutHyphens 123-4567`.

- *alignment*: `left` or `right`, the end of the row the boxes are filled from
- *hyphens*: `withHyphens` or `withoutHyphens`. The text has its hyphens in either case; `withoutHyphens` leaves them out of the boxes, if the text is a number with each hyphen between digits.
- *text*: everything after the fourth space, as typed

The rectangle is divided evenly into the boxes, and each character, as a reader sees it, is in the middle of its box. A space leaves its box empty. A value with more characters than boxes cannot be read. The color is `/C`.

### KaruwazaSignature and KaruwazaSeal

Always `Handwritten` and `Impression`. Readers go by the key and not by the value. The picture is in the look only, turned already to be upright on the page. Nothing in the file says how a stamp was made, so it cannot be made again from the file. A stamp keeps its proportions when it is resized.

### KaruwazaPaperStickyNote and KaruwazaFilmStickyNote

*rotation* *color*, such as `0 Yellow` or `90 Blue`. The text is the annotation's `/Contents`.

The colors of all sticky notes, in sRGB from 0 to 1:

| Color | Red | Green | Blue |
|---|---|---|---|
| `Red` | 1 | 0.52 | 0.48 |
| `Orange` | 1 | 0.72 | 0.48 |
| `Yellow` | 1 | 0.82 | 0.36 |
| `Green` | 0.72 | 0.89 | 0.62 |
| `Blue` | 0.65 | 0.83 | 0.97 |
| `Purple` | 0.79 | 0.65 | 0.95 |
| `Pink` | 0.98 | 0.70 | 0.80 |

The color is read from the value and not from `/C`, which is there for other apps.

### KaruwazaArrowStickyNote

*part* *pair* *rotation* *color* *pattern*, such as `arrow 3F2504E0 0 Green Stripes`.

- *part*: `arrow`, whose tip is at the left as shown, or `tab`
- *pair*: a name that the arrow and its tab have in common and no other pair on the page has: eight hexadecimal digits
- *color*: as for the other sticky notes
- *pattern*: `Plain`, `Stripes`, `Dots` or `Grid`

New ones are an arrow alone, with the text in its `/Contents`. Earlier versions put a tab at the page's edge with it, such as `tab 3F2504E0 0 Green Stripes`. Then the tab has the text and the arrow has none. A tab is still read, moved along its edge and recolored and deleted with its arrow, but not made any more. The other part is looked for on the same page only, as a copy of the page has the same names.

### KaruwazaCallout

*rotation* *color* *tip x* *tip y* *sheet x* *sheet y* *sheet width* *sheet height*, such as `0 Yellow 0.0 0.0 40.0 60.0 140.0 56.0`.

The places are measured from the lower left of the rectangle, so they still hold after another app has moved the annotation. The rectangle is the smallest that has the tip and the sheet in it. When its size differs by a point or more from that, another app gave the callout another shape, and it is a text box from then on. The text is `/Contents`.

For other apps, `/RD` says where the sheet is, and while there is a tail to see, `/IT` is `/FreeTextCallout` and `/CL` goes from the tip to the edge of the sheet.

### KaruwazaProofreading

On a Caret, the mark that points between two characters:

- `insertion` *turn*, such as `insertion 0`
- `replacement` *name* *turn*, such as `replacement 9C5B94B1 0`

On each StrikeOut that belongs to a replacement: `struck` *name*, such as `struck 9C5B94B1`.

The text to put in is the Caret's `/Contents`. The *turn* is how far the line of text is turned from left to right in the page's own space, counterclockwise: 0, 90, 180 or 270, which for upright text is the page's rotation. The *name* is eight hexadecimal digits, and its parts are looked for on the same page only. A StrikeOut without this entry is text to delete.

## Page objects

The shapes and texts of the vertical toolbar are part of the page's content in a file, and no annotations. To be changed again, they become Stamp annotations while a document is open.

### In the file

The page's `/PieceInfo` has an entry `/KaruwazaPDF` with `/LastModified` and, in `/Private`:

| Entry | Value |
|---|---|
| `/Before` | The stream put before the page's own content. It is `q`. |
| `/After` | The stream put after it. It starts with `Q` and then draws each object, as `q a b c d e f cm /KaruwazaObject1 Do Q`. |
| `/Objects` | The Stamp annotations, each a reference, from the bottom to the top. They are not in the page's `/Annots`. |

Each form drawn is the normal look (`/AP` `/N`) of its Stamp, named in the page's `/Resources` `/XObject`, with a number that is not taken. The matrix puts the look where the Stamp's rectangle is, as PDF says for annotations.

**Opening:** when `/Before` and `/After` are still the first and the last stream of the page's `/Contents`, and everything in `/Objects` is a Stamp with a `/KaruwazaObject`, the two streams, the forms and the entry in `/PieceInfo` are taken out, and the Stamps are put before the page's annotations. Otherwise another app has rewritten the page, and everything stays as it is: the objects are plain content for good.

**Saving** goes the other way, for every file the app writes. A file in which nothing was changed is saved byte for byte.

A file that needs a password to open keeps its objects as plain content, as they are looked for before the password is known.

### KaruwazaObject

A JSON object:

```json
{"kind":"star","fill":{"red":1,"green":0.5,"blue":0},"stroke":{"red":0,"green":0,"blue":0},"strokeWidth":2,"rotation":0,"sides":5,"isFalling":false,"text":"","fontSize":12,"isVertical":false}
```

| Entry | Value |
|---|---|
| `kind` | `rectangle`, `roundedRectangle`, `star`, `line`, `ellipse`, `polygon`, `text` or `areaText` |
| `fill` | The color inside, or of a text. Left out for none; a text without one is black. |
| `stroke` | The color of the outline or line. Left out for none, as it is for text. |
| `strokeWidth` | 0 to 1000 |
| `rotation` | As in [Turned pages](#turned-pages) |
| `sides` | The sides of a polygon or the points of a star, at most 100; 0 for the others |
| `isFalling` | Whether a line goes from the upper left to the lower right, as shown |
| `text` | The words of a text. `text` breaks only where the person did, `areaText` also at the edge of its area. |
| `fontSize` | 0.1 to 10000 |
| `isVertical` | Whether the text is vertical, with its lines from right to left |

Colors have `red`, `green` and `blue` in sRGB, from 0 to 1. The order of the entries means nothing. All but `fill` and `stroke` have to be there. Entries that are not in this table are ignored, and are lost when the object is drawn anew.

An object that cannot be read, such as one of an unknown kind, is still shown and saved as an object, but cannot be changed.

The outline is inside the rectangle by half the width of the stroke, and further where a pointed corner needs it: for a polygon by 1 / sin(90° − 180° / *sides*) times that, for a star by 1 / sin(half the angle at its tip). The inner corners of a star are at 0.45 of its radius. A line is inside by half its width and 3 points. Rounded corners have a radius of 12 points, or half the shorter side.

## Stacking order

The order of a page's `/Annots` is what lies over what, from the bottom to the top, and that of `/Objects` the same for page objects. Page objects are under every annotation, as they are part of the page. When annotations are put in another order, form fields keep their places in `/Annots`.

## Fonts

Text is written in Hiragino Sans, W4 or W5, and the looks have the letters they use embedded. The name of the font is not in any value, so a system without it writes in a font of its own when it draws a text anew. Text that should go on looking the same must not be drawn anew unless the person changes it.

## Saving

There are two ways to save, and which one is used depends on what was changed.

### Adding to the file

The bytes of the file stay as they are, and what was changed is added after them as an incremental update (ISO 32000, 7.5.6):

- changed objects keep their numbers, and keep every entry the app does not know
- the cross-reference section is a table or a stream, as the newest one in the file is
- the first half of `/ID` stays and the second is new
- in an encrypted file, what is added is encrypted with the file's own key

Added this way are: annotations that were added, changed, deleted or put in another order; bookmarks; pages that were turned, moved, inserted or drawn again; what was filled into form fields; Document Info; page objects.

A page keeps its object when it is moved or drawn again, so links, bookmarks and named places go on leading to it. Page labels move with their pages.

### Writing the file anew

What is added leaves the version before in the file, where it can be recovered. So the whole file is written anew when something has to be gone from it: after Black Out, when a page is deleted, and when a form field or an entry of Document Info is emptied. **These must never be saved by adding to the file.** Deleted annotations and bookmarks are the exceptions, and the README says so.

The file is also written anew when password protection is changed, when pages with form fields are inserted, and when the file cannot be added to, such as one whose structure does not hold together, or with an XFA form that is filled in.

A file the app did not write anew itself before is not written over this way: the document is saved under another name, and the original stays as it is.
