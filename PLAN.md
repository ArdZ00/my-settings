# My Settings – Geliştirme Planı

## 1. Mevcut durum (analiz, Phase 0)

| Parça | Dosya | Not |
|---|---|---|
| Uygulama girişi, menü çubuğu, AppDelegate | `MySettingsApp.swift` | SwiftUI `MenuBarExtra` + `Settings`; `LSUIElement` (Dock yok) |
| Ayarlar (UserDefaults) | `AppSettings.swift` | Tek `ObservableObject`, her ayar bir `@Published` |
| Kaydırma | `ScrollEngine.swift` | `CGEventTap`, Erişilebilirlik izni gerekir |
| Çarklar | `ConverterWheel.swift`, `WheelLabel`, `WheelSound`; Kit'te `WheelRing`, `DragStartDetector` | 40 Hz yoklama, izin gerektirmez |
| İş yürütücü | `Converter.swift` | Tek iş, iptal, ilerleme, hata uyarısı |
| Dönüştürme motoru | `Sources/ConversionKit` + Kit'te `Conversion/` (`ConversionCatalog`, `DocumentConversion`, `PagesFile`, `EPUBFile`, `PDFPageTools`, `FileTool`) | ffmpeg/LibreOffice uygulama içinden indirilir: `~/Library/Application Support/My Settings/Tools` |
| Ek kaynaklar | `Resources/` | ExifTool (meta veri), Pages köprüsü (`Resources/Pages`), cupertino-files (`Resources/ThirdParty`) |

**Bağımlılıklar:** Yalnızca Apple çerçeveleri + PDFium. Harici Swift paketi yok.
**İmza:** Ad-hoc → her derlemede Erişilebilirlik izni sıfırlanır.

## 2. Mimari kararlar

- **`MySettingsKit` (yeni kütüphane hedefi):** Arayüzsüz, test edilebilir iş mantığı (yeniden adlandırma planı, sıkıştırma, boyutlandırma, dosya bilgisi …). Her modül kendi dosyasında.
- **`MySettingsKitTests`:** Gerçek dosyalarla birim testleri (`swift test`).
- **Uygulama hedefi:** `Core/` (giriş, ayarlar, iş yürütücü, pencere yöneticisi), `Scroll/`, `Wheels/`, `Modules/<Modül>/` (her araç penceresi).
- **Akıllı çark:** Araçlar çarkı sabit liste yerine `WheelToolRegistry`'den beslenir; her araç "hangi dosyalara uygun" kuralını kendisi bildirir. Yeni araç = kayıt defterine bir giriş.
- **Pencereler:** Menü çubuğu uygulamasında SwiftUI pencereleri `ToolWindows` üzerinden `NSWindow` + `NSHostingView` ile açılır; aynı araç ikinci kez açılırsa mevcut pencere öne gelir.
- **Dosya güvenliği:** Tüm araçlar yeni dosya üretir (orijinal korunur). Yerinde değişiklik yapan tek araç toplu yeniden adlandırmadır; önizleme + açık onay + geri alma ile.

## 3. Aşamalar

| Aşama | İçerik | Durum |
|---|---|---|
| Phase 1 | Toplu yeniden adlandırma, görsel sıkıştırma, toplu boyutlandırma, dosya bilgisi, akıllı çark altyapısı | Tamamlandı |
| Phase 2 | PDF Merkezi (sayfa yönetimi, metin düzenleme, redaksiyon, açıklamalar, güvenlik) | Tamamlandı — PDFium seçildi (kullanıcı kararı) |
| Phase 3 | OCR (Vision, Türkçe) ve metin araçları | Tamamlandı |
| Phase 4 | Clipboard Manager (⌥V) | Tamamlandı |
| Phase 5 | Hızlı Başlatıcı (⌥Space) |Yapılmayacak (kullanıcı kararı, 2026-12-10) |
| Phase 6 | Ekran görüntüsü + küçük sistem araçları |Yapılmayacak (kullanıcı kararı, 2026-12-10) |
| Phase 7 | Test, optimizasyon, hata düzeltme |Yapılmayacak (kullanıcı kararı, 2026-12-10) |

## 4. Riskler

- **PDF gerçek metin düzenleme:** Apple PDFKit yalnızca açıklama (annotation), sayfa işlemleri ve şifreleme yapar; içerik akışındaki metni düzenleyemez/silemez. Gerçek düzenleme ve kalıcı redaksiyon için ayrı bir motor gerekir (Phase 2'de karar):
  - **PDFium** (Google, BSD-3/Apache-2.0): metin nesnelerini okuma/silme/ekleme ve içeriği yeniden üretme (`FPDFPage_RemoveObject`, `FPDFPage_GenerateContent`). Hazır macOS arm64 ikili dosyaları var; C API → Swift köprüsü gerekir. Lisans sorunsuz.
  - **MuPDF** (AGPL-3.0): `pdf_redact_page` ile hazır, olgun kalıcı redaksiyon ve metin işlemleri. AGPL: uygulama dağıtılırsa kaynak kodun da açılması gerekir; kişisel kullanımda sorun yok.
  - **qpdf** (Apache-2.0): şifreleme/şifre kaldırma, sıkıştırma, yapısal işlemler; metin düzenlemez.
- **Global kısayollar (⌥V, ⌥Space):** ⌥Space bazı sistemlerde boşta; ⌥V Türkçe klavyede "√" karakterini yazar. Kısayollar özelleştirilebilir olmalı.
- **Pano geçmişi gizliliği:** `org.nspasteboard.ConcealedType` / `TransientType` işaretli öğeler (parola yöneticileri) kaydedilmemeli.
- **Ekran görüntüsü:** Ekran Kaydı izni gerekir (ScreenCaptureKit).
- **Ad-hoc imza:** İzinler her derlemede sıfırlanır; yerel bir imza sertifikası oluşturmak bunu çözer.


## Phase 2 notları (PDF Merkezi)

- Motor: PDFium chromium/8193 (bblanchon/pdfium-binaries, `Vendor/PDFium`, `CPDFium` sistem modülü). Uygulamada `Contents/Frameworks/libpdfium.dylib`.
- `MySettingsKit/PDF`: `PDFiumDocument` (kilitli tek giriş), `PDFContentEditor` (metin nesneleri, düzenleme, ekleme, görsel, gerçek karartma + doğrulama), `PDFRenderOCR` (Vision OCR → görünmez metin katmanı, sayfa dışa aktarma), `PDFCompressor` (görselleri JPEG'e yeniden kodlama), `PDFWorkingCopy` (anlık görüntü geçmişi, geri al/yinele, sayfa işlemleri, meta veri, şifreli kaydetme), `PDFFontNameFix`.
- **PDFium hatası ve çözüm:** PDFium içerik yeniden üretirken yazı tiplerini alt küme öneki atılmış BaseFont adına göre birleştiriyor; macOS'un ürettiği PDF'lerde (aynı yazı tipinin birden çok alt kümesi) harfler bozuluyordu. `PDFFontNameFix`, gömülü yinelenen yazı tiplerine artımlı güncelleme ile benzersiz ad veriyor (klasik xref ve xref stream; nesne akışları dahil).
- Arayüz: `Modules/PDFCenter` — üç panel (sayfalar / belge / denetçi), İÇERİK ve KATMAN araç grupları ayrı. Test bayrakları: `--open-tool pdf <dosya> [--pdf-tool <araç>]`, `--pdf-selftest <pdf> <klasör>`, `--pdf-ocrtest <pdf>`.
- Bilinen sınırlar: form XObject içindeki metin kısmen karartılırsa nesnenin tamamı silinir (güvenli tarafta); döndürülmüş/eğik görseller kısmen değil tamamen silinir; değiştirilen metinde karakter/kelime aralığı (Tc/Tw) korunmaz.

## Phase 3 notları (Metin Araçları)

- `MySettingsKit/Text`: `TextCleaner`/`TextOperation` (Türkçe büyük/küçük harf, Türkçe sıralama, kırık satır birleştirme), `MarkdownHTML` (bağımlılıksız Markdown → HTML; ham HTML kaçışlanır, `javascript:` bağlantıları etkisiz), `MarkdownExport` (bağımsız HTML, A4 PDF), `QRGenerator`/`QRPayload` (CoreImage, Wi-Fi), `TextImageRenderer` (CoreText), `TextExtractor` (görsel + PDF; metin katmanı varsa doğrudan okur, yoksa OCR; EXIF yönü uygulanır).
- HTML → PDF: `ConversionKit/Documents/HTMLToPDF` (WKWebView, JavaScript kapalı, uzak kaynak engelli).
- Arayüz: `Modules/TextTools` — tek pencere, beş sekme (⌘1…⌘5). Menü: "Metin araçları"; çark: görsel/PDF → "Metni çıkar", .md → "Önizle"; Ayarlar ▸ Metin.
- Markdown önizleme: uzak adresler WebKit içerik kuralıyla engellenir (kural regex'i `|` desteklemez, şema başına ayrı kural). Yerel görseller yalnızca .md'nin klasöründen ve alt klasörlerinden okunur.
- "Ekrandan metin kopyala" `screencapture -i` kullanır; Ekran Kaydı izni ister.
- Test bayrakları: `--open-tool <ocr|md|clean|qr|textimage> <dosya>`, `--md-preview-snapshot <png>` (WebKit önizlemesinin kendi görüntüsü; `--snapshot` WebKit'i çizmez).
- `--pdf-selftest` örnek PDF'i: 4 sayfa; 2. sayfada "Sozlesme", "1. Taraflar …" ve "GIZLI-12345" metinleri olmalı (MarkdownExport ile üretilebilir).
- Bilinen sınır: Vision bazen "ı"yı "i" okur (dil düzeltmesi açık/kapalı fark etmiyor).

## Phase 4 notları (Pano geçmişi)

- `MySettingsKit/Clipboard`: `ClipboardHistory` (sınır, yineleme → öne alma, sabitleme, Türkçe aksan duyarsız arama), `ClipboardPrivacy` (nspasteboard.org gizli/geçici türleri, şifre yöneticileri, Güvenli Giriş), `ClipboardIO` (öncelik: dosya > metin(+RTF) > görsel; TIFF → PNG), `ClipboardStore` (~/Library/Application Support/My Settings/Clipboard, klasör 700, dosyalar 600, Time Machine dışı; görseller içerik özetiyle adlandırılır).
- Uygulama: `Modules/Clipboard` — `ClipboardManager` (0,5 sn'de bir changeCount, kendi yazdığını `local.mysettings.clipboard-history` türüyle ayırt eder), `GlobalHotKeys` (Carbon, izin gerektirmez), `KeyPanel` (öndeki uygulamayı etkinleştirmeden klavye alan panel), `HotKeyRecorder`, Ayarlar ▸ Pano.
- Yapıştırma: kaydı panoya yazar, sonra ⌘V gönderir (Erişilebilirlik izni; yoksa yalnızca kopyalar).
- Test çalıştırmaları (`--` ile başlayan herhangi bir bayrak) gerçek panoyu izlemez ve kısayolu almaz.
- Test bayrakları: `--clipboard-selftest` (özel pano + geçici klasör), `--clipboard-keytest` (panele gerçek tuş olayları), `--clipboard-demo [--snapshot <png>]`, `--settings-tab <sekme> --snapshot <png>`.
- Panel ilk açılışta arama kutusuna odak vermiyordu (pencere anahtar olmadan verilen odak yok sayılıyor); gösterimden sonra bir tur bekleyip veriliyor.


## Nashi kodunun yeniden yazılması (2026-12-11, tamamlandı)

Kullanıcı kararı: Nashi'den alınan kod, Nashi kopyalanmadan kendi tasarımımızla yeniden
yazılacak; eski kod tamamen silinince README'deki Nashi satırı ve lisansı kaldırılacak.

| Aşama | Kapsam | Durum |
|---|---|---|
| 1 | Altyapı (`Sources/ConversionKit`: hata, iptal, araç çalıştırma, araç bulma, bileşen indirme, adlandırma) ve çark (`WheelRing`, `WheelLabel`, `WheelSound`, `DragStartDetector`) | Tamamlandı |
| 2 | Görsel dönüşümleri ve görsel meta verileri | Tamamlandı |
| 3 | PDF dönüşümleri (mümkün olduğunca PDFium) | Tamamlandı |
| 4 | Ses ve video (ffmpeg), altyazı | Tamamlandı |
| 5 | Belge ve arşiv (LibreOffice, HTML→PDF, EPUB, Pages, ZIP …) | Tamamlandı |
| 6 | Çarkların yeni motora geçişi, eski/yeni karşılaştırma testleri, `Vendor/NashiCore` silinmesi | Tamamlandı |

Aşama 1 notları:
- Bileşen klasör adları (`media-v1`, `office-26.8.1`) korundu; daha önce indirilenler yeniden indirilmez.
- İndirme artık akış olarak yapılıyor (boyut sınırı anında uygulanır); ZIP açma `ditto` ile.
- Çark sesi dosyası kaldırıldı; tık sesi uygulama içinde üretiliyor.
- `swift test` ağ testleri yalnızca `MYSETTINGS_NETWORK_TESTS=1` ile çalışır.

Aşama 2 notları:
- `Sources/ConversionKit/Images`: `ImageFormat`, `ImageCodec` (okuma/yazma, EXIF yönü, meta veri),
  `ImageConversion` (görsel → görsel/PDF), `ImagePDF`, `ImageShrinker` (hedef boyuta sıkıştırma).
- Çarktaki görsel dönüşümleri, Sıkıştır ve Boyutlandır pencereleri yeni motoru kullanıyor.
- WebP yazmak için macOS kodlayıcısı yok; ffmpeg gerekir (eskisi gibi).
- `LegacyComparisonTests`: eski ve yeni motor aynı girdilerden aynı ad, boyut ve meta veriyi,
  çok küçük renk farkıyla üretiyordu; Aşama 6'da NashiCore ile birlikte silindi.

Aşama 3–6 notları:
- PDF: `PDFPageTools` birleştirme (" - Merged"), bölme ("<ad> - Pages/Pages 001-001.pdf"), sayfaları
  PNG/JPG'ye çizme ("<ad> - Pages/Page 001.png") — PDFium `FPDF_ImportPagesByIndex` ile.
- Ses/video: `MediaConverter` (ffmpeg; H.264/AAC, VP9/Opus, iki geçişli GIF paleti), `mute`.
- Arşiv: `ArchiveTools` (`/usr/bin/bsdtar`; rar okunur, "Ad.tar.gz" adları korunur, "<ad> Extracted").
- Altyazı: `SubtitleText` (SRT ↔ VTT, TXT). Tablolar: CSV ↔ TSV ve CSV/TSV → PDF kendi kodumuzla.
- Belgeler: ara biçim `NSAttributedString`; `RichText` (XHTML, Markdown, düz metin), `EPUBFile`,
  `PagesFile` (cupertino-files + kendi `PagesBridge.js` köprümüz), `HTMLToPDF`.
  LibreOffice kuruluysa docx/odt/rtf/txt/html → docx/pdf/png/jpg onunla yapılır (daha iyi düzen);
  Excel/ODS, PowerPoint, PDF → PPTX/XLSX LibreOffice ister (yoksa anlaşılır uyarı).
- `OfficeRunner`: her çağrıda boş, geçici LibreOffice profili; makrolar ve bağlantı güncelleme kapalı.
- AppKit'in DOCX yazıcısı bağlantıları kaydetmez (kendi yolumuzda DOCX çıktısında bağlantı kaybolur).
- LibreOffice testleri: `MYSETTINGS_SOFFICE=<LibreOffice.app>/Contents/MacOS/soffice swift test`
  (yoksa `OfficeConversionTests` atlanır). Pages çıktısı gerçek Pages uygulamasında açılıp doğrulandı.
- Katalogdaki ikinci LibreOffice adresi (download.documentfoundation.org/…/stable/26.8.1) artık 404;
  ilk adres (arşiv) çalışıyor, kurulum o yüzden sorunsuz.

