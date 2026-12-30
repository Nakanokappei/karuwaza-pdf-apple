import Foundation

// What the app reads from its public repository on GitHub, without signing in. This is the only
// place where the app itself connects to the internet, and it does so only while the Lounge, which
// shows these lists, is before the person: never behind a document, and never in the background. The
// request says nothing about the person or their documents; GitHub sees what any connection shows,
// such as the IP address.

/// The app's repository on GitHub.
enum GitHubRepository {
    private static let path = "Nakanokappei/karuwaza-pdf-apple"
    /// Where its lists are read, by name, such as "releases".
    static let apiURL = URL(string: "https://api.github.com/repos/\(path)")!
    /// Where the same lists are for a browser.
    static let webURL = URL(string: "https://github.com/\(path)")!
}

/// Why a list could not be read from GitHub.
enum GitHubFailure: Error, Equatable {
    case offline
    case unreachable
    /// GitHub answers 60 requests an hour from one IP address without signing in. The time is when it
    /// answers again, if it said so.
    case limitReached(until: Date?)
    case errorStatus(Int)
    case unreadable

    /// The reason in words for the person.
    var reason: String {
        switch self {
        case .offline:
            String(localized: "This device is not connected to the internet.")
        case .unreachable:
            String(localized: "GitHub could not be reached.")
        case .limitReached(until: let time?):
            String(localized: "GitHub has been asked too often from this network. Open this again after \(time.formatted(date: .omitted, time: .shortened)).")
        case .limitReached(until: nil):
            String(localized: "GitHub has been asked too often from this network. Open this again later.")
        case .errorStatus(let status):
            String(localized: "GitHub answered with an error (\(String(status))).")
        case .unreadable:
            String(localized: "The answer from GitHub could not be read.")
        }
    }
}

/// One list of the repository, such as its releases: read from GitHub, and kept on the device so that
/// it is asked for at most once an hour and is there without a connection.
///
/// The hour is the app's own rule. An `If-None-Match` request would not spare anything: without
/// signing in, GitHub counts its "not modified" answers against the limit as well.
@MainActor
@Observable
final class GitHubList<Item: Decodable & Sendable> {
    /// Sends a request; tests put their own answers in its place.
    typealias Transport = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    /// What is kept on the device: the answer as it came, so that a later version of the app can read
    /// more out of it, and when it came.
    private struct SavedAnswer: Codable {
        let time: Date
        let answer: Data
    }

    /// The items last read, now or earlier. Nil while there are none to show.
    private(set) var items: [Item]?
    /// When GitHub gave them.
    private(set) var readTime: Date?
    /// Why the last try failed; nil after one that did not.
    private(set) var failure: GitHubFailure?
    /// When it did.
    @ObservationIgnored private var failureTime: Date?

    @ObservationIgnored private let url: URL
    @ObservationIgnored private let savedAnswerURL: URL
    @ObservationIgnored private let transport: Transport
    @ObservationIgnored private let now: () -> Date
    /// The request on its way. It goes on when the Lounge closes, so that its answer is not wasted.
    @ObservationIgnored private var request: Task<Void, Never>?

    /// - Parameters:
    ///   - name: the list's name in GitHub's API, such as "releases".
    ///   - itemsPerPage: how many to ask for at once, 100 at most; without it GitHub gives 30. The app
    ///     reads the first page only.
    ///   - folder: where the answer is kept.
    init(_ name: String,
         itemsPerPage: Int? = nil,
         folder: URL = .cachesDirectory.appending(path: "GitHub", directoryHint: .isDirectory),
         transport: @escaping Transport = GitHubConnection.send,
         now: @escaping () -> Date = { .now }) {
        let url = GitHubRepository.apiURL.appending(path: name)
        self.url = itemsPerPage.map { url.appending(queryItems: [URLQueryItem(name: "per_page", value: String($0))]) } ?? url
        savedAnswerURL = folder.appending(path: "\(name).plist")
        self.transport = transport
        self.now = now
    }

    /// Has the list ready for the Lounge: what is kept on the device at once, and what GitHub has now if
    /// an hour has gone by since. Called each time the Lounge is shown, which can be many times a minute.
    func load() async {
        if let request { return await request.value }
        if items == nil { readSavedAnswer() }
        guard shouldAskGitHub else { return }
        let request = Task { await askGitHub() }
        self.request = request
        await request.value
        self.request = nil
    }

    /// Not within an hour of the last answer, nor before the time GitHub gave when its limit was
    /// reached, nor for some minutes after another failure, but at once when the device was offline: then
    /// GitHub was not asked. A time in the future comes from a clock that was set back, and does not count.
    private var shouldAskGitHub: Bool {
        if case .limitReached(until: let time?) = failure, now() < time { return false }
        if failure != nil, failure != .offline, isWithin(GitHubConnection.failureWaitSeconds, of: failureTime) { return false }
        return !isWithin(GitHubConnection.hourSeconds, of: readTime)
    }

    private func isWithin(_ seconds: TimeInterval, of time: Date?) -> Bool {
        time.map { (0..<seconds).contains(now().timeIntervalSince($0)) } ?? false
    }

    /// Asks GitHub and keeps its answer. After a failure the items there were stay.
    private func askGitHub() async {
        do {
            let answer = try await answer()
            let time = now()
            items = try Self.items(in: answer)
            readTime = time
            failure = nil
            save(SavedAnswer(time: time, answer: answer))
        } catch let failure as GitHubFailure {
            self.failure = failure
        } catch let error as URLError where [.notConnectedToInternet, .networkConnectionLost, .dataNotAllowed].contains(error.code) {
            failure = .offline
        } catch {
            failure = .unreachable
        }
        failureTime = failure == nil ? nil : now()
    }

    /// The body of GitHub's answer, if that is a list and not an error.
    private func answer() async throws -> Data {
        var request = URLRequest(url: url)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        // GitHub wants a name. The system's own would add the versions of the app and the system, and
        // the languages the person reads.
        request.setValue("KaruwazaPDF", forHTTPHeaderField: "User-Agent")
        request.setValue("en", forHTTPHeaderField: "Accept-Language")
        let (answer, response) = try await transport(request)
        guard let response = response as? HTTPURLResponse else { throw GitHubFailure.unreadable }
        switch response.statusCode {
        case 200: return answer
        case 403, 429: throw GitHubFailure.limitReached(until: limitEnd(in: response))
        default: throw GitHubFailure.errorStatus(response.statusCode)
        }
    }

    /// When GitHub answers again, from the headers it sends with a refusal. At most an hour from now,
    /// which is how long its limit lasts, so that a wrong header cannot keep the app from asking.
    private func limitEnd(in response: HTTPURLResponse) -> Date? {
        func seconds(_ header: String) -> TimeInterval? {
            response.value(forHTTPHeaderField: header).flatMap(TimeInterval.init)
        }
        let end = seconds("Retry-After").map { now().addingTimeInterval($0) }
            // The hour's requests may be left when the refusal has another reason.
            ?? (seconds("X-RateLimit-Remaining") == 0 ? seconds("X-RateLimit-Reset").map(Date.init(timeIntervalSince1970:)) : nil)
        return end.map { min($0, now().addingTimeInterval(GitHubConnection.hourSeconds)) }
    }

    private static func items(in answer: Data) throws -> [Item] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do { return try decoder.decode([Item].self, from: answer) } catch { throw GitHubFailure.unreadable }
    }

    /// Takes up the answer kept on the device. One that is gone or cannot be read counts as none.
    private func readSavedAnswer() {
        guard let data = try? Data(contentsOf: savedAnswerURL),
              let saved = try? PropertyListDecoder().decode(SavedAnswer.self, from: data),
              let savedItems = try? Self.items(in: saved.answer) else { return }
        (items, readTime) = (savedItems, saved.time)
    }

    /// Without the file the list is only asked for again, so a failure is noted and nothing more.
    private func save(_ saved: SavedAnswer) {
        do {
            let encoder = PropertyListEncoder()
            encoder.outputFormat = .binary
            try FileManager.default.createDirectory(at: savedAnswerURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try encoder.encode(saved).write(to: savedAnswerURL, options: .atomic)
        } catch {
            NSLog("The answer from GitHub could not be kept: %@", error.localizedDescription)
        }
    }
}

/// The connection to GitHub that all lists share.
enum GitHubConnection {
    /// How long an answer is good for, and how long GitHub's limit lasts.
    static let hourSeconds: TimeInterval = 60 * 60
    /// How long to leave GitHub alone after a failure.
    static let failureWaitSeconds: TimeInterval = 5 * 60

    /// Keeps no cookies and no copies of its own.
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 15
        return URLSession(configuration: configuration)
    }()

    @Sendable static func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
        // The app that the tests run in shows a Lounge too. Tests connect to nothing.
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil { throw URLError(.notConnectedToInternet) }
        return try await session.data(for: request)
    }
}
