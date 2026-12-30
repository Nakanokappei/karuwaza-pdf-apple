import XCTest
@testable import KaruwazaPDF

/// Tests of Release Notes: reading GitHub's answers, keeping them, and showing the Markdown in them.
/// Nothing here connects to the internet: each test gives the list its own answers and its own clock.
@MainActor
final class ReleaseNotesTests: XCTestCase {

    /// Stands in for GitHub: gives the answer it is set to and notes what it was asked.
    private actor FakeGitHub {
        enum Answer {
            case response(status: Int, body: String, headers: [String: String] = [:])
            case failure(URLError.Code)
        }
        private(set) var requests: [URLRequest] = []
        private var answer: Answer

        init(_ answer: Answer) { self.answer = answer }

        func set(_ answer: Answer) { self.answer = answer }

        func send(_ request: URLRequest) throws -> (Data, URLResponse) {
            requests.append(request)
            switch answer {
            case .failure(let code): throw URLError(code)
            case .response(let status, let body, let headers):
                return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!)
            }
        }
    }

    /// Two versions and a draft, with only some of the fields GitHub sends.
    private static let releases = """
        [{"id": 3, "tag_name": "v9.0.0", "name": null, "draft": true, "prerelease": false, "published_at": null, "body": null},
         {"id": 2, "tag_name": "v0.4.0", "name": "Karuwaza PDF 0.4.0", "draft": false, "prerelease": false,
          "published_at": "2027-01-15T10:00:00Z", "body": "New things"},
         {"id": 1, "tag_name": "v0.3.0", "name": "Karuwaza PDF 0.3.0", "draft": false, "prerelease": true,
          "published_at": "2026-12-30T07:38:23Z", "body": "The first version"}]
        """
    private static let olderReleases = """
        [{"id": 1, "tag_name": "v0.3.0", "draft": false, "published_at": "2026-12-30T07:38:23Z", "body": "The first version"}]
        """

    private var folder: URL!
    private var time = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUp() async throws {
        folder = .temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    /// A list as the app has it after a launch, with nothing in memory.
    private func makeList(_ gitHub: FakeGitHub) -> GitHubList<Release> {
        GitHubList("releases", folder: folder, transport: { try await gitHub.send($0) }, now: { self.time })
    }

    // MARK: Reading the answer

    func testVersionsAreReadWithoutDrafts() async throws {
        let gitHub = FakeGitHub(.response(status: 200, body: Self.releases))
        let list = makeList(gitHub)
        await list.load()
        let releases = try XCTUnwrap(list.releases)
        XCTAssertEqual(releases.map(\.version), ["0.4.0", "0.3.0"])
        XCTAssertEqual(releases.map(\.notes), ["New things", "The first version"])
        XCTAssertEqual(releases[1].publishedTime, Date(timeIntervalSince1970: 1_798_616_303))
        XCTAssertNil(list.failure)
        XCTAssertEqual(releases.map { $0.isInUse(appVersion: "0.3.0") }, [false, true])
    }

    /// All releases are asked for, as `/releases/latest` leaves out a pre-release. The request says
    /// nothing about the person, not even through the headers the system would add.
    func testRequestSaysNothingAboutThePerson() async throws {
        let gitHub = FakeGitHub(.response(status: 200, body: "[]"))
        let list = makeList(gitHub)
        await list.load()
        let requests = await gitHub.requests
        let request = try XCTUnwrap(requests.first)
        XCTAssertEqual(request.url?.absoluteString, "https://api.github.com/repos/Nakanokappei/karuwaza-pdf-apple/releases")
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertNil(request.httpBody)
        XCTAssertEqual(request.allHTTPHeaderFields, ["Accept": "application/vnd.github+json", "X-GitHub-Api-Version": "2022-11-28",
                                                     "User-Agent": "KaruwazaPDF", "Accept-Language": "en"])
        XCTAssertEqual(list.releases, [])
    }

    /// Nothing is asked before a sheet calls for the list.
    func testMakingTheListAsksNothing() async {
        let gitHub = FakeGitHub(.response(status: 200, body: Self.releases))
        let list = makeList(gitHub)
        await assertRequestCount(gitHub, 0)
        XCTAssertNil(list.releases)
    }

    // MARK: Once an hour

    func testGitHubIsAskedAgainOnlyAfterAnHour() async {
        let gitHub = FakeGitHub(.response(status: 200, body: Self.olderReleases))
        let list = makeList(gitHub)
        await list.load()
        await gitHub.set(.response(status: 200, body: Self.releases))
        time += 3599
        await list.load()
        await assertRequestCount(gitHub, 1)
        XCTAssertEqual(list.releases?.count, 1)
        // The hour also holds after the app was quit.
        let listAfterLaunch = makeList(gitHub)
        await listAfterLaunch.load()
        await assertRequestCount(gitHub, 1)
        XCTAssertEqual(listAfterLaunch.releases, list.releases)

        time += 1
        await list.load()
        await assertRequestCount(gitHub, 2)
        XCTAssertEqual(list.releases?.count, 2)
    }

    /// An answer from the future, after the clock was set back, must not keep the list as it is.
    func testClockSetBackAsksAgain() async {
        let gitHub = FakeGitHub(.response(status: 200, body: Self.releases))
        let list = makeList(gitHub)
        await list.load()
        time -= 24 * 3600
        await list.load()
        await assertRequestCount(gitHub, 2)
    }

    /// Two sheets that open at the same moment, in two windows, share one request.
    func testListsOpenedTogetherShareOneRequest() async {
        let gitHub = FakeGitHub(.response(status: 200, body: Self.releases))
        let list = makeList(gitHub)
        async let first: Void = list.load()
        async let second: Void = list.load()
        _ = await (first, second)
        await assertRequestCount(gitHub, 1)
        XCTAssertEqual(list.releases?.count, 2)
    }

    // MARK: Failures

    func testOfflineWithNothingKeptTellsWhy() async {
        let gitHub = FakeGitHub(.failure(.notConnectedToInternet))
        let list = makeList(gitHub)
        await list.load()
        XCTAssertNil(list.releases)
        XCTAssertEqual(list.failure, .offline)
        // Back online, the next opening reads the list without waiting for an hour.
        await gitHub.set(.response(status: 200, body: Self.releases))
        await list.load()
        XCTAssertEqual(list.releases?.count, 2)
        XCTAssertNil(list.failure)
    }

    func testOtherConnectionFailures() async {
        for code in [URLError.Code.timedOut, .cannotFindHost, .secureConnectionFailed] {
            let list = makeList(FakeGitHub(.failure(code)))
            await list.load()
            XCTAssertEqual(list.failure, .unreachable)
        }
    }

    /// Whatever goes wrong, what was read before stays, also after a launch, and with its own time.
    func testEarlierVersionsStayAfterAFailure() async {
        let gitHub = FakeGitHub(.response(status: 200, body: Self.releases))
        await makeList(gitHub).load()
        let readTime = time
        time += 2 * 3600
        let failures: [(FakeGitHub.Answer, GitHubFailure)] = [
            (.failure(.notConnectedToInternet), .offline),
            (.response(status: 403, body: "{}"), .limitReached(until: nil)),
            (.response(status: 500, body: "Oops"), .errorStatus(500)),
            (.response(status: 200, body: "<html>"), .unreadable),
        ]
        for (answer, failure) in failures {
            await gitHub.set(answer)
            let list = makeList(gitHub)
            await list.load()
            XCTAssertEqual(list.releases?.count, 2)
            XCTAssertEqual(list.readTime, readTime)
            XCTAssertEqual(list.failure, failure)
        }
    }

    /// While the limit is reached GitHub is left alone until the time it gave.
    func testLimitReachedWaitsUntilGitHubAnswersAgain() async {
        let end = time + 600
        for status in [403, 429] {
            let gitHub = FakeGitHub(.response(status: status, body: #"{"message": "API rate limit exceeded"}"#, headers: [
                "X-RateLimit-Remaining": "0", "X-RateLimit-Reset": String(Int(end.timeIntervalSince1970)),
            ]))
            let list = makeList(gitHub)
            let start = time
            await list.load()
            XCTAssertEqual(list.failure, .limitReached(until: end))
            time = end - 1
            await list.load()
            await assertRequestCount(gitHub, 1)
            time = end
            await list.load()
            await assertRequestCount(gitHub, 2)
            time = start
        }
    }

    func testRetryAfterAndHeadersThatMakeNoSense() async {
        let cases: [([String: String], Date?)] = [
            (["Retry-After": "60"], time + 60),
            // A refusal for another reason, with requests left in the hour.
            (["X-RateLimit-Remaining": "12", "X-RateLimit-Reset": "1800000600"], nil),
            (["Retry-After": "soon"], nil),
            // Never longer than GitHub's own hour.
            (["Retry-After": "99999999"], time + 3600),
        ]
        for (headers, end) in cases {
            let list = makeList(FakeGitHub(.response(status: 429, body: "", headers: headers)))
            await list.load()
            XCTAssertEqual(list.failure, .limitReached(until: end), "\(headers)")
        }
    }

    func testBrokenAnswersAreNotKept() async {
        for body in ["", "<html></html>", "{}", #"[{"id": 1}]"#, #"[{"id": 1, "tag_name": "v1", "draft": false, "published_at": "yesterday"}]"#] {
            let list = makeList(FakeGitHub(.response(status: 200, body: body)))
            await list.load()
            XCTAssertNil(list.releases, body)
            XCTAssertEqual(list.failure, .unreadable, body)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appending(path: "releases.plist").path))
    }

    /// A kept file that is damaged counts as none.
    func testDamagedKeptAnswerIsReadAgain() async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("damaged".utf8).write(to: folder.appending(path: "releases.plist"))
        let gitHub = FakeGitHub(.response(status: 200, body: Self.releases))
        let list = makeList(gitHub)
        await list.load()
        await assertRequestCount(gitHub, 1)
        XCTAssertEqual(list.releases?.count, 2)
    }

    private func assertRequestCount(_ gitHub: FakeGitHub, _ expected: Int, line: UInt = #line) async {
        let count = await gitHub.requests.count
        XCTAssertEqual(count, expected, line: line)
    }

    // MARK: Markdown

    /// The blocks as short texts, to compare with.
    private func outline(_ markdown: String) -> [String] {
        MarkdownBlock.blocks(in: markdown).map { block in
            let text = String(block.text.characters)
            return switch block.kind {
            case .heading(let level): "h\(level) \(text)"
            case .listItem(let marker, let depth): "\(depth)[\(marker)] \(text)"
            case .paragraph: "p \(text)"
            }
        }
    }

    func testMarkdownHeadingsListsAndParagraphs() {
        XCTAssertEqual(outline("""
            First words, **bold** and `code`.

            Second paragraph.

            ## What it does

            - One
              - Inside
            - Two

              More of two

            ***

            1. Uno
            2. Due
            """), ["p First words, bold and code.", "p Second paragraph.", "h2 What it does", "1[•] One", "2[•] Inside", "1[•] Two",
                   "1[] More of two", "1[1.] Uno", "1[2.] Due"])
        XCTAssertEqual(outline(""), [])
        // GitHub's web form writes line ends as Windows does.
        XCTAssertEqual(outline("## A\r\n\r\n- One\r\n- Two\r\n"), ["h2 A", "1[•] One", "1[•] Two"])
    }

    func testPicturesAndHTMLAreLeftOut() {
        let blocks = MarkdownBlock.blocks(in: """
            ![A window](https://example.com/a.png)

            <img src="https://example.com/b.png">

            Text<br>here
            """)
        XCTAssertEqual(blocks.map { String($0.text.characters) }, ["A window", "Texthere"])
        for block in blocks { XCTAssertTrue(block.text.runs.allSatisfy { $0.imageURL == nil }) }
    }

    /// Links in the text open only what links in a PDF may open.
    func testOnlyWebAndEmailLinksStayLinks() {
        let blocks = MarkdownBlock.blocks(in: """
            [web](https://example.com/) [plain](HTTP://example.com/) [mail](mailto:a@example.com) \
            [file](file:///etc/hosts) [share](smb://example.com/a) [script](javascript:alert(1)) \
            [settings](x-apple.systempreferences:) [relative](docs/a.md)
            """)
        let links = blocks.flatMap { $0.text.runs.compactMap(\.link) }
        XCTAssertEqual(links.map(\.absoluteString), ["https://example.com/", "HTTP://example.com/", "mailto:a@example.com"])
        XCTAssertEqual(blocks.map { String($0.text.characters) }, ["web plain mail file share script settings relative"])
    }
}
