# Glossary

The words the interface uses, and what they are called in the code where the two differ. Names in the code follow the interface; a word is listed here when it could not, or when it is easily taken for another.

## Stamps

"Stamp" is the word for everything Add Stamp puts on a page. Each kind has a name of its own.

| Interface (English) | Interface (Japanese) | Code |
|---|---|---|
| Stamp | スタンプ | `Seal`, `SealSheet`, `SealStore`, `AnnotationTool.seal` |
| Add Stamp | スタンプを押す | `SealButton`, `isShowingSeals` |
| Signature & Stamp | サインとスタンプ | `AnnotationCategory.signatureAndSeal` |
| Square Seal | 角印 | `Seal.Shape.square` |
| Round Seal | 丸印 | `Seal.Shape.round` |
| Date Stamp (Round), Date Stamp (Rectangular) | 日付印（丸）, 日付印（四角） | `Seal.Shape.roundDateStamp`, `.rectangularDateStamp` |
| Wax Seal | 封蝋 | `Seal.Shape.waxSeal` |
| Ink, Pressure and Paper | 朱肉・押し方・紙 | `InkPress`, `StampPaper`, `InkPressSettings` |
| Ink Amount, Pressure | 朱肉の量, 押す強さ | `InkPress.inkAmount`, `.pressure` |
| Lean, Direction | 押しの偏り, 向き | `InkPress.lean`: `leanStrength`, `leanDirection` |
| Ink at the Edges | 縁の朱肉だまり | `InkPress.edgeInk` |
| Paper Roughness, Bleeding | 紙の粗さ, にじみ | `StampPaper.roughness`, `.bleeding` |

Not in the interface, but used in the code: the *face* (印面, `SealFace`) is what is cut into a stamp, without ink; an *impression* (印影, `StampImpression`) is what one pressing of it leaves on the page.

Why the code says `Seal`: the interface called all of these "Seal" (印影) before other kinds of stamps were planned. In the code "stamp" already means a PDF annotation of the type Stamp, which signatures, marks and filled-in text are as well (`FillInStamp`), so `Seal` keeps the two apart.

These names are written into files and must not change, or what people have kept is lost:

- the folder `Seals` in Application Support, and the names of the properties and cases of `Seal`
- `/KaruwazaSeal`, the key that marks a placed stamp in a PDF
- `"Signature & Seal"`, the raw value of `AnnotationCategory.signatureAndSeal`, kept with where its panel is

A stamp another app put on a page is listed as "Stamp" too. A signature, mark or text placed here is listed by its own name.
