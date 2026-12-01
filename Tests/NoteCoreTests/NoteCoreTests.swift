import XCTest
@testable import NoteCore

final class SyncPlannerTests: XCTestCase {
    private func L(_ hash: String, size: Int64 = 10) -> LocalFile { LocalFile(path: "a", size: size, mtime: 1, hash: hash) }
    private func R(_ sig: String, size: Int64 = 10) -> RemoteItem {
        RemoteItem(path: "a", isDirectory: false, size: size, etag: sig, modified: nil)
    }
    private func S(_ h: String, _ sig: String) -> SyncStateEntry {
        SyncStateEntry(localHash: h, localSize: 10, localMTime: 1, remoteSignature: sig)
    }

    func testFirstSync() {
        XCTAssertEqual(SyncPlanner.decide(local: L("h"), remote: nil, state: nil), .upload)
        XCTAssertEqual(SyncPlanner.decide(local: nil, remote: R("e"), state: nil), .download)
        XCTAssertEqual(SyncPlanner.decide(local: L("h"), remote: R("e"), state: nil), .adopt)
        XCTAssertEqual(SyncPlanner.decide(local: L("h", size: 5), remote: R("e"), state: nil), .conflict)
    }
    func testChanges() {
        let s = S("h", "e")
        XCTAssertEqual(SyncPlanner.decide(local: L("h"), remote: R("e"), state: s), .none)
        XCTAssertEqual(SyncPlanner.decide(local: L("h2"), remote: R("e"), state: s), .upload)
        XCTAssertEqual(SyncPlanner.decide(local: L("h"), remote: R("e2"), state: s), .download)
        XCTAssertEqual(SyncPlanner.decide(local: L("h2"), remote: R("e2"), state: s), .conflict)
    }
    func testDeletes() {
        let s = S("h", "e")
        XCTAssertEqual(SyncPlanner.decide(local: nil, remote: R("e"), state: s), .deleteRemote)
        XCTAssertEqual(SyncPlanner.decide(local: L("h"), remote: nil, state: s), .deleteLocal)
        XCTAssertEqual(SyncPlanner.decide(local: nil, remote: R("e2"), state: s), .download)
        XCTAssertEqual(SyncPlanner.decide(local: L("h2"), remote: nil, state: s), .upload)
        XCTAssertEqual(SyncPlanner.decide(local: nil, remote: nil, state: s), .dropState)
        XCTAssertEqual(SyncPlanner.decide(local: nil, remote: nil, state: nil), .none)
    }
}

final class AudioSyncIndexTests: XCTestCase {
    private func stroke(_ id: String, ts: Double?, y: Double, x0: Double = 0, x1: Double = 100) -> StrokeRecord {
        func pt(_ x: Double) -> StrokePoint {
            StrokePoint(x: x, y: y, t: 0, force: 1, azimuth: 0, altitude: 0, w: 2, h: 2, o: 1)
        }
        return StrokeRecord(id: id, tool: .pen, colorHex: "#000000FF", startTime: 0,
                            audioTimestamp: ts, points: [pt(x0), pt(x1)])
    }

    func testVisibleCount() {
        let idx = AudioSyncIndex(strokes: [stroke("a", ts: 1, y: 0), stroke("b", ts: 3, y: 0),
                                           stroke("c", ts: 5, y: 0), stroke("n", ts: nil, y: 0)])
        XCTAssertEqual(idx.visibleCount(at: 0), 0)
        XCTAssertEqual(idx.visibleCount(at: 3), 2)
        XCTAssertEqual(idx.visibleCount(at: 99), 3)
    }

    func testNearestRespectsThreshold() {
        let idx = AudioSyncIndex(strokes: [stroke("a", ts: 1, y: 100)])
        XCTAssertNotNil(idx.nearestIndex(x: 50, y: 110, threshold: 20))
        XCTAssertNil(idx.nearestIndex(x: 50, y: 200, threshold: 20))
    }

    func testSeekGoesToStartOfLine() {
        // 第一行 (y=100) 在 10~12 秒寫；第二行 (y=200) 在 30~31 秒寫
        let idx = AudioSyncIndex(strokes: [
            stroke("l1a", ts: 10, y: 100), stroke("l1b", ts: 11, y: 102), stroke("l1c", ts: 12, y: 99),
            stroke("l2a", ts: 30, y: 200), stroke("l2b", ts: 31, y: 201)
        ])
        XCTAssertEqual(idx.seekTime(near: 50, y: 99, threshold: 10), 10)
        XCTAssertEqual(idx.seekTime(near: 50, y: 201, threshold: 10), 30)
    }
}

final class ModelRoundTripTests: XCTestCase {
    func testPageJSONRoundTrip() throws {
        var page = PageModel.blank()
        page.audio = AudioTrack(fileName: "page_01_audio.m4a", startedAtEpoch: 1_800_000_000.123, duration: 12.5)
        page.strokes = [StrokeRecord(id: "s1", tool: .pencil, colorHex: "#112233FF", startTime: 1_800_000_001.456,
                                     audioTimestamp: 1.333,
                                     points: [StrokePoint(x: 1, y: 2, t: 0, force: 0.5, azimuth: 0, altitude: 1, w: 3, h: 3, o: 1)])]
        let data = try JSONEncoder().encode(page)
        let back = try JSONDecoder().decode(PageModel.self, from: data)
        XCTAssertEqual(page, back)
    }
}
