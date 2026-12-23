# CamApp — iOS Yerel Ağ Güvenlik Kamerası & NVR

**CamApp**, iOS 15.0+ (TrollStore veya rootless jailbreak / palera1n) bir iPhone'u 7/24 çalışan **yerel ağ IP güvenlik kamerasına ve NVR (kayıt cihazı)** sistemine dönüştüren hafif bir Swift / UIKit uygulamasıdır.

---

## Özellikler

- **Canlı HLS Yayını:** `AVAssetWriter` (`.mpeg4AppleHLS`, fMP4 + H.264) ile düşük gecikmeli canlı akış (`Documents/hls/stream.m3u8`).
- **Tek Kodlayıcılı MP4 Kayıt (`shared`):** HLS kodlayıcısının ürettiği fMP4 parçalarını doğrudan MP4 kayıt dosyalarına yazarak yaklaşık %50 daha az CPU/ısı tüketir. İsteğe bağlı ayrı kodlayıcı (`separate`) modu da desteklenir.
- **Ön / Arka Kamera & Esnek Video Profilleri:** 1080p, 720p, 480p veya 288p çözünürlük, 1–30 FPS, donanım NV12 piksel formatı ve otomatik geri basınç (*backpressure*) koruması.
- **Termal & Pil Dayanıklılığı:** Otomatik ekran karartma (dokununca 20 sn geri gelir), GPU yükünü azaltan otomatik önizleme gizleme, cihaz ısındığında (`serious` / `critical`) otomatik `480p @ 15 FPS` profiline düşüş ve soğuyunca geri dönüş.
- **Otomatik Depolama Yönetimi:** Gün sınırı, GB kotası ve düşük disk alanı (<%10 boş alan) temizliği; çökme sonrası yarım kalan `tmp_*.mp4` kayıtlarının otomatik kurtarılması.
- **Watchdog & Otomatik Kurtarma:** Kare akışı kesilirse üstel geri çekilme (*exponential backoff*) ile kamera oturumu yeniden kurulur; isteğe bağlı LaunchDaemon bekçisi uygulama kapanırsa otomatik yeniden başlatır.
- **Web Kontrol Paneli & Loopback API:** Yalnızca `127.0.0.1:8081` üzerinde çalışan yerleşik HTTP API ve Nginx üzerinden sunulan karanlık temalı tek sayfalık yönetim paneli (**Canlı**, **Kayıtlar**, **Ayarlar**, **Log**).

---

## Proje Yapısı

```text
.
├── Sources/                     # iOS Swift kaynak kodları
│   ├── AppDelegate.swift        # Uygulama yaşam döngüsü, HUD, ekran/önizleme kontrolü
│   ├── CameraManager.swift      # AVCaptureSession, ön/arka kamera, FPS ve watchdog
│   ├── HLSWriter.swift          # Gerçek zamanlı fMP4 HLS segment ve playlist yazıcı
│   ├── FragmentRecorder.swift   # HLS kodlayıcısını paylaşan tek-kodlayıcılı MP4 kayıt
│   ├── SegmentRecorder.swift    # Bağımsız AVAssetWriter MP4 kayıt (separate mod)
│   ├── StorageManager.swift     # Kota, süre ve düşük disk temizliği + tmp kurtarma
│   ├── StatusReporter.swift     # status.json üretimi ve termal koruma
│   ├── ApiServer.swift          # Loopback (127.0.0.1:8081) HTTP API sunucusu
│   ├── Settings.swift           # UserDefaults ayar şeması ve sınır doğrulama
│   ├── SettingsViewController.swift # Cihaz içi ayar ve log ekranı
│   └── Config.swift             # Dizin yolları, tarih biçimleyici ve dönen log yazıcı
├── web/
│   └── index.html               # Tek sayfalık web kontrol paneli
├── deploy/
│   ├── nginx-cam.conf           # Nginx reverse-proxy ve HLS/kayıt sunucu ayarı
│   ├── camapp-watch.sh          # Uygulama bekçi betiği
│   └── com.local.camapp-watch.plist # Rootless LaunchDaemon tanımı
├── .github/workflows/build.yml  # GitHub Actions macOS IPA derleme akışı
├── Info.plist                   # Uygulama paketi tanımı
├── entitlements.plist           # Ad-hoc imzalama izinleri
└── build.sh                     # Xcode projesiz swiftc + ldid IPA derleme betiği
```

---

## Derleme

Uygulama `.xcodeproj` gerektirmeden doğrudan `swiftc` ve `ldid` ile derlenir.

### GitHub Actions ile (Önerilen)
1. GitHub deposunda **Actions → build → Run workflow** adımını çalıştırın.
2. İşlem tamamlandığında `CamApp` artifact'ı içinden `CamApp.ipa` dosyasını indirin.

### macOS Üzerinde Yerel Derleme
```bash
brew install ldid
chmod +x build.sh
./build.sh
```
Derleme çıktıları: `build/CamApp.app` ve `build/CamApp.ipa`.

---

## Cihaz Kurulumu (TrollStore / Rootless JB + Nginx)

1. **Uygulamayı Kurun:** `build/CamApp.ipa` dosyasını TrollStore ile kurun, uygulamayı bir kez açıp kamera izni verin.
2. **Documents Sembolik Bağlantısını Oluşturun:** Uygulama ekranındaki `log=` yolundan (veya `/api/status` içindeki `docRoot` alanından) uygulamanın `Documents` dizinini alıp Nginx'e bağlayın:
   ```sh
   ln -sfn <uygulamanın_Documents_yolu> /var/jb/var/camroot
   ```
3. **Web Panelini Yerleştirin:** `web/index.html` dosyasını `/var/jb/var/www/index.html` konumuna kopyalayın.
   > **Not:** Safari canlı HLS akışını yerleşik olarak oynatır. Chrome, Firefox veya Edge gibi tarayıcılar için `hls.min.js` dosyasını `/var/jb/var/www/hls.min.js` konumuna ekleyin.
4. **Nginx'i Yapılandırın:** `deploy/nginx-cam.conf` dosyasını `/var/jb/etc/nginx/conf.d/cam.conf` olarak kopyalayıp Nginx'i yeniden yükleyin. Ardından yerel ağdan `http://<iphone-ip>:8080` adresine bağlanın.
   > **Güvenlik Notu:** Varsayılan Nginx yapılandırmasında şifre yoktur; yalnızca güvenilir yerel ağda kullanın.
5. **7/24 Bekçi Servisi (İsteğe Bağlı):** Uygulama herhangi bir nedenle kapanırsa 20 saniye içinde otomatik yeniden açılması için:
   ```sh
   cp deploy/camapp-watch.sh /var/jb/usr/local/bin/camapp-watch.sh
   chmod +x /var/jb/usr/local/bin/camapp-watch.sh
   cp deploy/com.local.camapp-watch.plist /var/jb/Library/LaunchDaemons/
   launchctl load -w /var/jb/Library/LaunchDaemons/com.local.camapp-watch.plist
   ```

---

## HTTP API (`/api/*`)

Nginx, `/api/` altındaki istekleri uygulamanın loopback `127.0.0.1:8081` portuna yönlendirir:

| Yöntem | Uç Nokta | Açıklama |
| :--- | :--- | :--- |
| `GET` | `/api/status` | Canlı yayın durumu, FPS, bitrate, kare/drop sayısı, pil, sıcaklık, disk ve son hata |
| `GET` | `/api/settings` | Tüm ayar bölümlerini, geçerli değerleri ve açıklamaları döndürür |
| `POST` | `/api/settings` | Gönderilen ayar anahtarlarını sınır kontrolüyle kaydeder |
| `POST` | `/api/apply` | Değiştirilen ayarları kamera, HLS ve kayıt bileşenlerine uygular |
| `POST` | `/api/reset` | Tüm ayarları varsayılan değerlere sıfırlar |
| `GET` | `/api/recordings?limit=50&offset=0` | Kayıtlı MP4 dosyalarını yenisinden eskiye sayfalı olarak listeler |
| `POST` | `/api/recordings/delete` | `{"names": [...]}` ile seçili kayıtları veya `{"olderThanDays": N}` ile eski kayıtları siler |
| `GET` | `/api/log?n=200` | Uygulama log dosyasının son `n` satırını döndürür (maks. 1000) |
