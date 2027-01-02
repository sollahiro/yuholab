import Testing
import Foundation
@testable import BltCore

@Suite struct UserPathsTests {

    @Test func testDefaultUserDataPathUsesEnv() throws {
        let tmpDir = try ServiceTestSupport.makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let path = tmpDir.appendingPathComponent("custom-data", isDirectory: true)

        let environment = ["BLT_USER_DATA_PATH": path.path]
        #expect(defaultUserDataPath(environment: environment).path == path.path)
    }
}
