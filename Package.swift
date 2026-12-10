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
        // Nashi'nin dönüştürme motoru (MIT, github.com/orkunisitmak/nashi-app @2afe544).
        // Lisansı Vendor/NashiCore/LICENSE içinde. Değişiklik: ek araçlar My Settings'in kendi
        // klasörüne (~/Library/Application Support/My Settings/Tools) kurulur; yt-dlp/deno indirilmez.
        .target(
            name: "NashiCore",
            path: "Vendor/NashiCore",
            exclude: ["LICENSE"],
            resources: [.copy("Resources")]
        ),
        // PDFium (BSD-3/Apache-2.0): gerçek PDF içerik düzenleme, karartma, OCR katmanı.
        .systemLibrary(name: "CPDFium", path: "Vendor/PDFium"),
        // Arayüzsüz, test edilebilir iş mantığı (dosya araçları, PDF, OCR …).
        .target(
            name: "MySettingsKit",
            dependencies: ["NashiCore", "CPDFium"],
            path: "Sources/MySettingsKit",
            linkerSettings: pdfiumLinker
        ),
        .executableTarget(
            name: "MySettings",
            dependencies: ["NashiCore", "MySettingsKit"],
            path: "Sources/MySettings"
        ),
        .testTarget(
            name: "MySettingsKitTests",
            dependencies: ["MySettingsKit", "NashiCore"],
            path: "Tests/MySettingsKitTests"
        ),
    ],
    swiftLanguageModes: [.v5]
)
