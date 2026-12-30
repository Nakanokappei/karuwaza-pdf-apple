import PDFKit

// Digital signatures: a PDF signed by another app (a /Sig form field with a value) covers its
// exact bytes. Karuwaza PDF does not check such a signature, and PDFKit writes the whole file
// again on every save, so an edit or a save leaves the signature invalid. The window says so
// once, as it opens.
//
// This is not Add Signature (Signature.swift), which places a drawn picture and signs nothing.

enum DigitalSignature {
    /// How many fields are looked at, at most. Real forms have tens or hundreds; the limit only
    /// keeps a crafted file whose fields list themselves as their own kids from looping.
    private static let mostFieldsLookedAt = 10_000

    /// Whether the document holds a digital signature: a signature field that has been signed.
    ///
    /// PDFKit reads a signature field as a widget but drops its value (/V), so an empty
    /// signature field and a signed one look alike there. The file's own form dictionary is read
    /// through Core Graphics instead, where every signature must be listed (AcroForm /Fields),
    /// visible on a page or not.
    static func isSigned(_ document: PDFDocument) -> Bool {
        // A locked document cannot be read yet; it is asked again after the password.
        guard !document.isLocked, let catalog = document.documentRef?.catalog else { return false }
        var form: CGPDFDictionaryRef?
        var topFields: CGPDFArrayRef?
        guard CGPDFDictionaryGetDictionary(catalog, "AcroForm", &form), let form,
              CGPDFDictionaryGetArray(form, "Fields", &topFields), let topFields else { return false }
        // Walk the field tree with a list of fields still to look at. The field type (/FT) may be
        // written on a parent field only, so each kid carries its parent's type with it.
        var fieldsToLookAt = fields(in: topFields, type: nil)
        var fieldsLookedAt = 0
        while let (field, inheritedType) = fieldsToLookAt.popLast(), fieldsLookedAt < mostFieldsLookedAt {
            fieldsLookedAt += 1
            var typeName: UnsafePointer<CChar>?
            let type = CGPDFDictionaryGetName(field, "FT", &typeName) ? typeName.map { String(cString: $0) } : inheritedType
            // A signed signature field holds its signature dictionary as the value.
            var value: CGPDFDictionaryRef?
            if type == "Sig", CGPDFDictionaryGetDictionary(field, "V", &value) { return true }
            // A field with kids (several widgets, or a group of fields): look inside too.
            var kids: CGPDFArrayRef?
            if CGPDFDictionaryGetArray(field, "Kids", &kids), let kids {
                fieldsToLookAt += fields(in: kids, type: type)
            }
        }
        return false
    }

    /// The field dictionaries in a /Fields or /Kids array, each with the type it inherits.
    private static func fields(in array: CGPDFArrayRef, type: String?) -> [(CGPDFDictionaryRef, String?)] {
        (0..<CGPDFArrayGetCount(array)).compactMap { index in
            var field: CGPDFDictionaryRef?
            guard CGPDFArrayGetDictionary(array, index, &field), let field else { return nil }
            return (field, type)
        }
    }
}

extension ViewerModel {
    /// Whether the open document holds a digital signature, for the status bar. Read once: a
    /// signature is in the file as it was opened, and nothing in this app adds one.
    var isDigitallySigned: Bool {
        guard !isLocked else { return false }
        if let digitalSignatureCache { return digitalSignatureCache }
        let isSigned = DigitalSignature.isSigned(document)
        digitalSignatureCache = isSigned
        return isSigned
    }

    /// Tells the person, once the window shows the pages, that this PDF is digitally signed and
    /// that editing or saving it makes the signature invalid. Called as the window appears and
    /// after the open password, like the Password Protection notice.
    func showDigitalSignatureNoticeIfNeeded() {
        guard isDigitallySigned else { return }
        digitalSignatureNotice = String(localized: "This PDF has a digital signature. Karuwaza PDF does not check it, and editing or saving the PDF here makes the signature invalid. Keep the original file if the signature matters.")
    }
}
