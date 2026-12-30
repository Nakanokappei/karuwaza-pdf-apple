import XCTest
@testable import KaruwazaPDF

/// Tests of Discussions: reading GitHub's list, also when parts of it are missing, and where its rows lead.
/// Nothing here connects to the internet. How lists are kept, and asked for once an hour, is the same for
/// all of them and tested in `ReleaseNotesTests`.
@MainActor
final class DiscussionsTests: XCTestCase {

    /// Three discussions, the oldest first as GitHub gives them, with only some of the fields it sends.
    private static let discussions = """
        [{"number": 1, "title": "Karuwaza PDF 0.3.0", "comments": 0, "state": "open",
          "category": {"id": 5, "name": "Announcements", "created_at": "2026-12-30T07:38:15.000Z"},
          "user": {"login": "Nakanokappei", "id": 7}, "html_url": "https://github.com/Nakanokappei/karuwaza-pdf-apple/discussions/1",
          "created_at": "2026-12-30T07:38:23Z", "updated_at": "2027-01-20T00:00:00Z", "body": "The first version"},
         {"number": 4, "title": "**Not** <b>bold</b> [link](file:///etc/hosts)", "comments": 1, "state": "locked",
          "category": {"name": "Q&A"}, "user": null, "updated_at": "2027-01-10T00:00:00Z"},
         {"number": 9, "title": "Vertical text", "comments": 12, "state": "closed",
          "category": {"name": "Ideas"}, "user": {"login": "someone"}, "updated_at": "2027-01-15T00:00:00Z"}]
        """

    private var folder: URL!
    private var time = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUp() async throws {
        folder = .temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func makeList(_ gitHub: FakeGitHub) -> GitHubList<Discussion> {
        GitHubList("discussions", itemsPerPage: 100, folder: folder, transport: { try await gitHub.send($0) }, now: { self.time })
    }

    private func discussions(in body: String) async throws -> [Discussion] {
        let list = makeList(FakeGitHub(.response(status: 200, body: body)))
        await list.load()
        return try XCTUnwrap(list.discussions)
    }

    // MARK: Reading the answer

    func testDiscussionsAreReadWithTheLastUpdatedFirst() async throws {
        let discussions = try await discussions(in: Self.discussions)
        XCTAssertEqual(discussions.map(\.number), [1, 9, 4])
        XCTAssertEqual(discussions[1], Discussion(number: 9, title: "Vertical text", category: .init(name: "Ideas"),
                                                  author: .init(login: "someone"), commentCount: 12,
                                                  updatedTime: Date(timeIntervalSince1970: 1_799_971_200)))
        // The title stays as it was typed.
        XCTAssertEqual(discussions[2].title, "**Not** <b>bold</b> [link](file:///etc/hosts)")
    }

    /// An account that is gone leaves no author, and other parts may be missing as well.
    func testMissingPartsDoNotLoseTheList() async throws {
        let discussions = try await discussions(in: """
            [{"number": 1, "title": "Only a title"},
             {"number": 2, "title": "Empty", "user": null, "category": null, "comments": null, "updated_at": null},
             {"number": 3, "title": "All", "user": {"login": "a"}, "category": {"name": "b"}, "comments": 2, "updated_at": "2027-01-15T00:00:00Z"}]
            """)
        XCTAssertEqual(discussions.map(\.number), [3, 2, 1])
        for discussion in discussions.dropFirst() {
            XCTAssertNil(discussion.author)
            XCTAssertNil(discussion.category)
            XCTAssertNil(discussion.commentCount)
            XCTAssertNil(discussion.updatedTime)
        }
    }

    func testRequestAsksForAsManyAsGitHubGives() async throws {
        let gitHub = FakeGitHub(.response(status: 200, body: "[]"))
        let list = makeList(gitHub)
        await list.load()
        let requests = await gitHub.requests
        let request = try XCTUnwrap(requests.first)
        XCTAssertEqual(request.url?.absoluteString, "https://api.github.com/repos/Nakanokappei/karuwaza-pdf-apple/discussions?per_page=100")
        XCTAssertEqual(request.allHTTPHeaderFields, ["Accept": "application/vnd.github+json", "X-GitHub-Api-Version": "2022-11-28",
                                                     "User-Agent": "KaruwazaPDF", "Accept-Language": "en"])
        XCTAssertEqual(list.discussions, [])
    }

    // MARK: Failures

    func testBrokenAnswers() async {
        for body in ["", "<html></html>", #"{"message": "Moved"}"#, #"[{"title": "No number"}]"#, #"[{"number": 1}]"#,
                     #"[{"number": "1/../../../evil", "title": "Not a number"}]"#] {
            let list = makeList(FakeGitHub(.response(status: 200, body: body)))
            await list.load()
            XCTAssertNil(list.discussions, body)
            XCTAssertEqual(list.failure, .unreadable, body)
        }
    }

    /// GitHub does not describe this list among its REST API, so it may stop. Then the earlier list stays, or
    /// there is only the reason, beside which the Lounge has the link to GitHub.
    func testListThatGitHubNoLongerGives() async {
        let gitHub = FakeGitHub(.response(status: 404, body: #"{"message": "Not Found"}"#))
        let list = makeList(gitHub)
        await list.load()
        XCTAssertNil(list.discussions)
        XCTAssertEqual(list.failure, .errorStatus(404))

        await gitHub.set(.response(status: 200, body: Self.discussions))
        time += GitHubConnection.failureWaitSeconds
        await list.load()
        let readTime = time
        time += 2 * 3600
        await gitHub.set(.response(status: 404, body: #"{"message": "Not Found"}"#))
        let listAfterLaunch = makeList(gitHub)
        await listAfterLaunch.load()
        XCTAssertEqual(listAfterLaunch.discussions?.count, 3)
        XCTAssertEqual(listAfterLaunch.readTime, readTime)
        XCTAssertEqual(listAfterLaunch.failure, .errorStatus(404))
        await assertRequestCount(gitHub, 3)
    }

    // MARK: Where a row leads

    /// Whatever address the answer gives, a row opens the discussion's page in the app's own repository.
    func testAddressesInTheAnswerAreNotOpened() async throws {
        for address in ["https://github.com/Nakanokappei/karuwaza-pdf-apple/discussions/12", "https://example.com/", "http://github.com/",
                        "https://github.com/someone/else/discussions/12", "https://github.com@example.com/", "file:///etc/hosts",
                        "smb://example.com/a", "javascript:alert(1)", "x-apple.systempreferences:", "not an address", ""] {
            let discussions = try await discussions(in: #"[{"number": 12, "title": "A", "html_url": "\#(address)"}]"#)
            // Each address has a kept answer of its own.
            time += 3600
            let url = try XCTUnwrap(discussions.first).webURL
            XCTAssertEqual(url.absoluteString, "https://github.com/Nakanokappei/karuwaza-pdf-apple/discussions/12", address)
            XCTAssertTrue(LinkPolicy.opens(url))
        }
    }

    func testPagesOnGitHub() {
        XCTAssertEqual(GitHubRepository.discussionsURL.absoluteString, "https://github.com/Nakanokappei/karuwaza-pdf-apple/discussions")
        XCTAssertEqual(GitHubRepository.newDiscussionURL.absoluteString, "https://github.com/Nakanokappei/karuwaza-pdf-apple/discussions/new/choose")
    }
}
