import Foundation
import Testing

@testable import BlueTickerCore

private actor CongestedClient: DecisionsCompleting {
    private var errors: [any Error]
    private(set) var calls = 0

    init(_ errors: [any Error]) { self.errors = errors }

    func decide(requestJSON: Data) async throws -> Data {
        calls += 1
        if !errors.isEmpty { throw errors.removeFirst() }
        return Data("ok".utf8)
    }
}

@Suite struct JevDecisionCongestionTests {
    private let congested = ChatCompletionError.httpError(429, "")

    private func send(_ client: CongestedClient, delays: [Double] = [0, 0, 0]) async -> Data? {
        await JevDecisionTransport.decide(
            client: client, requestJSON: Data(), onFailure: "test", rateLimitDelays: delays)
    }

    @Test func congestionIsRetriedAfterEachDelay() async {
        let client = CongestedClient([congested, URLError(.cannotConnectToHost), congested])
        #expect(await send(client) != nil)
        #expect(await client.calls == 4)
    }

    @Test func givesUpAfterTheDelaysAndTheOrdinaryRetry() async {
        let client = CongestedClient(Array(repeating: congested, count: 10))
        #expect(await send(client) == nil)
        // 初回 + 待って送り直す 3 回 + 通常の再試行 1 回。
        #expect(await client.calls == 5)
    }

    @Test func otherErrorsKeepTheSingleRetryAndRejectionsAreNotResent() async {
        let other = CongestedClient(Array(repeating: ChatCompletionError.httpError(500, ""), count: 10))
        #expect(await send(other) == nil)
        #expect(await other.calls == 2)
        let rejected = CongestedClient(Array(repeating: ChatCompletionError.httpError(402, ""), count: 10))
        #expect(await send(rejected) == nil)
        #expect(await rejected.calls == 1)
    }
}
