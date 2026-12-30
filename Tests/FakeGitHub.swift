import XCTest

/// Stands in for GitHub: gives the answer it is set to and notes what it was asked.
actor FakeGitHub {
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

extension XCTestCase {
    /// Checks how often GitHub was asked.
    @MainActor
    func assertRequestCount(_ gitHub: FakeGitHub, _ expected: Int, file: StaticString = #filePath, line: UInt = #line) async {
        let count = await gitHub.requests.count
        XCTAssertEqual(count, expected, file: file, line: line)
    }
}
