import Foundation

/// My Settings eklemesi: HTMLPDFRenderer'ı modül dışına açar (Markdown → PDF için).
/// Uzak kaynaklar engellenir; yalnızca HTML dosyasının klasöründeki dosyalar okunur.
public enum HTMLPDFExport {
    public static func render(_ input: URL, to output: URL, token: CancellationToken) throws {
        try HTMLPDFRenderer.render(input, to: output, token: token)
    }
}
