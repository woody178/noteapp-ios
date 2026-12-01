import Foundation

/// 筆畫 ↔ 錄音時間軸的查詢索引（純邏輯，無 UI 相依，可單元測試）。
struct AudioSyncIndex {
    /// 只含有 audioTimestamp 的筆畫，依時間排序
    private(set) var timed: [StrokeRecord]

    init(strokes: [StrokeRecord]) {
        timed = strokes
            .filter { $0.audioTimestamp != nil }
            .sorted { $0.audioTimestamp! < $1.audioTimestamp! }
    }

    /// 播放到 t 秒時，應已顯示的筆畫數（二分搜尋）
    func visibleCount(at t: Double) -> Int {
        var lo = 0, hi = timed.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if timed[mid].audioTimestamp! <= t { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    /// 離點擊位置最近的（有時間戳）筆畫索引；超過 threshold 回傳 nil
    func nearestIndex(x: Double, y: Double, threshold: Double) -> Int? {
        var best: (idx: Int, d: Double)?
        for (i, s) in timed.enumerated() {
            let d = Self.distance(x: x, y: y, to: s.points)
            if d <= threshold, best == nil || d < best!.d { best = (i, d) }
        }
        return best?.idx
    }

    /// 點擊「字行」後應跳轉的秒數：
    /// 從命中的筆畫往前回溯，只要（與前一筆間隔 <= lineGap 秒）且（垂直中心差 <= lineHeight），
    /// 就視為同一行，回傳該行最早的時間戳。這是啟發式規則，不是真正的文字行辨識。
    func seekTime(near x: Double, y: Double, threshold: Double,
                  lineGap: Double = 2.0, lineHeight: Double = 40) -> Double? {
        guard let hitIdx = nearestIndex(x: x, y: y, threshold: threshold) else { return nil }
        let hit = timed[hitIdx]
        var start = hit.audioTimestamp!
        var last = start
        var i = hitIdx - 1
        while i >= 0 {
            let s = timed[i]
            let ts = s.audioTimestamp!
            if last - ts > lineGap { break }
            if abs(s.midY - hit.midY) > lineHeight { break }
            start = ts
            last = ts
            i -= 1
        }
        return start
    }

    static func distance(x: Double, y: Double, to pts: [StrokePoint]) -> Double {
        guard let first = pts.first else { return .infinity }
        if pts.count == 1 { return hypot(x - first.x, y - first.y) }
        var best = Double.infinity
        for i in 0..<(pts.count - 1) {
            best = min(best, segmentDistance(x, y, pts[i].x, pts[i].y, pts[i + 1].x, pts[i + 1].y))
        }
        return best
    }

    private static func segmentDistance(_ px: Double, _ py: Double,
                                        _ ax: Double, _ ay: Double,
                                        _ bx: Double, _ by: Double) -> Double {
        let dx = bx - ax, dy = by - ay
        let len2 = dx * dx + dy * dy
        if len2 == 0 { return hypot(px - ax, py - ay) }
        let t = max(0, min(1, ((px - ax) * dx + (py - ay) * dy) / len2))
        return hypot(px - (ax + t * dx), py - (ay + t * dy))
    }
}
