import CommonCrypto
import Foundation

/// A one-page PDF encrypted with AES-256, written by hand because Quartz writes only the older
/// kinds of encryption. It uses revision 5 (the first AES-256 handler), whose key checks need
/// only SHA-256; PDFKit reads it, and drops its encryption on Save, as it does with the
/// revision 6. The page has no contents and the file
/// no Info, so no string or stream needs encrypting: only the encryption dictionary is written.
enum AES256Fixture {
    /// The file's bytes. `permissions` are the PDF's own P bits (print is 1 << 2, copy 1 << 4,
    /// fill in forms 1 << 8 and so on); the bits the format reserves are set here.
    static func data(openPassword: String, permissionsPassword: String, permissions: UInt32) -> Data {
        let fileKey = randomBytes(32)
        // User key: the hash proves the open password, the second salt derives the key that
        // wraps the file key.
        let userValidationSalt = randomBytes(8), userKeySalt = randomBytes(8)
        let open = Data(openPassword.utf8.prefix(127))
        let u = sha256(open + userValidationSalt) + userValidationSalt + userKeySalt
        let ue = aes(fileKey, key: sha256(open + userKeySalt), ecb: false)
        // Owner key: the same, with the user key mixed in.
        let ownerValidationSalt = randomBytes(8), ownerKeySalt = randomBytes(8)
        let owner = Data(permissionsPassword.utf8.prefix(127))
        let o = sha256(owner + ownerValidationSalt + u) + ownerValidationSalt + ownerKeySalt
        let oe = aes(fileKey, key: sha256(owner + ownerKeySalt + u), ecb: false)
        // Perms: the permissions again, sealed with the file key so they cannot be edited.
        // Bits 1–2 must be clear, 7–8 and 13–32 set.
        let p = (permissions | 0xFFFF_F0C0) & ~UInt32(3)
        var perms = withUnsafeBytes(of: p.littleEndian) { Data($0) }
        perms += Data([0xFF, 0xFF, 0xFF, 0xFF]) + Data("Tadb".utf8) + randomBytes(4)
        let sealedPerms = aes(perms, key: fileKey, ecb: true)

        let encrypt = "<< /Filter /Standard /V 5 /R 5 /Length 256 "
            + "/CF << /StdCF << /AuthEvent /DocOpen /CFM /AESV3 /Length 32 >> >> /StmF /StdCF /StrF /StdCF "
            + "/O <\(hex(o))> /U <\(hex(u))> /OE <\(hex(oe))> /UE <\(hex(ue))> "
            + "/P \(Int32(bitPattern: p)) /Perms <\(hex(sealedPerms))> >>"
        let objects = ["<< /Type /Catalog /Pages 2 0 R >>",
                       "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
                       "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 200] >>",
                       encrypt]
        let id = hex(randomBytes(16))
        return Fixtures.handWrittenPDF(objects: objects, trailer: "/Encrypt 4 0 R /ID [<\(id)> <\(id)>]")
    }

    private static func randomBytes(_ count: Int) -> Data {
        Data((0..<count).map { _ in UInt8.random(in: 0...255) })
    }

    private static func sha256(_ data: Data) -> Data {
        var digest = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
        data.withUnsafeBytes { _ = CC_SHA256($0.baseAddress, CC_LONG(data.count), &digest) }
        return Data(digest)
    }

    /// AES-256 without padding: CBC with a zero IV for the wrapped keys, ECB for Perms, as the
    /// format prescribes.
    private static func aes(_ input: Data, key: Data, ecb: Bool) -> Data {
        var output = [UInt8](repeating: 0, count: input.count)
        var written = 0
        let iv = [UInt8](repeating: 0, count: kCCBlockSizeAES128)
        let status = key.withUnsafeBytes { keyBytes in
            input.withUnsafeBytes { inputBytes in
                CCCrypt(CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES),
                        CCOptions(ecb ? kCCOptionECBMode : 0),
                        keyBytes.baseAddress, key.count, iv,
                        inputBytes.baseAddress, input.count, &output, output.count, &written)
            }
        }
        precondition(status == kCCSuccess && written == input.count)
        return Data(output)
    }

    private static func hex(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }
}
