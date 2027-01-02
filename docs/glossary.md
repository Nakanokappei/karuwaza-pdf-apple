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
| Outer Ring | 外側のリング | `Seal.hasOuterRing`; its text, Text Around (周りの文字), is `ringText` |
| Circle in the Middle: Small, Medium, Large | 真ん中の円: 小, 中, 大 | `Seal.MiddleCircle` |
| Fit Text to the Seal | 文字を印面に合わせて配置する | `Seal.fitsTextToSeal`, `SealLayout` |
| Join Ends of Strokes | 画の端をつなげる | `Seal.joinsStrokes`; what makes a stroke longer is `StrokeLengthening` |
| Date Stamp (Round), Date Stamp (Rectangular) | 日付印（丸）, 日付印（四角） | `Seal.Shape.roundDateStamp`, `.rectangularDateStamp` |
| Wax Seal | 封蝋 | `Seal.Shape.waxSeal` |
| Design | 図柄 | `Seal.WaxDesign`; the cases have the English names, such as `crossedSwords` |
| Typeface of initials: Roman, Script, Copperplate, Blackletter | 書体: ローマン体, 筆記体, カッパープレート, ブラックレター | `Seal.WaxTypeface` |
| Custom | カスタム | `Seal.Shape.custom`; its face, made from a picture, is `FacePicture` |
| Material: Stone, Buffalo Horn, Boxwood, Rubber | 材質: 石, 水牛, つげ, ゴム | `Seal.Material`; how each prints is in `InkTransfer` |
| Typeface: Mincho, Gothic, Round Gothic, Clerical | 書体: 明朝, 角ゴシック, 丸ゴシック, 隷書 | `Seal.Typeface` |
| Font on This Mac | このMacの書体 | `Seal.fontOnThisMac`, `InstalledFontFamily` |
| Ink Color: Vermilion, Indigo, Black | 朱肉の色: 朱, 藍, 黒 | `Seal.Ink` |
| Once, Continuously | 1回、連続 | `StampPressingMode`; the stamp being pressed is `StampInHand`. Which pressing it is since it was inked is `Seal.nthPressing` (`Seal.pressing` is something else: it picks what is left to chance) |
| Ink the Stamp | 朱肉をつける | `ViewerModel.inkStamp()` |
| Press Again | 押し直す | `Seal.pressing`, `SealSheet.nextPressing` |
| Pressure and Lean | 押し方 | `InkPress`, `InkPressSettings` |
| Pressure | 押す強さ | `InkPress.pressure` |
| Lean, Direction | 押しの偏り, 向き | `InkPress.lean`: `leanStrength`, `leanDirection` |

Not in the interface, but used in the code: the *face* (印面, `SealFace`) is what is cut into a stamp, without ink; an *impression* (印影, `StampImpression`) is what one pressing of it leaves on the page.

Why the code says `Seal`: the interface called all of these "Seal" (印影) before other kinds of stamps were planned. In the code "stamp" already means a PDF annotation of the type Stamp, which signatures, marks and filled-in text are as well (`FillInStamp`), so `Seal` keeps the two apart.

These names are written into files and must not change, or what people have kept is lost:

- the folder `Seals` in Application Support, and the names of the properties and cases of `Seal`; `texture` is what versions before the materials had instead, and is still written for them, and `resin` is what buffalo horn was called at first, and `blue` indigo
- `/KaruwazaSeal`, the key that marks a placed stamp in a PDF
- `"Signature & Seal"`, the raw value of `Panel.signatureAndSeal`, kept with where the panel is

A stamp another app put on a page is listed as "Stamp" too. A signature, mark or text placed here is listed by its own name.

## Tools for reading

| Interface (English) | Interface (Japanese) | Code |
|---|---|---|
| Hand Tool | 手のひらツール | `AnnotationTool.hand`, in use until another tool is picked and after one is ended (`endAnnotationTool()`) |

## Elements and Layers

| Interface (English) | Interface (Japanese) | Code |
|---|---|---|
| Elements | 要素 | `Panel.elements`, `ElementList`, `ElementKind`: the same `Layer`s by what they are. Not the structure elements of a tagged PDF |
| Layers | レイヤー | `Panel.layers`, `LayerList`, `Layer` |
| PDF Layers | PDF レイヤー | `PDFLayers`: the layers of the PDF itself, which the standard calls optional content. Not `Layer`, which is an annotation or an object |
| Page Content | ページの内容 | `PageContentTree`, `PageContentPart`: what the page itself is made of, to look at only. The one clicked is framed on the page: `framedContentPart` |
| Container | コンテナー | `PageContentPart.Kind.container`: marked content |
| Text | テキスト | `PageContentPart.Kind.text`: words that lie together. Not the Text of the vertical toolbar, which is an object |
| Drawing | 図 | `PageContentPart.Kind.drawing`: a form XObject. Not "form", which is what one fills in |
| Show as in the File | ファイルのとおりに表示 | `showPDFLayersAsInFile()` |
| Bring to Front, Bring Forward, Send Backward, Send to Back | 最前面へ移動, 前面へ移動, 背面へ移動, 最背面へ移動 | `moveLayer(_:toPlace:)`, `StackingOrder` |
| Digital Signature | 電子署名 | `Layer.isSignedField`: a signature field that has been signed. A Signature (サイン) is a picture |
| Objects | オブジェクト | `PageObject`: what the vertical toolbar draws |
| Hide on This Screen, Show on This Screen | この画面で隠す, この画面で表示 | `setHidden(_:_:)`, `isHiddenHere` |
| Lock on This Screen, Unlock on This Screen | この画面でロック, この画面のロックを解除 | `setLockedHere(_:_:)`, `isLockedHere` |
| Unlock in the File | ファイルのロックを解除 | `unlockInFile(_:)`, `AnnotationEdit.setFlags` |
| Rename…, Name | 名称変更…, 名前 | `rename(_:to:)`, `layerName` |
| Flatten into Page…, Flatten All into Page… | ページに焼き込む…, すべてページに焼き込む… | `flatten(_:)`, `canFlatten(_:)`, `layersToFlatten` |
| Locked, Hidden in the File, Printed | ロック, ファイルで非表示, 印刷 | `isLockedInFile`, `isHiddenInFile`, `isPrintedFromFile`: what the file says, not a setting of the app |
