// 取り込みの書き込みバッファ（DeferredWriteBuffer）: しきい値までは DB を触らず、
// 件数・経過時間・終了時に積んだ順でまとめて流すことを検証する。

import Fluent
import FluentSQLiteDriver
import Foundation
import Testing
import Vapor

@testable import BltIngestCore
@testable import BltStoreCore

private final class Recorder: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String] = []
    func add(_ s: String) { lock.withLock { items.append(s) } }
    var all: [String] { lock.withLock { items } }
}

private final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var t = Date(timeIntervalSince1970: 0)
    func now() -> Date { lock.withLock { t } }
    func advance(_ s: Double) { lock.withLock { t = t.addingTimeInterval(s) } }
}

private func withApp(_ body: (Application) async throws -> Void) async throws {
    let app = try await Application.make(.testing)
    do {
        app.databases.use(.sqlite(.testMemory), as: .sqlite)
        try await body(app)
    } catch {
        try? await app.asyncShutdown()
        throw error
    }
    try await app.asyncShutdown()
}

@Suite("DeferredWriteBuffer")
struct DeferredWriteBufferTests {
    @Test("件数のしきい値まで書かず、超えたら積んだ順に流す")
    func flushesAtMaxItems() async throws {
        try await withApp { app in
            let rec = Recorder()
            let buffer = DeferredWriteBuffer(
                db: app.db, label: "t",
                config: DeferredWriteBufferConfig(maxItems: 3, maxAgeSeconds: 3600))
            try await buffer.add(context: "a") { _ in rec.add("a") }
            try await buffer.add(context: "b") { _ in rec.add("b") }
            #expect(rec.all.isEmpty)
            #expect(buffer.pendingCount == 2)
            try await buffer.add(context: "c") { _ in rec.add("c") }
            #expect(rec.all == ["a", "b", "c"])
            #expect(buffer.pendingCount == 0)
        }
    }

    @Test("経過時間のしきい値を超えたら流す")
    func flushesAtMaxAge() async throws {
        try await withApp { app in
            let rec = Recorder()
            let clock = TestClock()
            let buffer = DeferredWriteBuffer(
                db: app.db, label: "t",
                config: DeferredWriteBufferConfig(maxItems: 100, maxAgeSeconds: 60),
                now: { clock.now() })
            try await buffer.add(context: "a") { _ in rec.add("a") }
            clock.advance(30)
            try await buffer.add(context: "b") { _ in rec.add("b") }
            #expect(rec.all.isEmpty)
            clock.advance(31)
            try await buffer.add(context: "c") { _ in rec.add("c") }
            #expect(rec.all == ["a", "b", "c"])
        }
    }

    @Test("run は終了時に残りを流し、body が投げても溜めた分を流してから投げ直す")
    func runFlushesOnSuccessAndError() async throws {
        struct Boom: Error {}
        try await withApp { app in
            let rec = Recorder()
            try await DeferredWriteBuffer.run(
                db: app.db, label: "t",
                config: DeferredWriteBufferConfig(maxItems: 100, maxAgeSeconds: 3600)
            ) { buffer in
                try await buffer.add(context: "a") { _ in rec.add("a") }
            }
            #expect(rec.all == ["a"])

            await #expect(throws: Boom.self) {
                try await DeferredWriteBuffer.run(
                    db: app.db, label: "t",
                    config: DeferredWriteBufferConfig(maxItems: 100, maxAgeSeconds: 3600)
                ) { buffer in
                    try await buffer.add(context: "b") { _ in rec.add("b") }
                    throw Boom()
                }
            }
            #expect(rec.all == ["a", "b"])
        }
    }
}
