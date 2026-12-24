# Workspace'ler: kısa tasarım

Tarih: 2026-12-24 · Durum: onaylandı, kodlandı

## Amaç

İş ve şahsi notlar ile görevler birbirine karışmasın, ikisi arasında hızlı geçilsin.

**Kullanıcının kararları**
- Sağ üstte, arşiv butonunun solunda bir workspace butonu.
- Workspace'ler tamamen ayrı: pano, notlar, arama ve arşiv yalnızca açık olanı gösterir.

**Kapsam dışı:** hepsini birlikte gösteren "Tümü" görünümü, workspace başına renk veya tema, eşitleme, parola, aynı anda iki pencere.

**Başarısızlık sayılacak şeyler:** mevcut notların kaybolması, bir şeyin yanlış workspace'e yazılması, açılışın hissedilir şekilde yavaşlaması.

## Yaklaşımlar

1. **Her workspace'e ayrı klasör (seçilen).** Depo (`Store`) bugün zaten tek klasörden okuyor; geçişte başka klasörle yeniden kurulur. Ayrım kendiliğinden tam olur, ekranların çoğu değişmez. Bedeli: geçiş anında her şeyin doğru sırayla kaydedilip yenilenmesi gerekir.
2. **Tek depo, her not ve görevde workspace etiketi.** "Tümü" görünümünü kolaylaştırırdı, ama listeleme, sıralama, arama ve arşivin her yerinde filtre ister. Unutulan bir filtre iş ile şahsiyi karıştırır.
3. **Her workspace'e ayrı pencere.** İkisi yan yana durabilirdi, ama uygulama tek pencere üzerine kurulu (⌃⌥C, Dock, yeniden açma). İstenen butona göre çok daha büyük iş.

Seçim kullanıcıya bırakılmadı; "tamamen ayrı" kararına dayanan önerimdir.

## Veri

- Mevcut veri **taşınmaz**: `~/Library/Application Support/ClayMore/` ilk workspace olarak yerinde kalır.
- Yeni workspace'ler `ClayMore/workspaces/<id>/` altında aynı dosya düzenini kullanır.
- `ClayMore/workspaces.json` sırayı, adları ve son açık olanı tutar. Dosya yoksa tek workspace vardır, adı "Main". Okunamazsa kopyası saklanır ve liste klasörlerden yeniden kurulur.
- Son açık not workspace başına hatırlanır. Yazı boyutu, pencere ve bölme konumu ortaktır.
- Kullanılmayan görsel temizliği her workspace için ayrı, o workspace oturumda ilk kez açılırken çalışır.

## Arayüz

Uygulamanın dili İngilizce, yeni metinler de öyle.

```
            [ Search… ]            [ Work ▾ ] [ archive ]
                                   ✓ Work        ⌘1
                                     Personal    ⌘2
                                     ─────────────────
                                     New Workspace…
                                     Rename "Work"…
                                     Delete "Work"…
```

- Buton açık olanın adını gösterir, uzun ad kısaltılır (en çok 160 pt).
- Menü çubuğunda aynı seçenekleri taşıyan "Workspace" menüsü, ⌘1–⌘9 ile geçiş.
- Yeni workspace adı sorulup hemen açılır. Boş veya zaten kullanılan ad kabul edilmez.
- Not ve kart sağ tık menüsünde **Move to Workspace ▸**. Bugünkü karışık içeriği ayırmak için gerekli. Görseller de birlikte gider; tek workspace varken görünmez.
- Silme onay ister ve klasörü macOS Çöp Sepeti'ne taşır. İlk workspace silinemez, yalnızca adı değişir, çünkü klasörü diğerlerini de içerir.

## Geçiş sırası

1. Açık bir dosya veya onay penceresi varsa geçiş yapılmaz.
2. Açık görev düzenleyici kapatılır (kapanırken kaydeder).
3. Not, not listesi ve pano diske yazılır; bekleyen yazmalar biter.
4. Geri alma geçmişi temizlenir. Yoksa ⌘Z bir şeyi yanlış workspace'e döndürebilir. Silinenler o workspace'in arşivinde durur.
5. Arama temizlenir, arşiv açıksa kapanır.
6. Yeni klasör yüklenir; pano ve not listesi yenilenir, boş bir not açılır (uygulama açılışındaki gibi).

Uygulama son açık workspace ile açılır. Dock'a bırakılan dosyalar açık olana eklenir.

## Taşıma

Önce hedefe yazılır, sonra kaynaktan silinir: arada çökme olursa kayıp değil kopya kalır. ⌘Z taşımayı geri almaz; geri taşımak için aynı menü kullanılır.

## Testler

`Tests/` altına yeni bir `workspaces` takımı:
- eski veri klasörü olduğu gibi ilk workspace olarak açılıyor
- geçişte kaydedilmemiş not ve görev düzenlemesi doğru klasöre yazılıyor
- pano, not, arama ve arşiv diğerinden bir şey göstermiyor
- geçişten sonra ⌘Z hiçbir şeyi değiştirmiyor
- taşıma metni, görselleri ve görev alanlarını koruyor
- yeniden açılışta son workspace geliyor
- bozuk `workspaces.json` veri kaybettirmiyor

Mevcut takımların hepsi geçmeye devam etmeli.

## Yapana bırakılanlar

Butonun çizim ayrıntıları (arşiv butonuyla aynı stil), menü metinlerinin son hali, `Store` içindeki düzenleme.
