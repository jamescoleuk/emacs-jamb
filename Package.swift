// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "EmacsWidgets",
    platforms: [.macOS("26.0")],
    products: [
        .library(name: "EmacsWidgets", type: .dynamic, targets: ["EmacsWidgets"])
    ],
    targets: [
        // Emacs's own header, copied from the installed Emacs 31.1.
        .target(name: "CEmacsModule"),
        .target(name: "EmacsWidgets", dependencies: ["CEmacsModule"]),
    ],
    swiftLanguageModes: [.v5]
)
