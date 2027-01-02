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

Highlights, underlines, struck out text, notes, shapes, lines and freehand drawings are the standard annotations of PDF, without a private entry of this kind.

Any annotation but a form field or a link can also have a `KaruwazaName`; see [below](#karuwazaname).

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

### KaruwazaName

The name the person gave the annotation in Layers, such as `Seal of the company`: any text, never empty. Without a name there is no entry. It is not drawn, and stays when the annotation is drawn anew. An annotation from another app can have one too. A page object has its name in its [KaruwazaObject](#karuwazaobject).

What is hidden or locked on this screen in Layers is not written at all. Unlock in the File takes ReadOnly (64), Locked (128) and LockedContents (512) out of `/F` and leaves the other flags.

## Looks of the standard annotations

Highlights, underlines, struck out text, notes, shapes, lines and freehand drawings get a look written from their own entries. It is a Form with the `/BBox` `[0 0 width height]` of the annotation's rectangle and no `/Matrix`, in the space whose corner is the lower left of the rectangle. So the look stays the same when the annotation is moved, and when the page is turned or its `/MediaBox` starts elsewhere than at zero. What reaches over the rectangle is cut off.

The color is that of `/C`, written with `g`, `rg` or `k` and their capitals. An opacity below 1 is in the look only, as `/ca` or `/CA` of a graphics state. The width of a line is that of `/BS` or `/Border`, and 1 where there is none or it is 0. Dashes are drawn where `/BS` has `/S` `/D`.

| `/Subtype` | How it is drawn |
|---|---|
| Highlight | For each four points of `/QuadPoints`, a strip filled with the blend mode `Multiply`, so that the text under it can be read; see below. New ones have an opacity of 0.5. |
| Underline | A line along the lower edge of each four points, 0.08 times as thick as the letters are high. It is moved up the page by its thickness, whichever way the text runs. The rectangle of turned text has room for that. |
| StrikeOut | The same line through the middle of the letters, without being moved. |
| Ink | Each stroke by itself, with round joins, and round ends unless it has dashes |
| Square, Circle | The inside in the color of `/IC`, then the line, both along the rectangle made smaller by half the width of the line on each side |
| Line | From one point of `/L` to the other, then its ends |
| Text | The icon of `/Name`; see below |

The four points are the upper left, upper right, lower left and lower right corner of a line of text, as it is read. How high the letters are is the distance from the first point to the third.

**The strip of a highlight** has round ends. With *h* for the height of the letters, measured along and across the text from the middle of its left end, the upper half of that end is a curve from (0, 0) to (0.2 *h*, 0.4 *h*) with the control points (0, 0.2 *h*) and (0.1 *h*, 0.4 *h*). The other three quarters mirror it, and straight lines join the two ends. So a tenth of the height is left out above and below.

**The ends of a line**, for a line of the width *w*:

- `OpenArrow` and `ClosedArrow`: the corners behind the tip are 3 *w* back along the line and 1.5 *w* to each side
- `Square`, `Circle` and `Diamond`: 1.5 *w* from the end of the line to each side, along the axes of the page
- All but `OpenArrow` are filled with `/IC`, if there is one. Ends with other names are not drawn.

**The icon of a note** is drawn in the color of `/C` with a black line of 1 point and round joins, in the rectangle made smaller by half a point on each side. Where the sides of that count as 1, the sheet of `Note` has the corners (0.08, 0), (0.08, 1), (0.92, 1), (0.92, 0.25) and (0.71, 0), and its fold goes from (0.92, 0.25) over (0.71, 0.25) to (0.71, 0). New notes are 24 points wide and high and have no `/Name`, which means `Note`. The icons `Comment`, `Key`, `Help`, `NewParagraph`, `Paragraph` and `Insert` of other apps are in `Sources/AnnotationLook.swift`; any other name is drawn as `Note`.

An annotation that has a look in the file keeps it, whoever wrote it, until its color or size is changed. Then the new look takes the place of the whole `/AP`. One that has none gets none when it is only moved or given another text.

**The version of the file.** The looks of highlights, underlines and struck out text need transparency, which came with PDF 1.4. In a file that says it is older, PDFKit ignores them and shows a highlight in full color. So when such a look is added to a file whose header and catalog both say less than 1.4, the catalog gets `/Version` `/1.7`. Nothing else raises the version. A file that is written anew says 1.7 in its header where PDFKit wrote less than 1.4.

A file that is written anew here has these looks too. Only where PDFKit has to write it do they have other operators, which look the same.

## Looks of what is drawn here

The annotations with a private entry for their drawing, all in the [table](#annotations) but the StrikeOut of a replacement, bring a look that is drawn for them. It is a Form with the `/BBox` `[0 0 width height]` of the rectangle and no `/Matrix`, in the space whose corner is the lower left of the rectangle, as for the standard annotations. So the drawing is turned in its content, as in [Turned pages](#turned-pages), and not by the Form.

- `/AP` has an `/N` and nothing else.
- Words are text and not outlines. The Form's `/Resources` have the fonts, pictures, color spaces and graphics states it needs.
- A paper, arrow or film sticky note, a callout and a mark are drawn in sRGB. Words on a sticky note are black.
- Every stamp but wax is drawn with the blend mode `Multiply`, so that the print under it shows through. So is the film of a film sticky note, with an opacity of 0.25; its tab covers what is under it. The Form is no transparency group, so that this reaches the page. A signature is see-through only as its picture is.
- What is the same in several looks that are added together, such as a color space or a font with the same letters, is one object in the file.

On Apple systems the content and the resources are those Quartz writes for a page with this drawing (`Sources/QuartzLook.swift`). The operators are not part of the format: another system only has to draw the same.

These looks need no later version of the file, unlike those of text markup: PDFKit shows them, and what shows through them, in a file of version 1.3 too.

The look is made once, when the annotation is placed or drawn anew. An annotation read from a file keeps its look there until the person gives it another size, color or wording. A moved one keeps it, except for a callout, whose tail is drawn anew. Pictures are never drawn from the file; a signature or a stamp that is resized has its look stretched. A signature given another color gets a new picture, made from the look it had.

## Looks of form fields

What is filled into a field is saved with a new look, unless it is a button whose look is in the file: a check box or radio button goes on using that, by the name of its state. A field that was not changed keeps everything it has. The look is a Form with the `/BBox` `[0 0 width height]` of the field and no `/Matrix`, and `/AP` has an `/N` and nothing else. The page's `/Rotate` does not turn it.

The measures below are those of the looks PDFKit draws, so that a field looks the same before and after saving, but for two cases in which PDFKit loses a part of the text: a turned field, and a text that breaks on a single line. PDFKit draws typed text from the value of the field and not from its look, so in these two cases other apps that use it go on showing it otherwise. Karuwaza PDF has it draw the text as the look does (`Sources/FormFieldTextFix.swift`). All are in points, from the lower left corner of the field, which is *w* wide and *h* high. The font, its color and its size are those of `/DA`: the size is rounded to a whole number, and is 12 where it is 0 or missing. A color in CMYK is drawn black. Where a font cannot be had, another stands in for it, and which one is up to the system. The text stays text, with its letters embedded, to be found and copied.

**Turned fields**: where `/R` of `/MK` is 90 or 270, everything below is drawn for a field that is as wide as this one is high, and as high as it is wide, and then turned counterclockwise by `/R` in the content, not by the Form. Check boxes and radio buttons are not turned, nor is a field with 180, in which no text is lost: PDFKit heeds no `/R`.

**Fields with typed text**

- The background of `/MK` is 1 inside the field, and its border 1 wide and as a whole inside the field, whatever `/BS` says. Both are drawn only for a field without a look in the file. Otherwise that look stays under the text, without its letters: every operator is kept but `Tj`, `TJ`, `'` and `"`. It is a Form called `/KaruwazaBackground` in the `/Resources` `/XObject` of the new look, which draws it first, fitted to the field as PDF says for annotations. A field filled in again goes on using the same one. There is none when nothing is left without the letters.
- The text is 3 from the left and right edge, and placed by `/Q`. Each letter is written by itself, without ligatures, so that it is copied as it was typed.
- On one line, the size is made smaller by 1 until the text is no wider than *w* and no higher than *h*, measured in the font of the system, but not smaller than 4. In its own font the text may still break into lines between the margins. Where not all of them are seen then, the size goes on getting smaller until they are, down to 4. Another system measures in the font it draws with from the start. The text is in the middle of the height, or begins at the top when it is higher than the field.
- On several lines, the size stays. The first line begins 3 below the top, and lines break at the edge.
- In boxes (`/Ff` Comb with a `/MaxLen`), each character is followed by the same additional space: the width of a box, *w* / `/MaxLen`, less the average width of the characters.

**Menus**

- The background covers the field. The border is as wide as `/BS` says, or 1, and as a whole inside the field; there is none with a width of 0.
- The chosen text is 2 from the left, in its full size, whatever `/Q` says. Its top is (*h* − size) / 2 below that of the field, rounded up, and its baseline another 1 and the ascent, rounded up, below.
- At the right end is a gray disk (0.5) with a diameter of 9, its center 8 from the edge, with a white triangle that points down.

**Lists**

- Background and border are as for a menu. Each choice has a row as high as the size and 2 more, from the top of the field on, as far as there is room. Its text is 1 from the left, and under it is a gray line (0.5), 0.2 wide.
- The row of the choice that is made is light gray, 220 of 255, or on iOS 242, 242 and 247. It is the same in Dark Mode.

**Check boxes and radio buttons** that have no look in the file get two, `/Yes` and `/Off`. They are written from the shape alone, as those of the [standard annotations](#looks-of-the-standard-annotations) are. The outline is black where `/MK` has no color for it, and the mark has the color of `/DA`. The caption (`/CA`) is not heeded.

- A check box has a background and an outline on the edge of the field, 1 wide, so that its outer half is cut off. The tick is a line 1.5 wide in the largest square in the middle of the field, by (0.15, 0.45), (0.35, 0.25) and (0.85, 0.75) of its side.
- A radio button is the circle in that square, with an outline inside it as wide as `/BS` says, but 1 for 0. Its dot is half as wide as the circle.

The file is not added to when a field is emptied (see [Saving](#saving)).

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
| `name` | The name the person gave it in Layers. Left out for none. |

Colors have `red`, `green` and `blue` in sRGB, from 0 to 1. The order of the entries means nothing. All but `fill`, `stroke` and `name` have to be there. Entries that are not in this table are ignored, and are lost when the object is drawn anew.

An object that cannot be read, such as one of an unknown kind, is still shown and saved as an object, but cannot be changed.

The outline is inside the rectangle by half the width of the stroke, and further where a pointed corner needs it: for a polygon by 1 / sin(90° − 180° / *sides*) times that, for a star by 1 / sin(half the angle at its tip). The inner corners of a star are at 0.45 of its radius. A line is inside by half its width and 3 points. Rounded corners have a radius of 12 points, or half the shorter side.

## Stacking order

The order of a page's `/Annots` is what lies over what, from the bottom to the top, and that of `/Objects` the same for page objects. Page objects are under every annotation, as they are part of the page. When annotations are put in another order, form fields keep their places in `/Annots`.

## Fonts

Text is written in Hiragino Sans, W4 or W5, and the looks have the letters they use embedded. Each set of letters is a font of its own, whose tag, the six capitals before its name, comes from the font's data: no two different ones in a file have the same. The name of the font is not in any value, so a system without it writes in a font of its own when it draws a text anew. Text that should go on looking the same must not be drawn anew unless the person changes it.

## Saving

There are two ways to save, and which one is used depends on what was changed.

### Adding to the file

The bytes of the file stay as they are, and what was changed is added after them as an incremental update (ISO 32000, 7.5.6):

- changed objects keep their numbers, and keep every entry the app does not know
- the cross-reference section is a table or a stream, as the newest one in the file is
- the first half of `/ID` stays and the second is new
- in an encrypted file, what is added is encrypted with the file's own key

Added this way are: annotations that were added, changed, named, unlocked, deleted or put in another order; bookmarks; pages that were turned, moved, inserted or drawn again; what was filled into form fields; Document Info; page objects.

**An inserted page** is copied out of the file it comes from, object by object: what it draws, with its fonts and pictures as they are there, its boxes, its `/Rotate`, `/UserUnit` and `/Group`, what it takes from the page tree, and its annotations with every entry, also those the app does not know. What belongs to the other document stays there:

- of the page: scripts (`/AA`), `/Metadata`, `/PieceInfo`, `/StructParents` and every entry not named above; page objects are plain content from then on
- of an annotation: `/AA`, `/PA`, `/OC`, `/StructParent`, `/AF`, and attached files, sounds, films and models. Of the actions only those of a link stay that lead somewhere (`GoTo`, `GoToR`, `URI`, `Named`), without `/Next`.
- the names of places, which are written as the places they stand for. A link to a page that was not inserted leads nowhere.
- of the form: scripts, signatures, and the form as XFA
- layers. A page that draws with layers, or that leads to another part of its document, is drawn again first, so that only what is seen of it is in the file. So is one whose file does not hold together.

**Form fields** on an inserted page become fields of the form here, with copies of the fields they are below. A field at the top whose name is taken gets a number after it ("Name 2"), as two of one name would be one field. `/DA` and `/Q` of its own form are written into the field, and the fonts of its `/DR` are added to the one here where their names are free.

**A page drawn again** gets the content, the resources and the group of the PDF made for the drawing. Its other entries stay but for `/Thumb` and `/StructParents`.

**The entries of an annotation** that was added here are written by the app itself, and of a changed one only those that are different. `/Rect` is the rectangle the look is made for.

A page keeps its object when it is moved or drawn again, so links, bookmarks and named places go on leading to it. Page labels move with their pages.

### Writing the file anew

What is added leaves the version before in the file, where it can be recovered. So the whole file is written anew when something has to be gone from it: after Black Out, when a page is deleted, and when a form field or an entry of Document Info is emptied. **These must never be saved by adding to the file.** Deleted annotations and bookmarks are the exceptions, and the README says so.

The file is also written anew when password protection is changed, and when it cannot be added to, such as one with an XFA form that is filled in.

The changes are added in memory first, as above. Then the objects something leads to are written into a new file, and nothing else: no object that is not used, and no earlier version. Objects are numbered anew, streams keep their bytes, and all other objects are packed into object streams, with one cross-reference stream. The header says the version of the file, and at least 1.5; 1.7 with the extension level 8 of Adobe where AES-256 is set here. What the app does not know stays, such as attached files, scripts, layers, page labels, named places, tags and output intents, but for what follows.

| What goes | After a page is deleted | After Black Out |
|---|---|---|
| The page's content, annotations, fields, thumbnail and metadata | yes | yes; the page itself stays, with its new drawing |
| Names of places on the page | yes | yes; what led to them leads to the page itself |
| Bookmarks and links to the page | they stay, and lead nowhere | they stay |
| Tags of the page, and the texts (`/ActualText`, `/Alt`, `/E`, `/T`) and attributes of those above them | yes | yes |
| Pictures, fonts and forms in shared resources that only that page drew | yes | yes |
| `/PieceInfo` of other apps, article threads, the form as XFA | yes | yes |
| Pictures of pages within the metadata (XMP) | yes | with all of the metadata |
| Attached files, scripts, the metadata of the document | they stay | yes |
| Entries of the catalog, the pages and the trailer that the app does not know | they stay | yes |

Where the tags do not hold together, all of them go. An emptied field loses `/V`, `/RV`, `/I`, a `/DV` that says the same, and the letters in its look. When an entry of Document Info is emptied, the metadata of the document goes as well, as it may repeat it.

**A file that does not hold together** is written by PDFKit, which repairs it and leaves out all it does not know. So is one whose shared resources cannot be told apart. Nothing that has to be gone is kept because of that.

**Passwords** set here are AES-256 (revision 6), with the metadata encrypted. Written anew without a change of its protection, a file keeps its key, its `/Encrypt` and the first half of its `/ID`, so all its passwords go on opening it.

**Pages taken out** (Extract Page, Split File) are written the same way, with only the pages chosen, what they use, and the fields, tags and layers that are theirs. Organize & Combine Pages writes its pages as pages inserted into a document without any.

A file the app did not write anew itself before is not written over this way: the document is saved under another name, and the original stays as it is.
