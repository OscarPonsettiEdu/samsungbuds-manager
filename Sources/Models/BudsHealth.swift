import Foundation

/// Battery wear, temperature and case firmware, read only when asked for.
/// The replies also carry addresses and a serial number. Those are never kept.
struct BudsHealth: Equatable {
    struct Side: Equatable {
        var temperature: Double?
        var cycles: Int?
    }

    var left = Side()
    var right = Side()
    var caseFirmware: String?

    /// Limits the earbud firmware uses in its own battery self test.
    static let cycleLimit = 400
    static let maximumTemperature = 45.0

    /// Nil until both earbuds have reported, so nothing is claimed without data.
    var summary: (good: Bool, title: String, detail: String)? {
        if [left, right].contains(where: { ($0.temperature ?? 0) >= Self.maximumTemperature }) {
            return (false, String(localized: "Your earbuds are warm"), String(localized: "Give them a few minutes to cool down."))
        }
        guard let l = left.cycles, let r = right.cycles else { return nil }
        if max(l, r) >= Self.cycleLimit {
            let title = l >= Self.cycleLimit && r >= Self.cycleLimit ? String(localized: "Both batteries have seen a lot of use")
                : l > r ? String(localized: "The left battery has seen a lot of use") : String(localized: "The right battery has seen a lot of use")
            return (false, title, String(localized: "Listening time may be shorter than when new."))
        }
        return (true, String(localized: "Your earbuds are in good shape"), String(localized: "Battery wear is within the normal range."))
    }

    /// The earbuds answer several times. The first reply has only the main
    /// earbud's values and zero for the other side, so a zero never replaces
    /// a reading. Offsets follow the 20-byte firmware version at index 2.
    mutating func readSensors(_ packet: Data) {
        let p = [UInt8](packet)
        func temperature(_ i: Int) -> Double? {
            guard p.count >= i + 2 else { return nil }
            let raw = Int16(bitPattern: UInt16(p[i]) | UInt16(p[i + 1]) << 8)
            let value = Double(raw) / 10
            return raw != 0 && (-20...90).contains(value) ? value : nil
        }
        left.temperature = temperature(55) ?? left.temperature
        right.temperature = temperature(57) ?? right.temperature
    }

    /// Two big-endian 64-bit counters in units of 1/10000 cycle.
    mutating func readCycles(_ packet: Data) {
        let p = [UInt8](packet)
        guard p.count == 16 else { return }
        func cycles(_ bytes: ArraySlice<UInt8>) -> Int? {
            let raw = bytes.reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
            return raw > 0 && raw < 100_000_000 ? Int(raw / 10_000) : nil
        }
        left.cycles = cycles(p[0..<8]) ?? left.cycles
        right.cycles = cycles(p[8..<16]) ?? right.cycles
    }

    /// Nine version characters followed by the case serial number, which is dropped here.
    mutating func readCase(_ packet: Data) {
        guard packet.count >= 9 else { return }
        let text = String(decoding: packet.prefix(9), as: UTF8.self)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\0 "))
        guard text.range(of: "^[A-Za-z0-9._-]{2,9}$", options: .regularExpression) != nil,
              text.contains(where: { $0 != "0" }) else { return }
        caseFirmware = text
    }
}

/// The last case level seen with an earbud docked. Kept so a reconnect or a
/// relaunch doesn't blank the case. Holds no name, address or serial number.
enum LastCase {
    private static let key = "lastCaseReading.v1"
    private static let lifetime: TimeInterval = 7 * 24 * 3600

    static func read(modelID: Int, now: Date = Date(),
                     from defaults: UserDefaults = .standard) -> (percent: Int, date: Date)? {
        guard let saved = defaults.dictionary(forKey: key), saved["finish"] as? Int == modelID,
              let percent = saved["percent"] as? Int, (1...100).contains(percent),
              let date = saved["date"] as? Date,
              (0...lifetime).contains(now.timeIntervalSince(date)) else { return nil }
        return (percent, date)
    }

    static func remember(_ status: BudsStatus, in defaults: UserDefaults = .standard) {
        guard status.settings.hasStatus, status.docked, let reading = status.lastCaseReading,
              let date = reading.date else { return }
        let modelID = status.settings.modelID
        // Status arrives every few seconds while docked. Skip redundant writes.
        if let saved = read(modelID: modelID, now: date, from: defaults), saved.percent == reading.percent,
           date.timeIntervalSince(saved.date) < 60 { return }
        defaults.set(["finish": modelID, "percent": reading.percent, "date": date], forKey: key)
    }
}

/// Languages of the earbuds' own voice commands, in firmware order.
enum VoiceCommandLanguage {
    private static let locales = [
        "en-US", "ko-KR", "en-GB", "en-IN", "pt-BR", "zh-CN", "ar", "de-DE", "fr-FR",
        "tr-TR", "es-MX", "nl-NL", "fr-CA", "it-IT", "en-AU", "pl-PL", "es-ES"
    ]
    static func name(_ index: UInt8?, in locale: Locale = .current) -> String? {
        guard let index, locales.indices.contains(Int(index)) else { return nil }
        return locale.localizedString(forIdentifier: locales[Int(index)])
    }
}
