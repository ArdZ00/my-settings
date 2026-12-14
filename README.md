# My Settings

macOS için menü çubuğu uygulaması: fare kaydırma ayarı, dosya dönüştürme ve araç çarkları, PDF düzenleyici, metin araçları ve pano geçmişi. Dock'ta simgesi yoktur; her şey menü çubuğundan ve kısayollardan çalışır. Tüm işlemler yerel yapılır, hiçbir veri dışarı gönderilmez.

## Özellikler

- **Ana pencere:** Dock'tan ya da Finder'dan açılan, kenar çubuklu bir pencere; tüm araçlar ve ayarlar burada. Pencereyi kapatınca ya da küçültünce Dock'tan kalkar, uygulama menü çubuğunda çalışmaya devam eder.
- **Kaydırma:** Fare tekerinin yönünü ters çevirir, trackpad'in doğal kaydırması olduğu gibi kalır.
- **Dönüştürme çarkı (⇧ + sürükle):** Dosyayı sürüklerken Shift'e basınca açılan çarkla görsel, ses, video, belge ve arşiv dönüşümleri.
- **Araçlar çarkı (⌘ + sürükle):** Seçili dosyalara uyan araçlar. Görsel sıkıştırma ve boyutlandırma, PDF birleştirme ve bölme, toplu yeniden adlandırma, dosya bilgisi, metin çıkarma, Markdown önizleme.
- **PDF Merkezi:**
  - Sayfaları döndürme, taşıma, silme, ekleme.
  - Gerçek metin düzenleme ve ekleme.
  - Doğrulamalı kalıcı karartma (redaksiyon).
  - Vurgu, not, şekil, kalem, imza.
  - OCR ile aranabilir PDF, sıkıştırma, şifreleme.
  - Orijinal dosya hiçbir zaman değiştirilmez.
- **Metin Araçları:**
  - Görselden, PDF'ten ve ekrandan metin çıkarma (Türkçe OCR).
  - Metin temizleme (Türkçe büyük/küçük harf, sıralama, kırık satır birleştirme).
  - Canlı önizlemeli Markdown düzenleyici (HTML/PDF dışa aktarma).
  - QR kod ve metinden görsel üretme.
- **Bağlantıdan indir:** YouTube (ve yt-dlp'nin desteklediği diğer siteler) bağlantısını yapıştırıp sesi MP3, videoyu MP4 olarak indirir. Kalite seçimi, oynatma listesi desteği, ilerleme ve iptal.
- **Pano geçmişi (⌥V):**
  - Metin, görsel ve dosyalar; arama ve sabitleme.
  - Şifre alanlarından ve şifre yöneticilerinden gelen kopyalamalar kaydedilmez.

## Gereksinimler

- macOS 14 (Sonoma) veya üstü
- Derlemek için Xcode 16 veya Swift 6 araç zinciri
- Ses/video dönüşümleri için indirilen ffmpeg yalnızca Apple Silicon (arm64) içindir.

## Derleme ve kurulum

```bash
./build.sh            # build/My Settings.app oluşturur
./build.sh install    # ~/Applications'a kurar ve başlatır
swift test            # otomatik testler
```

Uygulama ad-hoc imzalanır. Her yeniden kurulumda macOS Erişilebilirlik iznini sıfırlar. İzni menüdeki "Erişilebilirlik izni gerekli…" öğesinden tekrar verin.

### İzinler

| İzin | Ne için |
|---|---|
| Erişilebilirlik | Fare kaydırmasını çevirme, pano geçmişinden doğrudan yapıştırma |
| Ekran Kaydı | Yalnızca "Ekrandan metin kopyala" |

### Ek bileşenler

ffmpeg (ses/video), LibreOffice (Office belgeleri) ve yt-dlp + deno (bağlantıdan indirme) depoda yoktur. Gerektiğinde Ayarlar ▸ Dönüştürme ▸ Bileşenler'den indirilir. Sürümleri sabittir ve SHA-256 ile doğrulanır. Kurulum yeri `~/Library/Application Support/My Settings/Tools`.

## Proje yapısı

| Klasör | İçerik |
|---|---|
| `Sources/ConversionKit` | Dönüştürme altyapısı: harici araç çalıştırma, bileşen indirme, güvenli dosya adlandırma; görsel, ses/video, arşiv, altyazı, HTML → PDF, LibreOffice çalıştırıcı, bağlantıdan (YouTube …) MP3/MP4 indirme |
| `Sources/MySettingsKit` | Arayüzsüz, test edilen iş mantığı (dönüştürme kataloğu ve belgeler, PDF motoru, OCR, metin, pano) |
| `Sources/MySettings` | Uygulama ve arayüz (SwiftUI + AppKit) |
| `Tests/MySettingsKitTests` | XCTest testleri |
| `Vendor/PDFium` | PDFium kütüphanesi (chromium/8193, derlenmiş) |
| `Resources/Tools/ExifTool` | ExifTool 13.59 (meta veri okuma) |
| `Resources/Pages` | Pages belgelerini okuyan/yazan JavaScript köprüsü |
| `Resources/ThirdParty/cupertino-files` | cupertino-files kütüphanesi (Pages dosya biçimi) |

Ayrıntılı geliştirme notları: [PLAN.md](PLAN.md).

## Üçüncü taraf yazılımlar

| Bileşen | Lisans | Dosya |
|---|---|---|
| [PDFium](https://pdfium.googlesource.com/pdfium/) ([pdfium-binaries](https://github.com/bblanchon/pdfium-binaries)) | BSD-3-Clause / Apache-2.0 ve alt bileşen lisansları | `Vendor/PDFium/LICENSE`, `Vendor/PDFium/licenses/` |
| [ExifTool](https://exiftool.org) | Perl ile aynı koşullar (GPL veya Artistic) | `Resources/Tools/ExifTool/LICENSE` |
| [cupertino-files](https://github.com/den-frie-vilje/cupertino-files) 0.4.0 (Pages dosya biçimi; içindeki boş tablo örneği [PicoDocs](https://github.com/PicoMLX/PicoDocs)'tan) | MIT | `Resources/ThirdParty/cupertino-files/LICENSE.txt` |
| ffmpeg, LibreOffice | Depoda yok; kullanıcı isteğiyle resmî kaynaktan indirilir | |
| yt-dlp (Unlicense), deno (MIT) | Depoda yok; bağlantıdan indirme için kullanıcı isteğiyle GitHub sürüm sayfasından indirilir | |

## Lisans

My Settings'in kendi kodu [MIT](LICENSE) lisanslıdır. Üçüncü taraf bileşenler yukarıdaki tabloda belirtilen kendi lisanslarıyla dağıtılır.
