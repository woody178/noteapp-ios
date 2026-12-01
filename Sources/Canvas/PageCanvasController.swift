import UIKit
import PencilKit
import PDFKit

/// 雙圖層頁面：
///   背景層  backgroundView（PDF 轉成圖片 / 白紙）
///   前景層  canvas（PKCanvasView，向量筆跡；系統自帶低延遲繪圖，橡皮擦與工具列由 PKToolPicker 提供）
/// 回放時多一層 ghostCanvas（半透明顯示「還沒寫到」的筆畫）。
/// 外層 UIScrollView 負責捲動/雙指縮放；手指只拿來捲動與點擊跳轉，筆畫只接受 Apple Pencil。
final class PageCanvasController: UIViewController, PKCanvasViewDelegate, UIScrollViewDelegate {

    private let scrollView = UIScrollView()
    private let container = UIView()
    private let backgroundView = UIImageView()
    private let ghostCanvas = PKCanvasView()
    let canvas = PKCanvasView()
    private let toolPicker = PKToolPicker()

    private(set) var pageSize = CGSize(width: PageModel.defaultWidth, height: PageModel.defaultHeight)
    var onDrawingChanged: ((PKDrawing) -> Void)?
    var onSeekRequest: ((Double) -> Void)?

    private var applyingProgrammatically = false
    private var syncIndex = AudioSyncIndex(strokes: [])
    private var lastFitWidth: CGFloat = 0

    // 回放狀態
    private var playbackActive = false
    private var editingSnapshot = PKDrawing()
    private var untimed: [PKStroke] = []
    private var timed: [(ts: Double, stroke: PKStroke)] = []
    private var lastVisible = -1

    // MARK: lifecycle
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(white: 0.93, alpha: 1)

        scrollView.frame = view.bounds
        scrollView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        scrollView.delegate = self
        scrollView.bouncesZoom = true
        view.addSubview(scrollView)

        container.backgroundColor = .white
        scrollView.addSubview(container)

        backgroundView.contentMode = .scaleToFill
        container.addSubview(backgroundView)

        for c in [ghostCanvas, canvas] {
            c.backgroundColor = .clear
            c.isOpaque = false
            c.overrideUserInterfaceStyle = .light
            c.isScrollEnabled = false
            container.addSubview(c)
        }
        ghostCanvas.isUserInteractionEnabled = false
        ghostCanvas.alpha = 0.25
        ghostCanvas.isHidden = true

        canvas.drawingPolicy = .pencilOnly
        canvas.delegate = self

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        tap.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        container.addGestureRecognizer(tap)

        layoutPage()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        toolPicker.addObserver(canvas)
        toolPicker.setVisible(true, forFirstResponder: canvas)
        canvas.becomeFirstResponder()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let w = scrollView.bounds.width
        if w > 0, abs(w - lastFitWidth) > 0.5 {
            lastFitWidth = w
            applyFit()
        }
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { container }

    private func layoutPage() {
        scrollView.zoomScale = 1
        let frame = CGRect(origin: .zero, size: pageSize)
        [container, backgroundView, ghostCanvas, canvas].forEach { $0.frame = frame }
        scrollView.contentSize = pageSize
        applyFit()
    }

    private func applyFit() {
        let fit = scrollView.bounds.width / pageSize.width
        guard fit.isFinite, fit > 0 else { return }
        scrollView.minimumZoomScale = fit
        scrollView.maximumZoomScale = fit * 4
        scrollView.zoomScale = fit
        scrollView.contentOffset = .zero
    }

    // MARK: 載入頁面
    func loadPage(_ page: PageModel, pdfURL: URL?) {
        loadViewIfNeeded()
        playbackActive = false
        ghostCanvas.isHidden = true
        ghostCanvas.drawing = PKDrawing()
        canvas.isUserInteractionEnabled = true

        pageSize = CGSize(width: page.width, height: page.height)
        layoutPage()

        backgroundView.image = nil
        if page.background.kind == .pdf, let url = pdfURL, let idx = page.background.pdfPageIndex {
            backgroundView.image = Self.renderPDFPage(url: url, pageIndex: idx, targetWidth: pageSize.width * 2)
        }

        setSyncRecords(page.strokes)
        applyingProgrammatically = true
        canvas.drawing = PKDrawing(strokes: page.strokes.compactMap(PencilKitBridge.stroke(from:)))
        applyingProgrammatically = false
    }

    static func renderPDFPage(url: URL, pageIndex: Int, targetWidth: CGFloat) -> UIImage? {
        guard let doc = PDFDocument(url: url), let page = doc.page(at: pageIndex) else { return nil }
        let box = page.bounds(for: .mediaBox)
        var w = box.width, h = box.height
        if page.rotation % 180 != 0 { swap(&w, &h) }
        let scale = targetWidth / w
        return page.thumbnail(of: CGSize(width: w * scale, height: h * scale), for: .mediaBox)
    }

    /// 供「點擊跳轉」命中測試使用，每次筆畫變動後由外部更新
    func setSyncRecords(_ records: [StrokeRecord]) {
        syncIndex = AudioSyncIndex(strokes: records)
    }

    // MARK: PKCanvasViewDelegate
    func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
        guard !applyingProgrammatically else { return }
        onDrawingChanged?(canvasView.drawing)
    }

    // MARK: 點擊筆跡 → 跳轉音訊
    @objc private func handleTap(_ g: UITapGestureRecognizer) {
        let p = g.location(in: container)    // 已是頁面座標（不受縮放影響）
        if let t = syncIndex.seekTime(near: Double(p.x), y: Double(p.y), threshold: 30) {
            onSeekRequest?(t)
        }
    }

    // MARK: 回放（依時間逐步顯示筆跡，未寫到的以半透明顯示）
    func enterPlayback(records: [StrokeRecord]) {
        if !playbackActive { editingSnapshot = canvas.drawing }
        playbackActive = true
        var t: [(ts: Double, stroke: PKStroke)] = []
        var u: [PKStroke] = []
        for r in records {
            guard let s = PencilKitBridge.stroke(from: r) else { continue }
            if let ts = r.audioTimestamp { t.append((ts, s)) } else { u.append(s) }
        }
        t.sort { $0.ts < $1.ts }
        timed = t
        untimed = u
        lastVisible = -1
        canvas.isUserInteractionEnabled = false
        ghostCanvas.isHidden = false
    }

    func updatePlayback(time: Double) {
        guard playbackActive else { return }
        var lo = 0, hi = timed.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if timed[mid].ts <= time { lo = mid + 1 } else { hi = mid }
        }
        guard lo != lastVisible else { return }   // 沒有新筆畫浮現就不重畫
        lastVisible = lo
        applyingProgrammatically = true
        canvas.drawing = PKDrawing(strokes: untimed + timed[..<lo].map { $0.stroke })
        ghostCanvas.drawing = PKDrawing(strokes: timed[lo...].map { $0.stroke })
        applyingProgrammatically = false
    }

    func exitPlayback() {
        guard playbackActive else { return }
        playbackActive = false
        applyingProgrammatically = true
        canvas.drawing = editingSnapshot
        ghostCanvas.drawing = PKDrawing()
        applyingProgrammatically = false
        ghostCanvas.isHidden = true
        canvas.isUserInteractionEnabled = true
    }
}
