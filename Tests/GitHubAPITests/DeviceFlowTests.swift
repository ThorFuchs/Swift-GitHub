// SPDX-License-Identifier: Apache-2.0
import Foundation
import Testing
@testable import GitHubAPI

@Suite("Device flow")
struct DeviceFlowTests {
    static let codeResponse = HTTPResponse.json(#"""
    {"device_code":"3584d83530557fdd1f46af8289938c8ef79f9dc5","user_code":"WDJB-MJHT",
     "verification_uri":"https://github.com/login/device","expires_in":900,"interval":5}
    """#)

    func makeFlow(_ transport: MockTransport, recorder: SleepRecorder, scopes: [String] = []) -> GitHubDeviceFlow {
        GitHubDeviceFlow(
            clientID: "Iv1.client",
            scopes: scopes,
            configuration: .githubDotCom,
            transport: transport,
            sleep: { await recorder.sleep($0) }
        )
    }

    @Test("Requests a user code")
    func start() async throws {
        let transport = MockTransport([Self.codeResponse])
        let flow = makeFlow(transport, recorder: SleepRecorder(), scopes: ["repo", "read:user"])

        let authorization = try await flow.start()

        #expect(authorization == GitHubDeviceAuthorization(
            deviceCode: "3584d83530557fdd1f46af8289938c8ef79f9dc5",
            userCode: "WDJB-MJHT",
            verificationURL: URL(string: "https://github.com/login/device")!,
            expiresIn: .seconds(900),
            interval: .seconds(5)
        ))
        let request = try #require(await transport.requests.first)
        #expect(request.method == .post)
        #expect(request.url.absoluteString == "https://github.com/login/device/code")
        #expect(request.headers["Accept"] == "application/json")
        #expect(request.headers["Authorization"] == nil)
        let body = String(decoding: try #require(request.body), as: UTF8.self)
        #expect(body == "client_id=Iv1.client&scope=repo%20read%3Auser")
    }

    @Test("Polls until the user enters the code, slowing down when told")
    func token() async throws {
        let transport = MockTransport([
            .json(#"{"error":"authorization_pending","error_description":"pending"}"#),
            .json(#"{"error":"slow_down","error_description":"too fast","interval":10}"#),
            .json(#"""
            {"access_token":"ghu_token","token_type":"bearer","scope":"","expires_in":28800,
             "refresh_token":"ghr_refresh","refresh_token_expires_in":15811200}
            """#),
        ])
        let recorder = SleepRecorder()
        let flow = makeFlow(transport, recorder: recorder)
        let authorization = GitHubDeviceAuthorization(
            deviceCode: "device", userCode: "WDJB-MJHT",
            verificationURL: URL(string: "https://github.com/login/device")!,
            expiresIn: .seconds(900), interval: .seconds(5)
        )

        let token = try await flow.waitForToken(authorization)

        #expect(token.token == GitHubToken("ghu_token"))
        #expect(token.scopes == [])
        #expect(token.expiresIn == .seconds(28800))
        #expect(token.refreshToken == GitHubToken("ghr_refresh"))
        #expect(await recorder.durations == [.seconds(5), .seconds(5), .seconds(10)])
        let request = try #require(await transport.requests.last)
        #expect(request.url.absoluteString == "https://github.com/login/oauth/access_token")
        let body = String(decoding: try #require(request.body), as: UTF8.self)
        #expect(body == "client_id=Iv1.client&device_code=device&grant_type=urn%3Aietf%3Aparams%3Aoauth%3Agrant-type%3Adevice_code")
    }

    @Test("Reports a declined sign-in")
    func declined() async throws {
        let transport = MockTransport([.json(#"{"error":"access_denied"}"#)])
        let flow = makeFlow(transport, recorder: SleepRecorder())
        let authorization = GitHubDeviceAuthorization(
            deviceCode: "device", userCode: "CODE",
            verificationURL: URL(string: "https://github.com/login/device")!,
            expiresIn: .seconds(900), interval: .seconds(5)
        )

        await #expect(throws: GitHubError.deviceFlow(.accessDenied)) {
            _ = try await flow.waitForToken(authorization)
        }
    }

    @Test("Gives up when the code expires")
    func expired() async throws {
        let pending = HTTPResponse.json(#"{"error":"authorization_pending"}"#)
        let transport = MockTransport([pending, pending, pending])
        let recorder = SleepRecorder()
        let flow = makeFlow(transport, recorder: recorder)
        let authorization = GitHubDeviceAuthorization(
            deviceCode: "device", userCode: "CODE",
            verificationURL: URL(string: "https://github.com/login/device")!,
            expiresIn: .seconds(10), interval: .seconds(5)
        )

        await #expect(throws: GitHubError.deviceFlow(.expired)) {
            _ = try await flow.waitForToken(authorization)
        }
        #expect(await transport.requests.count == 2)
    }

    @Test("Reports device flow that the app hasn't enabled")
    func disabled() async throws {
        let transport = MockTransport([.json(#"{"error":"device_flow_disabled","error_description":"Device Flow must be explicitly enabled for this App"}"#)])
        let flow = makeFlow(transport, recorder: SleepRecorder())

        await #expect(throws: GitHubError.deviceFlow(.disabled)) {
            _ = try await flow.start()
        }
    }
}
