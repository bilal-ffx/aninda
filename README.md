# Anında

Mac için anlık dosya arama uygulaması. Bilgisayarındaki, harici disklerdeki ve ağ paylaşımlarındaki (NAS) dosyaları dizinler, sen yazarken sonuçları listeler. Disk takılı olmasa bile dosyanın hangi diskte durduğunu gösterir.

Yanında **Anında Relink** gelir: Premiere Pro ve After Effects'te çevrimdışı kalan medyayı bu dizinden bulup yeniden bağlayan panel.

## Özellikler

- Dahili, harici ve ağ disklerini dizinleme, yeni takılan diski otomatik tarama
- Takılı olmayan disklerdeki sonuçlar için ayrı bölüm
- Tarih, boyut, konum ve tür filtreleri
- Gelişmiş arama, örneğin `düğün ext:mp4;mov size:>500mb dm:thisyear !yedek`
- Hızlı Bakış, Finder'da gösterme, dosyayı listeden başka uygulamaya sürükleme
- Türkçe ve İngilizce arayüz

## Gereksinimler

- macOS 12 veya üstü
- Xcode Komut Satırı Araçları: `xcode-select --install`
- Eklenti için Premiere Pro 13 (2019) veya After Effects 16 (2019) ve üstü

## Kurulum

```bash
git clone https://github.com/bilal-ffx/aninda.git
cd aninda
./build.sh
```

Betik uygulamayı derler, Uygulamalar klasörüne kurar ve açar. Relink eklentisini de aynı anda kurar.

Bütün dosyaları görebilmesi için izin ver: Sistem Ayarları → Gizlilik ve Güvenlik → Tam Disk Erişimi → Anında. Uygulamayı yeniden derlersen bu izni tekrar açman gerekebilir.

> Eklenti imzasız olduğu için kurulum, Adobe'nin `PlayerDebugMode` ayarını açar. Bu ayar Adobe uygulamalarının diğer imzasız CEP eklentilerini de yüklemesine izin verir.

## Kullanım

| Tuş | İşlev |
| --- | --- |
| ⌥ Boşluk | Pencereyi her yerden aç / kapat |
| ↓ | Listeye geç |
| ↩ | Dosyayı aç |
| ⌘↩ | Finder'da göster |
| Boşluk | Hızlı Bakış |
| ⇧⌘K | Ağ paylaşımına bağlan |

Arama komutlarının tamamı uygulamada: Yardım → Arama Sözdizimi. Dil seçimi: Araçlar → Dil.

## Anında Relink (Premiere Pro ve After Effects)

Yalnızca eklentiyi kurmak veya güncellemek için `eklenti-kur.command` dosyasını çalıştır. Panel, dosyaları Anında'nın dizininden bulur, bu yüzden Anında'nın da kurulu olması ve en az bir kez tarama yapması gerekir.

1. Premiere Pro'yu veya After Effects'i yeniden başlat.
2. **Pencere → Uzantılar → Anında Relink** panelini aç. Bazı sürümlerde menü "Uzantılar (Eski)" adıyla görünür.
3. **Çevrimdışı Medyayı Tara**'ya bas.
4. **Bulunanları Bağla**'ya bas.

| İşaret | Anlamı |
| --- | --- |
| ✓ | Bulundu |
| ◆ | Birden fazla aday var, listeden seç |
| ⏏ | Dosya takılı olmayan bir diskte, panel hangi disk olduğunu yazar |
| ✕ | Bulunamadı, satırdaki kutudan elle arayabilirsin |

- Anında kapalıyken de çalışır, son kaydedilen veritabanını okur.
- Yalnızca aynı uzantılı dosyaya bağlar. Farklı uzantıya izin vermek için paneldeki kutuyu işaretle.
- Aynı adlı birden fazla dosya varsa eski klasör yapısına en çok benzeyeni seçer.

## Gizlilik

Dizin bilgisayarında, `~/Library/Application Support/Aninda` klasöründe tutulur. Eklenti uygulamayla yalnızca bu bilgisayardan erişilebilen `127.0.0.1:47321` adresinden konuşur.

## Not

Windows'taki [Everything](https://www.voidtools.com) uygulamasından esinlenildi. voidtools veya Adobe ile bir bağlantısı yoktur.

## Lisans

[MIT](LICENSE)

---

Bilal Garanlı · [bilalgaranli.com](https://bilalgaranli.com)
