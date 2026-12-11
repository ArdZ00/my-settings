// swift-tools-version:6.0
import PackageDescription
import Foundation

// PDFium dinamik kütüphanesi: derlemede Vendor/PDFium/lib, uygulamada Contents/Frameworks.
let pdfiumLib = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .appendingPathComponent("Vendor/PDFium/lib").path
let pdfiumLinker: [LinkerSetting] = [
    .unsafeFlags(["-L", pdfiumLib,
                  "-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks",
                  "-Xlinker", "-rpath", "-Xlinker", pdfiumLib]),
]

let package = Package(
    name: "MySettings",
    platforms: [.macOS(.v14)],
    targets: [
        // Dönüştürme altyapısı: harici araç çalıştırma, bileşen indirme, görsel/ses/video/arşiv/belge işleri.
        .target(name: "ConversionKit", path: "Sources/ConversionKit"),
        // PDFium (BSD-3/Apache-2.0): gerçek PDF içerik düzenleme, karartma, OCR katmanı.
        .systemLibrary(name: "CPDFium", path: "Vendor/PDFium"),
        // Arayüzsüz, test edilebilir iş mantığı (dosya araçları, PDF, OCR …).
        .target(
            name: "MySettingsKit",
            dependencies: ["ConversionKit", "CPDFium"],
            path: "Sources/MySettingsKit",
            linkerSettings: pdfiumLinker
        ),
        .executableTarget(
            name: "MySettings",
            dependencies: ["ConversionKit", "MySettingsKit"],
            path: "Sources/MySettings"
        ),
        .testTarget(
            name: "MySettingsKitTests",
            dependencies: ["ConversionKit", "MySettingsKit"],
            path: "Tests/MySettingsKitTests"
        ),
    ],
    swiftLanguageModes: [.v5]
)
