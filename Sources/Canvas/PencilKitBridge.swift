import UIKit
import PencilKit

/// PKStroke ↔ StrokeRecord 轉換。JSON 是唯一真相來源，PKDrawing 只是 iPad 上的顯示/輸入載體。
enum PencilKitBridge {

    /// 由目前畫布內容產生筆畫紀錄。
    /// audioTimestamp = 筆畫起點時間（PencilKit 內建的 path.creationDate）− 錄音 T0，
    /// 所以時間戳是「事後由筆畫自帶的時間」算出，不依賴 delegate 回呼時機。
    /// 已有時間戳的舊筆畫（以 id 比對）沿用舊值，不重算。
    static func records(from drawing: PKDrawing, audio: AudioTrack?, previous: [StrokeRecord]) -> [StrokeRecord] {
        let old = Dictionary(previous.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var out: [StrokeRecord] = []
        for stroke in drawing.strokes {
            var pts: [StrokePoint] = []
            for p in stroke.path {
                let loc = p.location.applying(stroke.transform)
                pts.append(StrokePoint(x: Double(loc.x), y: Double(loc.y), t: p.timeOffset,
                                       force: Double(p.force), azimuth: Double(p.azimuth),
                                       altitude: Double(p.altitude),
                                       w: Double(p.size.width), h: Double(p.size.height),
                                       o: Double(p.opacity)))
            }
            guard let first = pts.first else { continue }
            let start = stroke.path.creationDate.timeIntervalSince1970
            let id = "\(Int(start * 1000))-\(Int(first.x))-\(Int(first.y))"
            let ts = old[id]?.audioTimestamp ?? audioTimestamp(strokeStart: start, audio: audio)
            out.append(StrokeRecord(id: id, tool: toolKind(stroke.ink.inkType),
                                    colorHex: hex(stroke.ink.color), startTime: start,
                                    audioTimestamp: ts, points: pts))
        }
        return out
    }

    static func audioTimestamp(strokeStart: Double, audio: AudioTrack?) -> Double? {
        guard let a = audio else { return nil }
        let rel = strokeStart - a.startedAtEpoch
        guard rel >= -0.25, rel <= a.duration + 0.5 else { return nil }
        return max(0, rel)
    }

    static func stroke(from r: StrokeRecord) -> PKStroke? {
        guard !r.points.isEmpty else { return nil }
        let cps = r.points.map {
            PKStrokePoint(location: CGPoint(x: $0.x, y: $0.y), timeOffset: $0.t,
                          size: CGSize(width: $0.w, height: $0.h), opacity: CGFloat($0.o),
                          force: CGFloat($0.force), azimuth: CGFloat($0.azimuth),
                          altitude: CGFloat($0.altitude))
        }
        let path = PKStrokePath(controlPoints: cps, creationDate: Date(timeIntervalSince1970: r.startTime))
        return PKStroke(ink: PKInk(inkType(r.tool), color: color(hex: r.colorHex)), path: path)
    }

    // MARK: helpers
    private static func toolKind(_ t: PKInk.InkType) -> ToolKind {
        switch t {
        case .pencil: return .pencil
        case .marker: return .marker
        default: return .pen
        }
    }

    private static func inkType(_ k: ToolKind) -> PKInk.InkType {
        switch k {
        case .pen: return .pen
        case .pencil: return .pencil
        case .marker: return .marker
        }
    }

    static func hex(_ c: UIColor) -> String {
        // PencilKit 的黑色會隨深色模式變化；一律以淺色模式解析，頁面本來就是白底
        let rc = c.resolvedColor(with: UITraitCollection(userInterfaceStyle: .light))
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        rc.getRed(&r, green: &g, blue: &b, alpha: &a)
        return String(format: "#%02X%02X%02X%02X", Int(r * 255 + 0.5), Int(g * 255 + 0.5),
                      Int(b * 255 + 0.5), Int(a * 255 + 0.5))
    }

    static func color(hex: String) -> UIColor {
        var s = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        if s.count == 6 { s += "FF" }
        guard s.count == 8, let v = UInt32(s, radix: 16) else { return .black }
        return UIColor(red: CGFloat((v >> 24) & 0xFF) / 255, green: CGFloat((v >> 16) & 0xFF) / 255,
                       blue: CGFloat((v >> 8) & 0xFF) / 255, alpha: CGFloat(v & 0xFF) / 255)
    }
}
