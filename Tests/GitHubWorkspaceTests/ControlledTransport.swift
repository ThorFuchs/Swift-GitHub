// SPDX-License-Identifier: Apache-2.0
import Foundation
import GitHubAPI

/// A transport in front of ``FakeGitHub`` that can hold requests, so tests
/// can order events around a workspace's suspensions.
actor ControlledTransport: HTTPTransport {
    let github: FakeGitHub
    private var holds: [(method: HTTPMethod, fragment: String, hold: Hold)] = []
    private var failures: [(method: HTTPMethod, fragment: String)] = []

    private var losses: [(method: HTTPMethod, fragment: String)] = []

    struct Failure: Error {}

    init(_ github: FakeGitHub) {
        self.github = github
    }

    /// Holds the next request whose path contains `fragment`.
    func hold(_ method: HTTPMethod, containing fragment: String) -> Hold {
        let hold = Hold()
        holds.append((method, fragment, hold))
        return hold
    }

    /// Fails the next request whose path contains `fragment`, without
    /// sending it.
    func fail(_ method: HTTPMethod, containing fragment: String) {
        failures.append((method, fragment))
    }

    /// Delivers the next request whose path contains `fragment`, but loses
    /// the answer.
    func loseAnswer(_ method: HTTPMethod, containing fragment: String) {
        losses.append((method, fragment))
    }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        if let index = failures.firstIndex(where: { request.method == $0.method && request.url.path.contains($0.fragment) }) {
            failures.remove(at: index)
            throw Failure()
        }
        if let index = holds.firstIndex(where: { request.method == $0.method && request.url.path.contains($0.fragment) }) {
            let hold = holds.remove(at: index).hold
            await hold.arrive()
        }
        if let index = losses.firstIndex(where: { request.method == $0.method && request.url.path.contains($0.fragment) }) {
            losses.remove(at: index)
            _ = try await github.send(request)
            throw Failure()
        }
        // Returns normally even if the task was cancelled meanwhile.
        return try await github.send(request)
    }
}

/// One held request.
actor Hold {
    private var arrived = false
    private var released = false
    private var arrivalWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseWaiter: CheckedContinuation<Void, Never>?

    /// Waits until the request is being held.
    func reached() async {
        if arrived { return }
        await withCheckedContinuation { arrivalWaiters.append($0) }
    }

    /// Lets the request through.
    func release() {
        released = true
        releaseWaiter?.resume()
        releaseWaiter = nil
    }

    fileprivate func arrive() async {
        arrived = true
        for waiter in arrivalWaiters { waiter.resume() }
        arrivalWaiters = []
        if released { return }
        await withCheckedContinuation { releaseWaiter = $0 }
    }
}
