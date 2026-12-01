import Foundation

// MARK: - 跨平台 JSON 格式（schemaVersion = 1）
// 目錄結構：
//   Notebooks/<標題>-<短id>/
//     meta.json            NotebookMeta
//     page_01.json         PageModel（含全部 StrokeRecord）
//     page_01_audio.m4a    該頁錄音
//     background.pdf       （選用）PDF 底圖
// 所有座標以「頁面座標」(point，左上為原點) 儲存，與平台無關，Android/Windows 可直接讀。

struct NotebookMeta: Codable, Identifiable, Equatable {
    var schemaVersion: Int = 1
    var id: UUID
    var title: String
    var createdAt: Date
    var modifiedAt: Date
    var pageFiles: [String]
    var pdfFile: String?
}

struct PageBackground: Codable, Equatable {
    enum Kind: String, Codable { case blank, pdf }
    var kind: Kind
    var pdfFile: String?
    var pdfPageIndex: Int?
    static let blank = PageBackground(kind: .blank, pdfFile: nil, pdfPageIndex: nil)
}

/// 每頁最多一段錄音。時間一律用 epoch 秒（Double），避免 ISO8601 丟失毫秒。
struct AudioTrack: Codable, Equatable {
    var fileName: String
    var startedAtEpoch: Double   // T0：錄音開始的牆上時間
    var duration: Double
}

struct StrokePoint: Codable, Equatable {
    var x: Double
    var y: Double
    var t: Double        // 相對該筆畫起點的秒數
    var force: Double
    var azimuth: Double
    var altitude: Double
    var w: Double        // 筆觸寬
    var h: Double        // 筆觸高
    var o: Double        // 不透明度
}

enum ToolKind: String, Codable { case pen, pencil, marker }

struct StrokeRecord: Codable, Equatable, Identifiable {
    var id: String               // 由起始時間 + 首點座標決定，重存不變
    var tool: ToolKind
    var colorHex: String         // #RRGGBBAA
    var startTime: Double        // 筆畫起點牆上時間 (epoch 秒)
    var audioTimestamp: Double?  // 相對錄音 T0 的秒數；沒錄音時為 nil
    var points: [StrokePoint]

    var minY: Double { points.map(\.y).min() ?? 0 }
    var maxY: Double { points.map(\.y).max() ?? 0 }
    var midY: Double { (minY + maxY) / 2 }
}

struct PageModel: Codable, Identifiable, Equatable {
    var schemaVersion: Int = 1
    var id: UUID
    var width: Double
    var height: Double
    var background: PageBackground
    var audio: AudioTrack?
    var strokes: [StrokeRecord]

    static let defaultWidth = 834.0
    static let defaultHeight = 1179.0

    static func blank(width: Double = PageModel.defaultWidth, height: Double = PageModel.defaultHeight) -> PageModel {
        PageModel(id: UUID(), width: width, height: height, background: .blank, audio: nil, strokes: [])
    }
}
