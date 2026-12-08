# GD Tools

SketchUp için araç seti. Menü: **Extensions → GD Tools** (sağ tık menüsünde de var).

| Araç | Ne yapar |
|---|---|
| Yüzey Oluştur | AutoCAD'den gelen çizgilerden yüzey oluşturur; kesişimleri böler, küçük boşlukları kapatır, delikli yüzeyler (yollar) ve Bina modu |
| Temizle (Cleanup) | Üst üste / iç içe yüzeyler (içteki ya da dıştaki), kütle içindeki yüzeyler, gereksiz ve boşta çizgiler, purge |
| Fillet / Chamfer | Katı gruplarda seçili kenarları yuvarlatır ya da pah kırar (SketchUp Pro katı araçları gerekir) |
| Araziye giydir (Drape) | Yüzey sınırlarını arazi modelinin içine işler |
| Kat sayısına göre yükselt (DXF) | DXF'teki kat yazılarına göre binaları yükseltir |
| Binaları araziye indir | Havada duran / gömülen binaları araziye oturtur |

## Kurulum (her bilgisayarda bir kez)

1. [`dist/GDTools.rbz`](dist/GDTools.rbz) dosyasını indir (sayfada **Download raw file**).
2. SketchUp → **Extensions → Extension Manager → Install Extension** → indirdiğin `GDTools.rbz`.
3. SketchUp'ı yeniden başlat.

Eski "Yüzey Oluştur" eklentisi kuruluysa önce onu kaldır.

## Güncellemeler

GD Tools, SketchUp her açıldığında bu depodaki [`version.json`](version.json) dosyasına bakar.
Daha yeni bir sürüm varsa `dist/GDTools.rbz`'yi indirip kendini günceller; yeni sürüm
SketchUp yeniden başlatılınca etkin olur. Mac ve Windows aynı sürümü buradan alır.

- Elle kontrol: **GD Tools → Güncellemeleri kontrol et**
- Otomatik kontrolü kapatıp açmak: **GD Tools → Açılışta otomatik güncelle**

## Geliştirme

Kaynak `src/` altında. Yeni sürüm çıkarmak için:

1. `src/gd_tools.rb` içindeki `VERSION` değerini artır.
2. `python3 build.py "değişiklik notu"` → `dist/GDTools.rbz` ve `version.json` güncellenir.
3. Değişiklikleri commit edip `main` dalına gönder.

Created by GD
