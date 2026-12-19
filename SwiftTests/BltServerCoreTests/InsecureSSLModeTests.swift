import Testing

@testable import BltServerCore

@Suite struct InsecureSSLModeTests {
    @Test func refusesDisableOnRemoteHost() {
        #expect(insecureSSLModeRefusal(urlString: "postgres://u:p@ep-x.neon.tech/db?sslmode=disable") != nil)
    }

    @Test func allowsDisableOnLoopback() {
        #expect(insecureSSLModeRefusal(urlString: "postgres://u:p@localhost:5432/db?sslmode=disable") == nil)
        #expect(insecureSSLModeRefusal(urlString: "postgres://u:p@127.0.0.1/db?sslmode=disable") == nil)
    }

    @Test func allowsRequireAndUnspecified() {
        #expect(insecureSSLModeRefusal(urlString: "postgres://u:p@ep-x.neon.tech/db?sslmode=require") == nil)
        #expect(insecureSSLModeRefusal(urlString: "postgres://u:p@ep-x.neon.tech/db") == nil)
    }
}
