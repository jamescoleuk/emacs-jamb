// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Jamb",
    platforms: [.macOS("26.0")],
    products: [
        .library(name: "Jamb", type: .dynamic, targets: ["Jamb"])
    ],
    targets: [
        // Emacs's own header, copied from the installed Emacs 31.1.
        .target(name: "CEmacsModule"),
        .target(name: "Jamb", dependencies: ["CEmacsModule"]),
    ],
    swiftLanguageModes: [.v5]
)
