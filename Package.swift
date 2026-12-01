// swift-tools-version:5.9
// 僅用來在 CI（macOS）跑 Core 邏輯單元測試；App 本體由 XcodeGen 產生的專案編譯。
import PackageDescription

let package = Package(
    name: "NoteCore",
    platforms: [.macOS(.v13), .iOS(.v16)],
    products: [.library(name: "NoteCore", targets: ["NoteCore"])],
    targets: [
        .target(name: "NoteCore", path: "Sources/Core"),
        .testTarget(name: "NoteCoreTests", dependencies: ["NoteCore"], path: "Tests/NoteCoreTests")
    ]
)
