import Testing
@testable import RifloKit
import Foundation

/// İngilizce tablonun tutarlılık denetimi — kaynak (Türkçe) anahtar ile çeviri
/// aynı printf yer tutucu dizisini taşımalı; aksi halde format çöker ya da
/// argümanlar sessizce düşer.
@Suite struct L10nTests {
    /// `%@`, `%d`, `%.1f` gibi dönüşüm karakterlerini sırayla çıkarır; `%%` atlanır.
    private static func placeholders(in text: String) -> [Character] {
        var result: [Character] = []
        var index = text.startIndex
        while index < text.endIndex {
            guard text[index] == "%" else { index = text.index(after: index); continue }
            var cursor = text.index(after: index)
            guard cursor < text.endIndex else { break }
            if text[cursor] == "%" { index = text.index(after: cursor); continue }
            var conversion: Character?
            while cursor < text.endIndex {
                let ch = text[cursor]
                if "@diouxXfeEgGaAcCsSp".contains(ch) { conversion = ch; break }
                // bayrak, genişlik, duyarlık ve uzunluk değiştiricileri
                guard ch.isNumber || "-+ #.*hlqjzt".contains(ch) else { break }
                cursor = text.index(after: cursor)
            }
            if let conversion {
                result.append(conversion)
                index = text.index(after: cursor)
            } else {
                index = cursor > text.index(after: index) ? cursor : text.index(after: index)
            }
        }
        return result
    }

    @Test func placeholderScannerSanity() {
        #expect(Self.placeholders(in: "%d cihaz · %d çevrimiçi") == ["d", "d"])
        #expect(Self.placeholders(in: "Ağ gecikmesi %.1f ms") == ["f"])
        #expect(Self.placeholders(in: "%@ · %%%d") == ["@", "d"])
        #expect(Self.placeholders(in: "%@ · %d%%") == ["@", "d"])
        #expect(Self.placeholders(in: "yüzde yok") == [])
        #expect(Self.placeholders(in: "%@ ile eşleş") == ["@"])
    }

    @Test func englishTablePlaceholderParity() {
        var mismatches: [String] = []
        for (key, value) in L10n.en {
            if Self.placeholders(in: key) != Self.placeholders(in: value) {
                mismatches.append("\(key) → \(value)")
            }
        }
        #expect(mismatches.isEmpty, "yer tutucu uyumsuzluğu: \(mismatches)")
    }

    /// Sözlük literalindeki yinelenen anahtarlar derleme sonrası ayırt edilemez;
    /// kaynak dosya taranır — test her zaman derleme makinesinde çalışır.
    @Test func noDuplicateKeysInTable() throws {
        let source = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()  // RifloKitTests
            .deletingLastPathComponent()  // Tests
            .deletingLastPathComponent()  // RifloKit paket kökü
            .appendingPathComponent("Sources/RifloKit/L10n.swift")
        let text = try String(contentsOf: source, encoding: .utf8)
        var counts: [String: Int] = [:]
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            // tablo girdisi: girintili satır başında "anahtar":
            guard let match = line.firstMatch(of: /^\s{8}"((?:[^"\\]|\\.)*)":/) else { continue }
            let raw = String(match.1)
            let key = raw.replacingOccurrences(of: "\\\"", with: "\"").replacingOccurrences(of: "\\\\", with: "\\")
            counts[key, default: 0] += 1
        }
        let duplicates = counts.filter { $0.value > 1 }.map(\.key)
        #expect(duplicates.isEmpty, "yinelenen tablo anahtarları: \(duplicates)")
        // tarama gerçekten tabloya ulaştı mı — sessiz boş-geçiş tuzağına karşı
        #expect(counts.count > 100, "taranan anahtar sayısı şüpheli düşük: \(counts.count)")
    }

    @Test func spotSemanticKeysExist() {
        let expected: [String: String] = [
            "Cihazlar": "Devices",
            "Ayarlar": "Settings",
            "Bu Mac": "This Mac",
            "Oturum": "Session",
            "Tam ekran": "Full screen",
            "Bilgisayar": "Computer",
            "Sohbet… (%d yeni)": "Chat… (%d new)",
            "%@ indiriliyor…": "Downloading %@…",
            "Kaydet": "Save",
            "Bitti": "Done"
        ]
        for (key, value) in expected {
            #expect(L10n.en[key] == value, "tablo girdisi eksik ya da değişmiş: \(key)")
        }
    }

    @Test func unknownKeyFallsBackToSource() {
        // iki dilde de aynı: çeviri yoksa Türkçe kaynak aynen döner, çökme yok
        #expect(L10n.s("zzz-olmayan-anahtar-8421") == "zzz-olmayan-anahtar-8421")
    }

    @Test func englishTableCoversTransferFormats() {
        // söz dizimi düzeltmesinin dayandığı tam-cümle formatları tabloda kalmalı
        for key in ["%@ alınıyor…", "%@ indiriliyor…", "%@ yükleniyor…", "%@ gönderiliyor…", "%@ · %%%d"] {
            #expect(L10n.en[key] != nil, "aktarım formatı eksik: \(key)")
        }
    }
}
