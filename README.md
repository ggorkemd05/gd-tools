# GD Tools

SketchUp için araç seti. Menü: **Extensions → GD Tools** (sağ tık menüsünde de var).

| Araç | Ne yapar |
|---|---|
| Yüzey Oluştur | AutoCAD'den gelen çizgilerden yüzey oluşturur; kesişimleri böler, küçük boşlukları kapatır, delikli yüzeyler (yollar) ve Bina modu |
| Temizle (Cleanup) | Üst üste / iç içe yüzeyler (içteki ya da dıştaki), kütle içindeki yüzeyler, gereksiz ve boşta çizgiler, purge |
| Fillet / Chamfer | Katı gruplarda seçili kenarları yuvarlatır ya da pah kırar (SketchUp Pro katı araçları gerekir) |
| Shell (et kalınlığı) | Nesneyi verilen kalınlıkta içi boş kabuğa çevirir; grubun içinde seçilen yüzeyler açık kalır. İçeri ya da dışarı |
| Thicken (yüzeyi kalınlaştır) | Seçili yüzeylere ya da içinde yüzey olan bir gruba kalınlık verip kapalı katı grup yapar. Ön yüz yönünde, arka yönde ya da iki yöne eşit; eğri yüzeylerde kalınlık her yerde aynı |
| Böl (Split body) | Nesneyi düz bir yüzeyin düzlemiyle ya da başka bir nesneyle iki ayrı gruba böler; kesilen yerler kapanır. Nesnenin katı olması gerekmez |
| Revolve (döndürerek katı) | Profil yüzeyini bir çizgi ya da kılavuz çizgi ekseni etrafında döndürüp katı yapar; tam tur ya da kısmi açı (uçlar kapanır), segment sayısı ayarlı |
| Sweep (yol boyunca katı) | Profil yüzeyini bir yol (tek çizgi, eğri, kırık çizgi ya da kapalı döngü) boyunca süpürüp katı grup yapar. Revolve'da birden fazla çizgi seçilirse kendiliğinden Sweep yapılır |
| Loft (profiller arası geçiş) | İki ya da daha fazla profil yüzeyi (farklı şekil ve köşe sayısında olabilir, kare → daire gibi) arasında geçiş katısı; 3+ profilde yumuşak geçiş |
| Offset face (yüzü ötele) | Seçili yüzleri normal yönünde öteler; komşu yüzler kendi düzleminde kalır (eğimler korunur, yeni duvar eklenmez) |
| Mirror (ayna) | Seçimi X / Y / Z eksenine dik, seçili düz yüze ya da modelde tıklanan herhangi bir yüze (grupların içindekiler dahil) göre aynalar; kopya ya da taşı, istenirse orijinalle tek katıya birleştirir |
| Pattern (çoğalt) | Doğrusal (aralıkla ya da nesneler arası boşlukla; 0 = bitişik) ya da dairesel (açıyla) dizi; yön / eksen X, Y, Z ya da seçili çizgi |
| Stretch by Area (alanla uzat) | Ekranda sürükleyerek dikdörtgen ya da tıklayarak çokgen alan çiz; içindeki noktalar iki nokta arası ya da yazılan mesafe / x;y;z kadar taşınır, çizgi ve yüzler uzar (AutoCAD STRETCH). Tamamen içerideki gruplar taşınır, alanı kesenlerin içi uzatılır; ok tuşlarıyla eksen kilidi |
| 3D baskı → 3MF olarak dışa aktar | Her grup / bileşen ayrı nesne, milimetre; Bambu Studio vb. dilimleyicilerde doğrudan açılır |
| 3D baskı → Baskıya hazırlık kontrolü | Açık kenar, iç yüz / çoklu kenar, ters yüz, hacim, ölçü ve 256 mm tablaya sığma; ters yüzleri tek tıkla düzeltir |
| Boolean: Çıkar / Birleştir / Kesişim | Nesnelerin katı (solid) olması gerekmez: açık, delik, iç yüzeyli ya da ters yüzlü nesnelerde de çalışır. Çıkarmada kesilen yerde kapak yüzeyleri oluşur, birleştirmede içeride kalan yüzeyler silinir |
| Araziye giydir (Drape) | Yüzey sınırlarını arazi modelinin içine işler |
| Kat sayısına göre yükselt (DXF) | DXF'teki kat yazılarına göre binaları yükseltir |
| Binaları araziye indir | Havada duran / gömülen binaları araziye oturtur |
| MCP sunucusu (Claude) | Claude'un SketchUp'ı kullanabilmesi için yerel sunucu (127.0.0.1:9876) |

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

## MCP sunucusu (Claude ile kullanım)

SketchUp tarafı GD Tools'un içinde: **GD Tools → MCP sunucusu (Claude) → Başlat**.
Her açılışta kendiliğinden başlasın istersen **Açılışta otomatik başlat**'ı işaretle.

Claude tarafındaki ayar (`claude_desktop_config.json`). `sketchup-mcp` paketi eski MCP kütüphanesiyle yazıldığı için iki `--with` sabitlemesi gerekli; yoksa yeni sürümlerle açılmıyor. Windows'ta `uvx` yerine tam yolu yazın (`C:\\Users\\<kullanıcı>\\.local\\bin\\uvx.exe`):

```json
"mcpServers": {
  "GDTools_mcp": {
    "command": "uvx",
    "args": ["--with", "mcp<1.12", "--with", "pydantic<2.12", "sketchup-mcp"]
  }
}
```

Eski tek dosyalık `GDTools_mcp.rb` artık gerekmiyor; Plugins klasöründeyse kaldır, yoksa
aynı portu kullandıkları için çakışırlar.

Kaynak: [mhyrr/sketchup-mcp](https://github.com/mhyrr/sketchup-mcp) (MIT), SketchUp 2023+ için uyarlandı.

## Geliştirme

Kaynak `src/` altında. Yeni sürüm çıkarmak için:

1. `src/gd_tools.rb` içindeki `VERSION` değerini artır.
2. `python3 build.py "değişiklik notu"` → `dist/GDTools.rbz` ve `version.json` güncellenir.
3. Değişiklikleri commit edip `main` dalına gönder.

Created by GD
