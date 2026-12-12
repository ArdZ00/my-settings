import AppKit
import AVFAudio

/// Çarkta seçim değişince kısa bir "tık" sesi ve trackpad titreşimi.
///
/// Ses dosyası kullanılmaz: tık, uygulama açılırken bellekte üretilir (kısa, hızla sönen,
/// perdesi düşen bir sinüs). Ses nesneleri önceden hazırlanır; seçim anında yeni nesne
/// oluşturulmaz. Ayarlar ▸ "Çarkta ses ve titreşim" kapalıysa hiçbir şey çalınmaz.
@MainActor final class WheelSound {
    static let shared = WheelSound()

    private let players: [AVAudioPlayer]
    private var next = 0
    private var lastPlayed: TimeInterval = -.infinity
    /// Ok tuşu basılı tutulduğunda seslerin üst üste binmemesi için en kısa aralık.
    private let minimumGap: TimeInterval = 0.05

    private init() {
        let data = Self.tickWAV()
        players = (0..<3).compactMap { _ in
            guard let player = try? AVAudioPlayer(data: data) else { return nil }
            player.volume = 0.55
            player.prepareToPlay()
            return player
        }
    }

    private var enabled: Bool {
        UserDefaults.standard.object(forKey: "soundsAndHapticsEnabled") as? Bool ?? true
    }

    /// Çark açılırken çağrılır; ilk seçimde gecikme olmaması için çalarlar hazırlanır.
    func warmUp() {
        guard enabled else { return }
        players.forEach { $0.prepareToPlay() }
    }

    func selectionChanged() {
        guard enabled else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastPlayed >= minimumGap else { return }
        lastPlayed = now
        if !players.isEmpty {
            let player = players[next]
            next = (next + 1) % players.count
            player.currentTime = 0
            player.play()
        }
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    }

    /// 16 bit, mono, 44,1 kHz PCM WAV: 2,2 kHz'den 1,4 kHz'e inen, 40 ms'de sönen bir tık.
    static func tickWAV(sampleRate: Int = 44_100, duration: Double = 0.04) -> Data {
        let count = Int(Double(sampleRate) * duration)
        var samples = [Int16](repeating: 0, count: count)
        var phase = 0.0
        for i in 0..<count {
            let t = Double(i) / Double(sampleRate)
            let progress = t / duration
            let frequency = 2200 - 800 * progress
            phase += 2 * .pi * frequency / Double(sampleRate)
            let attack = min(1, t / 0.0015)               // 1,5 ms yumuşak başlangıç (çıtırtı olmasın)
            let decay = exp(-t / 0.009)                    // hızlı sönüm
            let value = sin(phase) * attack * decay * 0.8
            samples[i] = Int16(max(-1, min(1, value)) * Double(Int16.max))
        }
        var data = Data()
        func append<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        let payload = count * 2
        data.append(contentsOf: Array("RIFF".utf8)); append(UInt32(36 + payload))
        data.append(contentsOf: Array("WAVE".utf8))
        data.append(contentsOf: Array("fmt ".utf8)); append(UInt32(16)); append(UInt16(1)); append(UInt16(1))
        append(UInt32(sampleRate)); append(UInt32(sampleRate * 2)); append(UInt16(2)); append(UInt16(16))
        data.append(contentsOf: Array("data".utf8)); append(UInt32(payload))
        samples.forEach { append($0) }
        return data
    }
}
