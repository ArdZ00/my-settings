import Foundation

/// LibreOffice'i (soffice) başsız çalıştırır.
///
/// Her çağrı kendi boş kullanıcı profilini kullanır: kullanıcının açık LibreOffice
/// belgelerine, ayarlarına ya da kurtarma dosyalarına dokunulmaz. Makrolar kapalıdır
/// ve belgelerdeki bağlantılı (uzak) içerikler güncellenmez.
public enum OfficeRunner {
    public static var isAvailable: Bool { ToolLocator.find("soffice") != nil }

    /// `input` dosyasını `target` biçimine çevirir ve sonucu `folder` içine yazar.
    /// - Parameters:
    ///   - target: LibreOffice'in `--convert-to` değeri, ör. "pdf", "docx", "xlsx",
    ///     ya da süzgeçli biçim "csv:Text - txt - csv (StarCalc):44,34,76".
    ///   - importFilter: Okuma süzgeci (ör. "writer_pdf_import"); boşsa LibreOffice seçer.
    /// - Returns: Oluşan dosya.
    public static func convert(_ input: URL, to target: String, importFilter: String? = nil,
                               in folder: URL, cancel: CancellationFlag = CancellationFlag()) throws -> URL {
        let soffice = try ToolLocator.require("soffice")
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let profile = try OutputNaming.scratchFolder()
        defer { try? fm.removeItem(at: profile) }
        try writeLockedDownProfile(in: profile)

        // LibreOffice girdi adını kullanır; aynı klasörde ad çakışmasın diye girdi
        // sade bir adla geçici klasöre bağlanır (kopyalanmaz).
        let inbox = profile.appendingPathComponent("input", isDirectory: true)
        try fm.createDirectory(at: inbox, withIntermediateDirectories: true)
        let linked = inbox.appendingPathComponent("document").appendingPathExtension(input.pathExtension.lowercased())
        try fm.createSymbolicLink(at: linked, withDestinationURL: input)

        var arguments = ["-env:UserInstallation=\(profile.appendingPathComponent("user").absoluteString)",
                         "--headless", "--invisible", "--nologo", "--nodefault", "--nolockcheck",
                         "--norestore", "--nofirststartwizard"]
        if let importFilter { arguments.append("--infilter=\(importFilter)") }
        arguments += ["--convert-to", target, "--outdir", folder.path, linked.path]

        let result = try ToolProcess.run(soffice, arguments, workingDirectory: profile,
                                         environment: ["HOME": profile.path, "SAL_USE_VCLPLUGIN": "svp"],
                                         cancel: cancel)
        let ext = String(target.split(separator: ":").first ?? "")
        let produced = folder.appendingPathComponent("document").appendingPathExtension(ext)
        guard fm.fileExists(atPath: produced.path) else {
            // soffice, dönüştüremediği belgede de çoğu zaman 0 koduyla çıkar.
            let detail = String(decoding: result.standardError, as: UTF8.self)
                .split(separator: "\n").last.map(String.init) ?? ""
            throw ConversionError.failed("LibreOffice \(input.lastPathComponent) dosyasını \(ext.uppercased()) biçimine çeviremedi."
                                         + (detail.isEmpty ? "" : " (\(detail))"))
        }
        return produced
    }

    /// Makroları ve uzak içerik güncellemesini kapatan ayar dosyası.
    static func writeLockedDownProfile(in profile: URL) throws {
        let user = profile.appendingPathComponent("user", isDirectory: true)
        try FileManager.default.createDirectory(at: user, withIntermediateDirectories: true)
        func item(_ path: String, _ name: String, _ value: String) -> String {
            #"<item oor:path="\#(path)"><prop oor:name="\#(name)" oor:op="fuse"><value>\#(value)</value></prop></item>"#
        }
        let items = [
            item("/org.openoffice.Office.Common/Security/Scripting", "MacroSecurityLevel", "3"),
            item("/org.openoffice.Office.Common/Security/Scripting", "DisableMacrosExecution", "true"),
            item("/org.openoffice.Office.Common/Misc", "UseLocking", "false"),
            item("/org.openoffice.Office.Common/Misc", "ShowTipOfTheDay", "false"),
            // 3 = bağlantılar hiçbir zaman güncellenmez (uzak kaynaklara bağlanılmaz).
            item("/org.openoffice.Office.Writer/Content/Update", "Link", "3"),
            item("/org.openoffice.Office.Calc/Content/Update", "Link", "3"),
            item("/org.openoffice.Office.Common/Save/Document", "CreateBackup", "false"),
        ]
        let xml = #"<?xml version="1.0" encoding="UTF-8"?>"# + "\n"
            + #"<oor:items xmlns:oor="http://openoffice.org/2001/registry" xmlns:xs="http://www.w3.org/2001/XMLSchema" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">"#
            + items.joined() + "</oor:items>\n"
        try Data(xml.utf8).write(to: user.appendingPathComponent("registrymodifications.xcu"))
    }
}
