import Foundation
import Combine
import PencilKit
import PDFKit

@MainActor
final class EditorModel: ObservableObject {
    let folder: URL
    let audio = AudioNoteEngine()
    private let store = NotebookStore()
    private weak var controller: PageCanvasController?
    private var bag = Set<AnyCancellable>()
    private var saveTask: Task<Void, Never>?

    @Published private(set) var meta: NotebookMeta
    @Published private(set) var pageIndex = 0
    @Published private(set) var page: PageModel
    @Published private(set) var isPlaybackView = false
    @Published var errorMessage: String?

    var title: String { meta.title }
    var pageCount: Int { meta.pageFiles.count }
    var hasAudio: Bool { page.audio != nil }

    private var pageFile: String { meta.pageFiles[pageIndex] }
    private var audioFileName: String { pageFile.replacingOccurrences(of: ".json", with: "_audio.m4a") }
    private var audioURL: URL { folder.appendingPathComponent(audioFileName) }
    private var pdfURL: URL? { meta.pdfFile.map { folder.appendingPathComponent($0) } }

    init(folder: URL) {
        self.folder = folder
        let store = NotebookStore()
        let m = (try? store.loadMeta(folder: folder))
            ?? NotebookMeta(id: UUID(), title: "（讀取失敗）", createdAt: Date(), modifiedAt: Date(),
                            pageFiles: ["page_01.json"], pdfFile: nil)
        self.meta = m
        self.page = (try? store.loadPage(file: m.pageFiles[0], folder: folder)) ?? .blank()

        audio.$currentTime
            .sink { [weak self] t in
                guard let self, self.isPlaybackView else { return }
                self.controller?.updatePlayback(time: t)
            }
            .store(in: &bag)
        audio.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &bag)
    }

    // MARK: 與畫布連接
    func attach(_ vc: PageCanvasController) {
        controller = vc
        vc.onDrawingChanged = { [weak self] d in self?.drawingChanged(d) }
        vc.onSeekRequest = { [weak self] t in self?.seekFromTap(t) }
        showCurrentPage()
    }

    private func showCurrentPage() {
        isPlaybackView = false
        controller?.loadPage(page, pdfURL: pdfURL)
        if let a = page.audio, FileManager.default.fileExists(atPath: folder.appendingPathComponent(a.fileName).path) {
            audio.load(url: folder.appendingPathComponent(a.fileName))
        } else {
            audio.unload()
        }
    }

    // MARK: 筆畫變動 → 重新產生紀錄（含時間戳）→ 延遲存檔
    private func drawingChanged(_ drawing: PKDrawing) {
        if audio.isRecording { page.audio?.duration = audio.recordingElapsed }
        page.strokes = PencilKitBridge.records(from: drawing, audio: page.audio, previous: page.strokes)
        controller?.setSyncRecords(page.strokes)
        scheduleSave()
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 800_000_000)
            if !Task.isCancelled { self?.flushSave() }
        }
    }

    func flushSave() {
        saveTask?.cancel()
        do {
            try store.savePage(page, file: pageFile, folder: folder)
            try store.saveMeta(meta, folder: folder)
        } catch { errorMessage = "存檔失敗：\(error.localizedDescription)" }
    }

    // MARK: 錄音
    func toggleRecord() {
        Task {
            if audio.isRecording {
                let d = audio.stopRecording()
                page.audio?.duration = d
                flushSave()
                audio.load(url: audioURL)
            } else {
                guard page.audio == nil else {
                    errorMessage = "這一頁已有錄音（每頁一段）。請先刪除錄音再重錄。"
                    return
                }
                exitPlaybackView()
                do {
                    let t0 = try await audio.startRecording(to: audioURL)
                    page.audio = AudioTrack(fileName: audioFileName, startedAtEpoch: t0, duration: 0)
                    flushSave()
                } catch { errorMessage = error.localizedDescription }
            }
        }
    }

    func deleteAudio() {
        guard !audio.isRecording, let a = page.audio else { return }
        exitPlaybackView()
        audio.unload()
        try? FileManager.default.removeItem(at: folder.appendingPathComponent(a.fileName))
        page.audio = nil
        for i in page.strokes.indices { page.strokes[i].audioTimestamp = nil }
        controller?.setSyncRecords(page.strokes)
        flushSave()
    }

    // MARK: 回放 / 跳轉
    func togglePlay() {
        guard hasAudio, !audio.isRecording else { return }
        if audio.isPlaying { audio.pause() }
        else { enterPlaybackView(); audio.play() }
    }

    func scrub(to t: Double) {
        guard hasAudio, !audio.isRecording else { return }
        audio.seek(to: t)
        if !isPlaybackView { enterPlaybackView() }
        controller?.updatePlayback(time: t)
    }

    private func seekFromTap(_ t: Double) {
        guard hasAudio, !audio.isRecording else { return }
        enterPlaybackView()
        audio.seek(to: max(0, t - 0.3))      // 提前 0.3 秒，聽得到開頭
        audio.play()
    }

    private func enterPlaybackView() {
        isPlaybackView = true
        controller?.enterPlayback(records: page.strokes)
        controller?.updatePlayback(time: audio.currentTime)
    }

    func exitPlaybackView() {
        guard isPlaybackView else { return }
        audio.pause()
        isPlaybackView = false
        controller?.exitPlayback()
    }

    // MARK: 換頁 / 新增頁
    func goToPage(_ i: Int) {
        guard i >= 0, i < meta.pageFiles.count, i != pageIndex, !audio.isRecording else { return }
        exitPlaybackView()
        flushSave()
        pageIndex = i
        page = (try? store.loadPage(file: pageFile, folder: folder)) ?? .blank()
        showCurrentPage()
    }

    func addPage() {
        guard !audio.isRecording else { return }
        exitPlaybackView()
        flushSave()
        let name = String(format: "page_%02d.json", meta.pageFiles.count + 1)
        meta.pageFiles.append(name)
        try? store.savePage(.blank(), file: name, folder: folder)
        pageIndex = meta.pageFiles.count - 1
        page = .blank()
        flushSave()
        showCurrentPage()
    }

    // MARK: 匯入 PDF（每本筆記一份 PDF，每個 PDF 頁面對應一頁筆記）
    func importPDF(from url: URL) {
        guard !audio.isRecording else { return }
        guard meta.pdfFile == nil else { errorMessage = "此筆記本已有 PDF 底圖"; return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let dest = folder.appendingPathComponent("background.pdf")
            try? FileManager.default.removeItem(at: dest)
            try FileManager.default.copyItem(at: url, to: dest)
            guard let doc = PDFDocument(url: dest), doc.pageCount > 0 else {
                try? FileManager.default.removeItem(at: dest)
                errorMessage = "無法讀取這份 PDF"
                return
            }
            exitPlaybackView()
            flushSave()
            // 只有一張空白頁時，直接用 PDF 頁面取代
            if meta.pageFiles.count == 1, page.strokes.isEmpty, page.audio == nil {
                try? FileManager.default.removeItem(at: folder.appendingPathComponent(meta.pageFiles[0]))
                meta.pageFiles = []
            }
            meta.pdfFile = "background.pdf"
            for i in 0..<doc.pageCount {
                guard let pg = doc.page(at: i) else { continue }
                let b = pg.bounds(for: .mediaBox)
                var w = Double(b.width), h = Double(b.height)
                if pg.rotation % 180 != 0 { swap(&w, &h) }
                let width = PageModel.defaultWidth
                var p = PageModel.blank(width: width, height: width * h / w)
                p.background = PageBackground(kind: .pdf, pdfFile: "background.pdf", pdfPageIndex: i)
                let name = String(format: "page_%02d.json", meta.pageFiles.count + 1)
                meta.pageFiles.append(name)
                try store.savePage(p, file: name, folder: folder)
            }
            try store.saveMeta(meta, folder: folder)
            pageIndex = 0
            page = (try? store.loadPage(file: pageFile, folder: folder)) ?? .blank()
            showCurrentPage()
        } catch { errorMessage = "匯入失敗：\(error.localizedDescription)" }
    }
}
