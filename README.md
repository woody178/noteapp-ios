# NoteApp（iPadOS 第一階段）

PencilKit 手寫 + 錄音/筆跡時間軸同步 + WebDAV 增量同步。

## 目錄
- Sources/Core/      跨平台共用邏輯（資料模型、JSON 格式、同步引擎、WebDAV）— 不依賴 UIKit，可單元測試
- Sources/Canvas/    PencilKit 雙圖層畫布（背景 PDF + 前景 PKCanvasView）、PKStroke↔JSON 轉換
- Sources/Audio/     錄音/播放/Seek 引擎
- Sources/UI/        SwiftUI 介面（筆記庫、編輯頁、同步設定）
- Tests/             Core 邏輯測試（CI 的 swift test 會跑）
- project.yml        XcodeGen 設定（CI 上自動產生 .xcodeproj）
- .github/workflows/build-ipa.yml   GitHub Actions：測試 → 編譯 → 產出未簽名 .ipa

## 取得 .ipa
1. 把整個資料夾推到 GitHub repo。
2. Actions 分頁 → Build unsigned IPA → 跑完後下載 Artifact「NoteApp-unsigned-ipa」。
3. 解壓得到 NoteApp.ipa，用 SideStore / LiveContainer 安裝。

## 時間軸原理
筆畫起點時間用 PencilKit 內建的 path.creationDate；audioTimestamp = creationDate − 錄音 T0。
不依賴 delegate 回呼時機，所以存檔延遲不影響精度。已有時間戳的筆畫以 id 沿用，不重算。
點擊跳轉：命中最近筆畫 → 往前回溯「同一行」（間隔 ≤ 2 秒、垂直中心差 ≤ 40pt）→ 跳到該行最早時間戳。
這是啟發式規則，不是真正的文字行辨識。

## 同步規則（SyncEngine）
本機 / 遠端 / 上次同步狀態 三方比對（.sync_state.json）：只傳有變的檔案；刪除雙向傳播；
兩邊都改 → 本機舊版改名 *.conflict-時間.* 保留，遠端版本下載覆蓋，衝突副本下次同步會上傳。

## 後續階段銜接
Android（Kotlin + Compose）：
- 直接讀寫同一套 JSON（schemaVersion=1）；座標是頁面座標 (point)，筆畫點含 t/force/azimuth/altitude。
- 手寫：MotionEvent + androidx.input.motionprediction（低延遲）+ Canvas/Path 自繪，或 androidx.ink（Jetpack Ink）。
- 錄音：MediaRecorder(AAC .m4a)，T0 = System.currentTimeMillis()/1000.0 − 已錄秒數；筆畫 startTime 取 ACTION_DOWN 的牆上時間。
- 同步：把 SyncPlanner.decide 與 SyncEngine 的流程照搬成 Kotlin（OkHttp 實作 PROPFIND/PUT/GET/MKCOL/DELETE）。
Windows（C# / WinUI 3）：
- InkCanvas + InkStroke（InkStrokeBuilder 可由 JSON 點重建）；錄音用 MediaCapture；同步用 HttpClient。
macOS：Sources/Core 與 PencilKit 相關程式幾乎可重用（PencilKit 在 macOS 可用，需改 UIKit 部分為 AppKit）。

## 尚未完成 / 已知限制
- Google Drive / Dropbox / Box：只有 StorageAdapter 協議，尚未實作。
- 每頁一段錄音；同一頁要重錄需先刪除。
- 每本筆記最多一份 PDF 底圖；頁面不能重新排序/刪除。
- 部分橡皮擦造成的筆畫分裂是否保留原 creationDate 未實測。
- 側載環境若不給 Keychain，密碼會退回存 UserDefaults（明文）。
