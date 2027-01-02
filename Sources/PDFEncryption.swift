import CommonCrypto
import CryptoKit
import Foundation

/// The encryption of a password-protected file, with the key the password gives: what is added to such
/// a file has to be encrypted as the rest of it is. PDFKit encrypts only whole files and tells nobody
/// the key, so the key is worked out here as the PDF format prescribes (the standard security handler,
/// ISO 32000-2 7.6). The ciphers and hashes themselves are Apple's.
///
/// The protection of a file is not changed: passwords, permissions and the kind of encryption stay its own. Only when
/// Password Protection is set is there a new key, for AES-256 (`protecting`).
struct PDFEncryption {
    private enum Cipher { case none, rc4, aes128, aes256 }

    private let key: Data
    private let stringCipher: Cipher
    private let streamCipher: Cipher
    /// Whether the file says that its metadata can be read without a password.
    let leavesMetadataOpen: Bool

    /// Nil when the password does not open the file, or it is protected in another way than with
    /// passwords. `identifier` is the first half of the file's /ID.
    init?(dictionary: PDFRawDictionary, identifier: Data, password: String) {
        guard dictionary.name("Filter") == "Standard", let version = dictionary.integer("V"),
              let revision = dictionary.integer("R"), let permissions = dictionary.signedInteger("P"),
              let owner = dictionary.string("O"), let user = dictionary.string("U") else { return nil }

        // Which cipher strings and streams have. From version 4 on the file names them itself.
        switch version {
        case 1, 2:
            (stringCipher, streamCipher) = (.rc4, .rc4)
        case 4, 5:
            guard let strings = Self.cipher("StrF", in: dictionary), let streams = Self.cipher("StmF", in: dictionary),
                  // AES-256 has a kind of key of its own, which no other cipher goes with.
                  [strings, streams].allSatisfy({ $0 == .none || ($0 == .aes256) == (version == 5) }) else { return nil }
            (stringCipher, streamCipher) = (strings, streams)
        default:
            return nil
        }

        let found: Data?
        switch revision {
        case 2...4:
            let bits = version == 1 ? 40 : dictionary.integer("Length") ?? (version == 4 ? 128 : 40)
            guard (40...128).contains(bits), bits.isMultiple(of: 8), owner.count >= 32, user.count >= 16 else { return nil }
            let old = OldKey(revision: revision, length: revision == 2 ? 5 : bits / 8, owner: owner.prefix(32), user: user,
                             permissions: Int32(truncatingIfNeeded: permissions), identifier: identifier,
                             leavesMetadataOpen: revision == 4 && dictionary["EncryptMetadata"] == Data("false".utf8))
            // PDFKit opens these kinds only with a password in ASCII, for which every encoding is the same.
            found = old.key(Data(password.utf8))
        case 5, 6:
            guard let userKey = dictionary.string("UE"), let ownerKey = dictionary.string("OE"),
                  owner.count >= 48, user.count >= 48, userKey.count == 32, ownerKey.count == 32 else { return nil }
            let new = NewKey(revision: revision, owner: owner.prefix(48), user: user.prefix(48), ownerKey: ownerKey, userKey: userKey)
            // Characters that can be written in two ways are one here.
            found = [password.precomposedStringWithCompatibilityMapping, password].lazy
                .map { Data($0.utf8.prefix(127)) }.compactMap(new.key).first
        default:
            return nil
        }
        guard let found, revision >= 5 ? version == 5 : version != 5 else { return nil }
        key = found
        leavesMetadataOpen = version >= 4 && dictionary["EncryptMetadata"] == Data("false".utf8)
    }

    // MARK: A new key

    /// Protects a file with AES-256 (version 5, revision 6) and a random key. Returns the encryption, and the dictionary
    /// that says it in the file. `permissions` is the /P of the file. Nil when the system has no random bytes to give.
    static func protecting(openPassword: String, permissionsPassword: String, permissions: Int32) -> (encryption: PDFEncryption, dictionary: PDFRawDictionary)? {
        // The prepared form of a password, as `init` tries it first.
        func prepared(_ password: String) -> Data { Data(password.precomposedStringWithCompatibilityMapping.utf8.prefix(127)) }
        let open = prepared(openPassword), owner = prepared(permissionsPassword)
        guard let key = randomBytes(32), let userSalts = randomBytes(16), let ownerSalts = randomBytes(16), let filling = randomBytes(4) else { return nil }
        /// What proves a password, and the key sealed with it. The first eight bytes of `salts` go into the proof.
        func sealed(_ password: Data, _ salts: Data, mixing user: Data) -> (proof: Data, key: Data)? {
            guard let proof = NewKey.hash(password, salt: Data(salts.prefix(8)), mixing: user, revision: 6),
                  let sealKey = NewKey.hash(password, salt: Data(salts.suffix(8)), mixing: user, revision: 6),
                  let sealed = crypt(key, key: sealKey, operation: kCCEncrypt) else { return nil }
            return (proof + salts, sealed)
        }
        guard let user = sealed(open, userSalts, mixing: Data()), let permitted = sealed(owner, ownerSalts, mixing: user.proof),
              // The permissions once more, so that they cannot be changed without the key.
              let checked = crypt(littleEndian(Int(permissions), count: 4) + Data([0xFF, 0xFF, 0xFF, 0xFF]) + Data("Tadb".utf8) + filling,
                                  key: key, options: kCCOptionECBMode, operation: kCCEncrypt) else { return nil }
        var dictionary = PDFRawDictionary()
        for (name, value) in [("Filter", "/Standard"), ("V", "5"), ("R", "6"), ("Length", "256"), ("P", "\(permissions)"),
                              ("CF", "<< /StdCF << /CFM /AESV3 /AuthEvent /DocOpen /Length 32 >> >>"), ("StmF", "/StdCF"), ("StrF", "/StdCF")] {
            dictionary.set(name, to: Data(value.utf8))
        }
        for (name, bytes) in [("U", user.proof), ("UE", user.key), ("O", permitted.proof), ("OE", permitted.key), ("Perms", checked)] {
            dictionary.set(name, to: Data("<\(bytes.map(PDFScanner.hexadecimal).joined())>".utf8))
        }
        // Read back the way any file is, which also finds out whether both passwords open it.
        guard let encryption = PDFEncryption(dictionary: dictionary, identifier: Data(), password: openPassword), encryption.key == key,
              PDFEncryption(dictionary: dictionary, identifier: Data(), password: permissionsPassword)?.key == key else { return nil }
        return (encryption, dictionary)
    }

    /// Bytes from the system's secure source.
    private static func randomBytes(_ count: Int) -> Data? {
        var bytes = [UInt8](repeating: 0, count: count)
        return CCRandomGenerateBytes(&bytes, count) == kCCSuccess ? Data(bytes) : nil
    }

    /// The cipher a crypt filter of the file stands for.
    private static func cipher(_ use: String, in dictionary: PDFRawDictionary) -> Cipher? {
        guard let name = dictionary.name(use), name != "Identity" else { return Cipher.none }
        switch dictionary.dictionary("CF")?.dictionary(name)?.name("CFM") {
        case "None": return Cipher.none
        case "V2": return .rc4
        case "AESV2": return .aes128
        case "AESV3": return .aes256
        default: return nil
        }
    }

    // MARK: Strings and streams

    /// A string or a stream of an object as the file has it.
    func encrypted(string: Data, of object: PDFStructure.Reference) -> Data? { encrypted(string, of: object, stringCipher) }
    func encrypted(stream: Data, of object: PDFStructure.Reference) -> Data? { encrypted(stream, of: object, streamCipher) }

    /// What such a string or stream says.
    func decrypted(string: Data, of object: PDFStructure.Reference) -> Data? {
        // Some apps leave an empty string as it is, and PDFKit the identifiers of tags: they are no longer than they say.
        let isLeftOpen = (stringCipher == .aes128 || stringCipher == .aes256) && (string.count < 32 || !string.count.isMultiple(of: 16))
        return string.isEmpty || isLeftOpen ? string : decrypted(string, of: object, stringCipher)
    }
    func decrypted(stream: Data, of object: PDFStructure.Reference) -> Data? { decrypted(stream, of: object, streamCipher) }

    private func encrypted(_ content: Data, of object: PDFStructure.Reference, _ cipher: Cipher) -> Data? {
        let key = key(for: object, cipher)
        switch cipher {
        case .none: return content
        case .rc4: return Self.crypt(content, key: key, algorithm: kCCAlgorithmRC4, operation: kCCEncrypt)
        case .aes128, .aes256:
            // Sixteen random bytes come first, from the system's secure source.
            let start = Data((0..<16).map { _ in UInt8.random(in: 0...255) })
            return Self.crypt(content, key: key, start: start, options: kCCOptionPKCS7Padding, operation: kCCEncrypt).map { start + $0 }
        }
    }

    private func decrypted(_ content: Data, of object: PDFStructure.Reference, _ cipher: Cipher) -> Data? {
        let key = key(for: object, cipher)
        switch cipher {
        case .none: return content
        case .rc4: return Self.crypt(content, key: key, algorithm: kCCAlgorithmRC4, operation: kCCDecrypt)
        case .aes128, .aes256:
            guard content.count >= 32, content.count.isMultiple(of: 16) else { return nil }
            return Self.crypt(Data(content.dropFirst(16)), key: key, start: Data(content.prefix(16)),
                              options: kCCOptionPKCS7Padding, operation: kCCDecrypt)
        }
    }

    /// Each object has a key of its own, except with AES-256.
    private func key(for object: PDFStructure.Reference, _ cipher: Cipher) -> Data {
        guard cipher == .rc4 || cipher == .aes128 else { return key }
        var input = key + Self.littleEndian(object.number, count: 3) + Self.littleEndian(object.generation, count: 2)
        if cipher == .aes128 { input += Data("sAlT".utf8) }
        return Data(Insecure.MD5.hash(data: input)).prefix(min(key.count + 5, 16))
    }

    fileprivate static func littleEndian(_ value: Int, count: Int) -> Data {
        Data((0..<count).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) })
    }

    /// One pass of a cipher; AES in CBC mode, from `start`.
    fileprivate static func crypt(_ input: Data, key: Data, start: Data = Data(count: 16), algorithm: Int = kCCAlgorithmAES,
                                  options: Int = 0, operation: Int) -> Data? {
        var output = [UInt8](repeating: 0, count: input.count + 16)
        var count = 0
        let status = CCCrypt(CCOperation(operation), CCAlgorithm(algorithm), CCOptions(options), [UInt8](key), key.count,
                             [UInt8](start), [UInt8](input), input.count, &output, output.count, &count)
        return status == kCCSuccess ? Data(output.prefix(count)) : nil
    }

    // MARK: The key

    /// The key of the RC4 kinds and AES-128 (revisions 2 to 4).
    private struct OldKey {
        let revision: Int
        let length: Int
        let owner: Data
        let user: Data
        let permissions: Int32
        let identifier: Data
        let leavesMetadataOpen: Bool

        /// What fills a password up to 32 bytes.
        private static let filling = Data([
            0x28, 0xBF, 0x4E, 0x5E, 0x4E, 0x75, 0x8A, 0x41, 0x64, 0x00, 0x4E, 0x56, 0xFF, 0xFA, 0x01, 0x08,
            0x2E, 0x2E, 0x00, 0xB6, 0xD0, 0x68, 0x3E, 0x80, 0x2F, 0x0C, 0xA9, 0xFE, 0x64, 0x53, 0x69, 0x7A,
        ])

        /// The file's key for its open password or its permissions password; nil for any other.
        func key(_ password: Data) -> Data? {
            let filled = Data((password + Self.filling).prefix(32))
            return key(filledOpenPassword: filled) ?? openPassword(permissionsPassword: filled).flatMap { key(filledOpenPassword: $0) }
        }

        private func key(filledOpenPassword password: Data) -> Data? {
            var input = password + owner + PDFEncryption.littleEndian(Int(permissions), count: 4) + identifier
            if leavesMetadataOpen { input += Data(repeating: 0xFF, count: 4) }
            var key = Data(Insecure.MD5.hash(data: input))
            if revision >= 3 { for _ in 0..<50 { key = Data(Insecure.MD5.hash(data: key.prefix(length))) } }
            key = Data(key.prefix(length))
            // /U holds something known, encrypted with the key.
            guard revision >= 3 else { return rc4(Self.filling, key) == user ? key : nil }
            let known = Data(Insecure.MD5.hash(data: Self.filling + identifier))
            return repeatedRC4(known, key, rounds: Array(0...19))?.prefix(16) == user.prefix(16) ? key : nil
        }

        /// The permissions password opens /O, which holds the open password, filled up.
        private func openPassword(permissionsPassword: Data) -> Data? {
            var key = Data(Insecure.MD5.hash(data: permissionsPassword))
            if revision >= 3 { for _ in 0..<50 { key = Data(Insecure.MD5.hash(data: key)) } }
            key = Data(key.prefix(length))
            return revision == 2 ? rc4(owner, key) : repeatedRC4(owner, key, rounds: Array((0...19).reversed()))
        }

        private func rc4(_ input: Data, _ key: Data) -> Data? {
            PDFEncryption.crypt(input, key: key, algorithm: kCCAlgorithmRC4, operation: kCCEncrypt)
        }

        /// RC4 once a round, with the round's number mixed into the key.
        private func repeatedRC4(_ input: Data, _ key: Data, rounds: [UInt8]) -> Data? {
            rounds.reduce(input) { data, round in data.flatMap { rc4($0, Data(key.map { $0 ^ round })) } }
        }
    }

    /// The key of AES-256 (revision 5, and 6 with a slower hash). It is random, and the file holds it
    /// twice, sealed with each password.
    private struct NewKey {
        let revision: Int
        /// 32 bytes that prove the password, and the 8 that go into that proof and into the seal.
        let owner: Data
        let user: Data
        let ownerKey: Data
        let userKey: Data

        func key(_ password: Data) -> Data? {
            opened(userKey, by: password, proof: user, mixing: Data()) ?? opened(ownerKey, by: password, proof: owner, mixing: user)
        }

        private func opened(_ sealed: Data, by password: Data, proof: Data, mixing user: Data) -> Data? {
            let proof = [UInt8](proof)
            guard Self.hash(password, salt: Data(proof[32..<40]), mixing: user, revision: revision) == Data(proof[..<32]),
                  let sealKey = Self.hash(password, salt: Data(proof[40..<48]), mixing: user, revision: revision) else { return nil }
            return PDFEncryption.crypt(sealed, key: sealKey, operation: kCCDecrypt)
        }

        static func hash(_ password: Data, salt: Data, mixing user: Data, revision: Int) -> Data? {
            var key = Data(SHA256.hash(data: password + salt + user))
            guard revision == 6 else { return key }
            // At least 64 rounds, and then until the last byte says so.
            var round = 0
            while true {
                let block = password + key + user
                var input = Data(capacity: block.count * 64)
                for _ in 0..<64 { input += block }
                guard let mixed = PDFEncryption.crypt(input, key: Data(key.prefix(16)), start: Data(key.dropFirst(16).prefix(16)),
                                                      operation: kCCEncrypt), let last = mixed.last else { return nil }
                // The first 16 bytes as one number, divided by three, choose the next hash.
                switch mixed.prefix(16).reduce(0, { $0 + Int($1) }) % 3 {
                case 0: key = Data(SHA256.hash(data: mixed))
                case 1: key = Data(SHA384.hash(data: mixed))
                default: key = Data(SHA512.hash(data: mixed))
                }
                round += 1
                if round >= 64, Int(last) <= round - 32 { return Data(key.prefix(32)) }
            }
        }
    }
}
