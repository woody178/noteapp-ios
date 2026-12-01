import SwiftUI
import UniformTypeIdentifiers

struct CanvasHost: UIViewControllerRepresentable {
    let model: EditorModel
    func makeUIViewController(context: Context) -> PageCanvasController {
        let vc = PageCanvasController()
        model.attach(vc)
        return vc
    }
    func updateUIViewController(_ uiViewController: PageCanvasController, context: Context) {}
}

struct EditorView: View {
    @StateObject private var model: EditorModel
    @State private var showImporter = false

    init(folder: URL) { _model = StateObject(wrappedValue: EditorModel(folder: folder)) }

    var body: some View {
        VStack(spacing: 0) {
            CanvasHost(model: model)
            Divider()
            ControlBar(model: model, audio: model.audio)
        }
        .navigationTitle(model.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                Button { showImporter = true } label: { Image(systemName: "doc.badge.plus") }
                Button { model.addPage() } label: { Image(systemName: "plus.square.on.square") }
            }
        }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.pdf]) { result in
            if case .success(let url) = result { model.importPDF(from: url) }
        }
        .alert("提示", isPresented: Binding(get: { model.errorMessage != nil },
                                          set: { if !$0 { model.errorMessage = nil } })) {
            Button("好") { model.errorMessage = nil }
        } message: { Text(model.errorMessage ?? "") }
        .onDisappear { model.flushSave(); model.exitPlaybackView() }
    }
}

private struct ControlBar: View {
    let model: EditorModel
    @ObservedObject var audio: AudioNoteEngine

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 18) {
                Button { model.goToPage(model.pageIndex - 1) } label: { Image(systemName: "chevron.left") }
                    .disabled(model.pageIndex == 0)
                Text("第 \(model.pageIndex + 1) / \(model.pageCount) 頁").monospacedDigit()
                Button { model.goToPage(model.pageIndex + 1) } label: { Image(systemName: "chevron.right") }
                    .disabled(model.pageIndex >= model.pageCount - 1)

                Spacer()

                Button { model.toggleRecord() } label: {
                    Label(audio.isRecording ? "停止錄音" : "錄音",
                          systemImage: audio.isRecording ? "stop.circle.fill" : "record.circle")
                        .foregroundColor(.red)
                }
                Button { model.togglePlay() } label: {
                    Image(systemName: audio.isPlaying ? "pause.fill" : "play.fill")
                }
                .disabled(!model.hasAudio || audio.isRecording)

                if model.isPlaybackView {
                    Button("結束回放") { model.exitPlaybackView() }
                }
                if model.hasAudio && !audio.isRecording {
                    Button(role: .destructive) { model.deleteAudio() } label: { Image(systemName: "trash") }
                }
            }
            if model.hasAudio {
                HStack {
                    Text(Self.fmt(audio.currentTime)).monospacedDigit().font(.caption)
                    Slider(value: Binding(get: { audio.currentTime }, set: { model.scrub(to: $0) }),
                           in: 0...max(audio.duration, 0.1))
                    Text(Self.fmt(audio.duration)).monospacedDigit().font(.caption)
                }
            }
            if audio.isRecording {
                Text("錄音中…此刻寫下的每一筆都會綁定時間").font(.caption).foregroundColor(.red)
            } else if model.hasAudio {
                Text("手指點一下筆跡，即可從當時的錄音開始播放").font(.caption).foregroundColor(.secondary)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(Color(.systemBackground))
    }

    private static func fmt(_ t: Double) -> String {
        let s = Int(t)
        return String(format: "%02d:%02d", s / 60, s % 60)
    }
}
