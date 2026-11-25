# ADR 0002: FFI köprüsü saf C ABI (UniFFI yerine)

## Karar

`riflo-ffi` katmanı UniFFI kod üretimi yerine yalnızca elle yazılmış, denetlenebilir bir C ABI sunar. Kontrol/durum çağrıları opak handle'lar ve değer-tipi struct'larla, yüksek frekanslı medya verisi ham pointer+uzunluk callback'leriyle taşınır.

## Gerekçe

- Şartname UniFFI + zero-copy C ABI karma modeli öneriyordu. UniFFI'nin değeri binding üretim ergonomisi; ancak Riflo'nun FFI yüzeyi dardır (oturum yaşam döngüsü, keşif, telemetri, frame/input callback'leri) ve her platformda zaten elle yazılacak ince sarmalayıcılar gerektirir.
- UniFFI async/runtime entegrasyonu tokio ile ek karmaşıklık ve sürüm kilidi getirir; üretilen binding'ler denetlenemez ve hata ayıklaması zordur.
- Elle yazılmış C ABI tam denetlenebilir, minimum saldırı yüzeylidir ve zero-copy gereksinimiyle doğal uyumludur (callback'e ham pointer geçer, kopyalama yapmaz).
- Sıfır bağımlılık farkı: uniffi proc-macro zinciri build süresini ve tedarik zinciri yüzeyini büyütür.

## Sonuçlar

- Swift/C# tarafında ince sarmalayıcılar elle yazılır (her platformda zaten UI katmanı native).
- ABI sözleşmesi `riflo-ffi/include/riflo.h` başlığında tek doğruluk kaynağı olarak tutulur.
