import Foundation

/// One-page PDFs (300 by 200 points, empty) encrypted with AES-128, whose permissions Quartz cannot
/// write: it always writes the right to change contents together with the one to annotate. They
/// were made with pypdf for these tests; both open without a password, and the permissions
/// password is "owner". Printing and filling in forms are allowed in both.
enum RestrictedFixture {
    static let permissionsPassword = "owner"

    /// Changing the contents is allowed (/P -1076: bit 4 set), annotations and assembly are not.
    static let allowingContentChanges = Data(base64Encoded: """
        JVBERi0xLjMKJeLjz9MKMSAwIG9iago8PAovUHJvZHVjZXIgPDAzN2NhM2M1N2Y5NjYwZTFhZjQ3ZWJlZTQ5NTRhYWFiOWM0Mzhm\
        NjJhNmU1NjA4ZWU2YjAyNDRhNmIyNzM2MmY+Cj4+CmVuZG9iagoyIDAgb2JqCjw8Ci9UeXBlIC9QYWdlcwovQ291bnQgMQovS2lk\
        cyBbIDQgMCBSIF0KPj4KZW5kb2JqCjMgMCBvYmoKPDwKL1R5cGUgL0NhdGFsb2cKL1BhZ2VzIDIgMCBSCj4+CmVuZG9iago0IDAg\
        b2JqCjw8Ci9UeXBlIC9QYWdlCi9SZXNvdXJjZXMgPDwKPj4KL01lZGlhQm94IFsgMC4wIDAuMCAzMDAgMjAwIF0KL1BhcmVudCAy\
        IDAgUgo+PgplbmRvYmoKNSAwIG9iago8PAovViA0Ci9SIDQKL0xlbmd0aCAxMjgKL1AgLTEwNzYKL0ZpbHRlciAvU3RhbmRhcmQK\
        L08gPDU2NmZhODczZWUzM2M3OTdjZDNiOTA0ZmRhZGY4MTRhZmEzNGRmOWEzOGY2ZWQ0MWI5ODRlMmM2ZGEyYWE2ZjU+Ci9VIDxi\
        MzNiNTc3Y2E3YTZkMGVhZjk1MWUyZDUzYzc3NzAxYjI4YmY0ZTVlNGU3NThhNDE2NDAwNGU1NmZmZmEwMTA4PgovQ0YgPDwKL1N0\
        ZENGIDw8Ci9BdXRoRXZlbnQgL0RvY09wZW4KL0NGTSAvQUVTVjIKL0xlbmd0aCAxNgo+Pgo+PgovU3RtRiAvU3RkQ0YKL1N0ckYg\
        L1N0ZENGCj4+CmVuZG9iagp4cmVmCjAgNgowMDAwMDAwMDAwIDY1NTM1IGYgCjAwMDAwMDAwMTUgMDAwMDAgbiAKMDAwMDAwMDEx\
        MyAwMDAwMCBuIAowMDAwMDAwMTcyIDAwMDAwIG4gCjAwMDAwMDAyMjEgMDAwMDAgbiAKMDAwMDAwMDMxNSAwMDAwMCBuIAp0cmFp\
        bGVyCjw8Ci9TaXplIDYKL1Jvb3QgMyAwIFIKL0luZm8gMSAwIFIKL0lEIFsgPDMwMzEzMjMzMzQzNTM2MzczODM5NjE2MjYzNjQ2\
        NTY2PiA8YWJhYmFiYWJhYmFiYWJhYmFiYWJhYmFiYWJhYmFiYWI+ICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgXQov\
        RW5jcnlwdCA1IDAgUgo+PgpzdGFydHhyZWYKNjE3CiUlRU9GCg==
        """)!

    /// Only putting pages in another order is allowed (/P -60: bit 11 set), which PDFKit reports
    /// with the same permissions as the file above.
    static let allowingAssembly = Data(base64Encoded: """
        JVBERi0xLjMKJeLjz9MKMSAwIG9iago8PAovUHJvZHVjZXIgPGNmNjRhN2FkM2Y2YTgxY2VhMDZkYjAzNmRiZDNkNjUwMTMzZWMy\
        ZTcxYTVjZjBiZmVhZDcxZWZiMjc4NDc2YjM+Cj4+CmVuZG9iagoyIDAgb2JqCjw8Ci9UeXBlIC9QYWdlcwovQ291bnQgMQovS2lk\
        cyBbIDQgMCBSIF0KPj4KZW5kb2JqCjMgMCBvYmoKPDwKL1R5cGUgL0NhdGFsb2cKL1BhZ2VzIDIgMCBSCj4+CmVuZG9iago0IDAg\
        b2JqCjw8Ci9UeXBlIC9QYWdlCi9SZXNvdXJjZXMgPDwKPj4KL01lZGlhQm94IFsgMC4wIDAuMCAzMDAgMjAwIF0KL1BhcmVudCAy\
        IDAgUgo+PgplbmRvYmoKNSAwIG9iago8PAovViA0Ci9SIDQKL0xlbmd0aCAxMjgKL1AgLTYwCi9GaWx0ZXIgL1N0YW5kYXJkCi9P\
        IDw1NjZmYTg3M2VlMzNjNzk3Y2QzYjkwNGZkYWRmODE0YWZhMzRkZjlhMzhmNmVkNDFiOTg0ZTJjNmRhMmFhNmY1PgovVSA8YzQ5\
        NTMxOTJlMGI1MzcyMDg0NjNiMDkxYTkyOWU2YmIyOGJmNGU1ZTRlNzU4YTQxNjQwMDRlNTZmZmZhMDEwOD4KL0NGIDw8Ci9TdGRD\
        RiA8PAovQXV0aEV2ZW50IC9Eb2NPcGVuCi9DRk0gL0FFU1YyCi9MZW5ndGggMTYKPj4KPj4KL1N0bUYgL1N0ZENGCi9TdHJGIC9T\
        dGRDRgo+PgplbmRvYmoKeHJlZgowIDYKMDAwMDAwMDAwMCA2NTUzNSBmIAowMDAwMDAwMDE1IDAwMDAwIG4gCjAwMDAwMDAxMTMg\
        MDAwMDAgbiAKMDAwMDAwMDE3MiAwMDAwMCBuIAowMDAwMDAwMjIxIDAwMDAwIG4gCjAwMDAwMDAzMTUgMDAwMDAgbiAKdHJhaWxl\
        cgo8PAovU2l6ZSA2Ci9Sb290IDMgMCBSCi9JbmZvIDEgMCBSCi9JRCBbIDwzMDMxMzIzMzM0MzUzNjM3MzgzOTYxNjI2MzY0NjU2\
        Nj4gPGFiYWJhYmFiYWJhYmFiYWJhYmFiYWJhYmFiYWJhYmFiPiAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgIF0KL0Vu\
        Y3J5cHQgNSAwIFIKPj4Kc3RhcnR4cmVmCjYxNQolJUVPRgo=
        """)!
}
