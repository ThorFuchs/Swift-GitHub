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

/// Accepts requests and loses every answer, as a dropped connection does.
actor LostResponseTransport: HTTPTransport {
    private let error: any Error
    private(set) var requests: [HTTPRequest] = []

    init(_ error: any Error = URLError(.networkConnectionLost)) {
        self.error = error
    }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        requests.append(request)
        throw error
    }
}

extension HTTPRequest {
    var bodyText: String? {
        body.map { String(decoding: $0, as: UTF8.self) }
    }

    /// The body as a JSON object, to compare all keys whatever their order.
    var bodyObject: NSDictionary? {
        body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? NSDictionary }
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

    /// IDs and numbers differ on purpose: endpoints take the number.
    static func milestone(
        id: Int = 1_002_604, number: Int = 4, title: String = "v1.0", description: String = #""Tracking""#,
        state: String = "open", dueOn: String = "null", closedAt: String = "null"
    ) -> String {
        #"""
        {"url":"https://api.github.com/repos/octocat/Hello-World/milestones/\#(number)",
         "html_url":"https://github.com/octocat/Hello-World/milestone/\#(number)",
         "id":\#(id),"node_id":"MDk6TWlsZXN0b25l","number":\#(number),"state":"\#(state)","title":"\#(title)",
         "description":\#(description),"creator":{"login":"octocat","id":1},"open_issues":4,"closed_issues":8,
         "created_at":"2026-04-10T20:09:31Z","updated_at":"2026-12-14T09:10:11Z",
         "closed_at":\#(closedAt),"due_on":\#(dueOn)}
        """#
    }

    static func issue(
        id: Int = 9_001, number: Int = 7, title: String = "Found a bug", body: String = #""It fails.""#,
        state: String = "open", milestone: String? = "null", pullRequest: Bool = false
    ) -> String {
        let kind = pullRequest ? "pull" : "issues"
        let milestoneField = milestone.map { #""milestone":\#($0),"# } ?? ""
        let pullField = pullRequest
            ? #""pull_request":{"url":"https://api.github.com/repos/octocat/Hello-World/pulls/\#(number)"},"#
            : ""
        return #"""
        {"id":\#(id),"node_id":"MDU6SXNzdWUx","number":\#(number),"title":"\#(title)","body":\#(body),
         "html_url":"https://github.com/octocat/Hello-World/\#(kind)/\#(number)","state":"\#(state)",
         \#(milestoneField)\#(pullField)"labels":[{"id":1,"name":"bug"}],"assignees":[],"comments":0,
         "user":{"login":"octocat","id":1},"created_at":"2026-12-13T16:53:34Z","updated_at":"2026-12-14T09:10:11Z"}
        """#
    }
}

func jsonObject(_ text: String) -> NSDictionary? {
    try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? NSDictionary
}
