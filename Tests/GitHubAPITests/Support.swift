// SPDX-License-Identifier: Apache-2.0
import Foundation
@testable import GitHubAPI

/// Answers requests with queued responses and records them.
actor MockTransport: HTTPTransport {
    struct NoResponse: Error {}

    private var responses: [HTTPResponse]
    private(set) var requests: [HTTPRequest] = []

    init(_ responses: [HTTPResponse]) {
        self.responses = responses
    }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        requests.append(request)
        guard !responses.isEmpty else { throw NoResponse() }
        return responses.removeFirst()
    }
}

/// Records the waits of a device flow instead of sleeping.
actor SleepRecorder {
    private(set) var durations: [Duration] = []

    func sleep(_ duration: Duration) {
        durations.append(duration)
    }
}

extension HTTPResponse {
    static func json(_ text: String, status: Int = 200, headers: [String: String] = [:]) -> HTTPResponse {
        HTTPResponse(statusCode: status, headers: headers, body: Data(text.utf8))
    }
}

enum Fixtures {
    static let user = #"""
    {"login":"octocat","id":1,"name":"The Octocat","avatar_url":"https://avatars.githubusercontent.com/u/1?v=4",
     "html_url":"https://github.com/octocat","type":"User","site_admin":false}
    """#

    static func repository(id: Int = 1296269, name: String = "Hello-World") -> String {
        #"""
        {"id":\#(id),"name":"\#(name)","full_name":"octocat/\#(name)",
         "owner":{"login":"octocat","id":1,"avatar_url":"https://avatars.githubusercontent.com/u/1?v=4"},
         "private":false,"description":"This your first repo!","fork":false,"archived":false,
         "html_url":"https://github.com/octocat/\#(name)","default_branch":"main",
         "pushed_at":"2026-12-13T16:53:34Z","updated_at":"2026-12-13T16:53:34Z",
         "permissions":{"admin":true,"maintain":true,"push":true,"triage":true,"pull":true},
         "topics":["octocat"],"license":null}
        """#
    }
}
