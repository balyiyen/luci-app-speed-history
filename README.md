# Speed History

🇹🇷 [Türkçe](#turkce) · 🇬🇧 [English](#english)

[![build](https://github.com/balyiyen/luci-app-speed-history/actions/workflows/build.yml/badge.svg)](https://github.com/balyiyen/luci-app-speed-history/actions/workflows/build.yml)

---

<a id="turkce" name="turkce"></a>

**🇹🇷 Türkçe**

**Speed History**, hız testi yapmadan WAN hattının **günün hangi saatinde kaç
Mbps** hıza ulaştığını ve **her LAN cihazının ne kadar hızlı olduğunu** gösteren
küçük bir OpenWrt LuCI uygulamasıdır. WAN ve cihaz başına IPv4 nftables
sayaçlarını saniyede bir örnekler ve router üzerinde sıkıştırılmış bir günlük
geçmiş tutar.

- **.ipk** — OpenWrt 24.10 ve öncesi (`opkg`)
- **.apk** — OpenWrt 25.12 ve sonrası (`apk`)

[![İNDİR .ipk](https://img.shields.io/badge/%C4%B0ND%C4%B0R-.ipk-f0a020?style=for-the-badge)](https://github.com/balyiyen/luci-app-speed-history/releases/latest/download/luci-app-speed-history.ipk)
[![İNDİR .apk](https://img.shields.io/badge/%C4%B0ND%C4%B0R-.apk-27ae60?style=for-the-badge)](https://github.com/balyiyen/luci-app-speed-history/releases/latest/download/luci-app-speed-history.apk)

![Speed History arayüzü](docs/speed-history.jpg)

<img src="docs/speed-history-mobile.jpg" width="260" alt="Mobilde Speed History">

### Ne yapar?

- **Saatlik indirme ve yükleme tepe hızı:** Gün içinde her saat için hattın
  (`pppoe-wan` gibi WAN arayüzünün) gördüğü en yüksek indirme ve yükleme hızını
  ayrı ayrı, saatini ve yüzdesini (%) gösterir. İndirme yüzdesi hat hızına,
  yükleme yüzdesi şimdiye kadar görülen en yüksek yükleme hızına göre hesaplanır.
- **Cihazlar:** Hangi LAN cihazının o gün hangi en yüksek indirme/yükleme hızına
  ulaştığını; cihaz adı, IP ve MAC ile listeler.
- **Günlük özet:** Günün en yüksek indirme/yükleme hızı ve **hat tavanı
  kullanımı**; indirme ve yükleme yüzdeleri aynı kutuda ayrı ayrı gösterilir.
- **Hat hızı ayarı:** VDSL/fiber hattınızın indirme üst hızını sayfadaki **Hat
  hızı (indirme, Mbps)** alanından girebilirsiniz. Boş bırakılırsa (varsayılan) o
  ana kadar görülen en yüksek indirme hızı esas alınır. Yükleme yüzdesi bu
  ayardan bağımsızdır; şimdiye kadar görülen en yüksek yükleme hızına göre
  hesaplanır.
- **Hız testi yapmaz:** Ekstra internet tüketmez, hattı yormaz; yalnızca mevcut
  trafiği sayar.
- **Sade arayüz:** Tek LuCI sayfası (**Hizmetler → Speed History**). Sayfa LuCI
  arayüz diliyle aynı dilde açılır; üstteki 🇹🇷 TR / 🇬🇧 EN butonu hem sayfayı
  hem LuCI menülerini o dile geçirir, böylece sayfada tek dil görünür.
- **Depolama seçimi:** Günlük veriler varsayılan olarak **RAM**'de tutulur
  (1 dakikada bir RAM'e kaydedilir, yeniden başlatmada silinir; flaş aşınması
  olmaz). Sayfadaki **Veri depolama** satırından **Dahili flash (NAND)** (30
  dakikada bir yazılır) veya **USB / harici** (varsayılan 10 dakika, 1–1440 dk
  ayarlanabilir) seçilebilir. USB depolama yoksa veya çıkarılırsa otomatik
  olarak RAM'e düşülür. Saklanan gün sayısı varsayılan 30'dur.
- **Hafif:** Bağımsız çalışır; collectd / `luci-app-statistics` gerektirmez.
- **Güncelleme:** Sayfanın en altındaki butonla yeni sürüm denetlenir ve tek
  tıkla kurulur. İstenirse günde bir otomatik denetim yapılır.
- **Geri bildirim:** Sayfanın altındaki **💬 Geri bildirim** butonuyla hesap
  açmadan geliştiriciye mesaj gönderilir. Sayfanın ekran görüntüsü otomatik
  hazırlanır (önizlemeli, kaldırılabilir); istenirse cihazdan ayrı bir görsel
  eklenir. Tanılama bilgileri (sürüm, router modeli, OpenWrt sürümü, ayarlar,
  son günlük kayıtları) varsayılan olarak eklenir, göndermeden önce kapatılabilir.

### Nasıl ölçer?

- **Hat hızı (indirme/yükleme):** WAN arayüzünün `/proc/net/dev` RX (indirme) ve
  TX (yükleme) byte sayaçları saniyede bir ayrı ayrı okunur; tüm cihazlar ve
  router'ın kendi trafiği dahildir. SQM açıkken de çalışır.
- **Cihaz hızı:** `nftables` üzerinde `inet speed_history` tablosu, `lan_up` /
  `lan_down` dinamik setleri ve `forward` zincirindeki `iifname`/`oifname`
  kuralları ile yalnızca LAN ↔ WAN yönlü IPv4 paketleri cihaz IP'sine göre
  sayılır. Cihaz adları DHCP lease, LuCI host hints ve ARP'den çözülür.
- Her saniye örneklenir; her saat ve cihaz için en yüksek değer ve saati
  saklanır. Değerler byte/sn'den Mbps'ye çevrilir (1 Mbps = 1.000.000 bit/sn).
- Zaman aralığı monotonic saatle alt-saniye hassasiyetinde ölçülür; hız,
  sayaç farkının gerçekten geçen süreye bölünmesiyle hesaplanır. Böylece okuma
  gecikmeleri tepe hızı şişirmez (1.2.0'dan önceki kayıtlar bu hatayı
  içerdiği için geçersiz sayılır).

### Kurulum

1. [Releases](https://github.com/balyiyen/luci-app-speed-history/releases)
   sayfasından sürümünüze uygun dosyayı indirin: `luci-app-speed-history.ipk`
   (24.10 ve öncesi) veya `luci-app-speed-history.apk` (25.12 ve sonrası).
2. Router'a kopyalayıp kurun:

```sh
# OpenWrt 24.10 ve öncesi (opkg)
opkg install /tmp/luci-app-speed-history.ipk

# OpenWrt 25.12 ve sonrası (apk)
apk add --allow-untrusted /tmp/luci-app-speed-history.apk
```

Paket mimariden bağımsızdır (`all`). `luci-base`, `ucode`, `ucode-mod-fs`,
`ucode-mod-uci` ve `curl` bağımlılıkları otomatik kurulur. Router'da standart
`nft` komutu (OpenWrt 22.03+ ile gelen firewall4) bulunmalıdır.
`--allow-untrusted` gerekir çünkü paket OpenWrt'nin resmî anahtarıyla imzalı
değildir.

Alternatif olarak LuCI'de **Sistem → Yazılım → Paketi indir ve yükle** ile de
yükleyebilirsiniz. Kurulumdan sonra **Hizmetler → Speed History** menüsünde
görünür.

### Ayarlar (`/etc/config/speed_history`)

| Seçenek | Varsayılan | Açıklama |
| --- | --- | --- |
| `enabled` | `1` | Toplayıcı servisini açar/kapatır |
| `interface` | *(boş)* | İzlenecek WAN arayüzü; boş = otomatik (varsayılan rota aygıtı, ör. `pppoe-wan`) |
| `lan_interface` | `br-lan` | Cihazların arkasındaki LAN köprüsü |
| `line_speed` | *(boş)* | İndirme hat hızı üst sınırı (Mbps); boş = otomatik, o ana kadar görülen en yüksek indirme hızı |
| `sample_ms` | `1000` | Örnekleme aralığı (ms, 250–10000) |
| `storage` | `ram` | Veri depolama: `ram` (geçici, 1 dk'da bir yazılır), `flash` (dahili NAND, 30 dk'da bir) veya `usb` (harici, varsayılan 10 dk) |
| `usb_flush_seconds` | `600` | `storage=usb` için yazma aralığı (sn, 60–86400; 600 = 10 dk) |
| `retention_days` | `30` | Saklanan gün sayısı (1–3650) |
| `auto_update` | `1` | GitHub Releases günlük denetlenip yeni sürüm otomatik kurulsun mu (`0` = kapalı) |

```sh
# örnek: 100 Mbps VDSL hat
uci set speed_history.main.line_speed='100'
uci commit speed_history
# otomatiğe (görülen en yüksek hız) dönmek için:
uci set speed_history.main.line_speed=''
uci commit speed_history
```

`line_speed` yalnızca indirme yüzdesini ve çubuklarını hesaplar (hat tavanı
kullanımı dahil); gerçek tepe hız SQM, operatör profili gibi etkenlerle daha
düşük kalabilir. Boş bırakılırsa payda olarak kayıtlı geçmişte o ana kadar
görülen en yüksek indirme hızı kullanılır. Yükleme yüzdesi her zaman kayıtlı
geçmişte görülen en yüksek yükleme hızına göre hesaplanır. İndirme ayarı
sayfadaki **Hat hızı (indirme, Mbps)** alanından da yapılabilir.

**Depolama (`storage`):** Günlük dosyalar `YYYY-MM-DD.json` olarak seçilen
dizine yazılır.

- `ram` *(varsayılan)* — `/tmp/speed-history/data/days`; değişiklik oldukça
  60 saniyede bir yazılır, yeniden başlatmada kaybolur. Flaşa yazmadığı için
  aşınma yaratmaz.
- `flash` — `/etc/speed-history/days`; 30 dakikada bir (ve duruşta/gün
  dönümünde) yazılır, yeniden başlatmada korunur.
- `usb` — harici bağlı blok aygıtının (`/dev/sd*`, `/dev/hd*`, ikinci
  `mmcblk*`) bağlama noktası altında `<mount>/speed-history/days`; varsayılan
  10 dakikada bir, `usb_flush_seconds` ile 1–1440 dakika arasında
  ayarlanabilir. USB depolama bulunamazsa veya çıkarılırsa veriler RAM'e
  (1 dk aralıkla) yazılır; cihaz geri takıldığında eksik gün dosyaları USB'ye
  kopyalanır.

Depolamayı sayfadaki **Veri depolama** alanından değiştirmek en kolayıdır:
ayar kaydedilirken servis durdurulur, mevcut gün dosyaları yeni depolamaya
taşınır ve servis yeniden başlatılır. `uci` ile değiştirirseniz servisi
yeniden başlatmanız gerekir:

```sh
uci set speed_history.main.storage='flash'   # ram | flash | usb
uci set speed_history.main.usb_flush_seconds='900'   # USB için 15 dk
uci commit speed_history
/etc/init.d/speed_history restart
```

### Güncelleme

- **Elle:** Sayfanın en altındaki **Güncellemeyi denetle** butonu GitHub
  Releases'teki en son kararlı sürümü denetler. Yeni sürüm varsa buton
  **sürüme güncelle** olur; onaydan sonra paket (`.ipk` / `.apk`) indirilip
  `opkg` / `apk` ile kurulur ve servis yeniden başlatılır.
- **Otomatik:** `auto_update` açıkken toplayıcı WAN geldikten kısa süre sonra
  ve sonra günde bir kez GitHub Releases'i denetler; yeni sürümü arka planda
  kurar. Başarısız denemeler 6 saatte bir yinelenir. Günlük denetim
  `/tmp/speed-history/auto-update.ok`, sonuç günlüğü
  `/tmp/speed-history/auto-update.log` dosyasındadır. Sayfadaki **Otomatik
  güncelleme (günlük)** kutusuyla açılıp kapatılabilir.
- Güncellemelerde `/etc/config/speed_history` ayarları ve geçmiş korunur.
  İnternet yoksa ya da GitHub'a ulaşılamazsa denetim sessizce başarısız olur,
  mevcut sürüm çalışmaya devam eder.
- **1.2.0 notu:** Ölçüm hatası düzeltildi ve veri şeması `v2` oldu. Eski
  sürümlerin hatalı `v1` gün dosyaları ilk kurulumda
  `/etc/speed-history/archive-1.1.0/` klasörüne taşınır; geçmiş temiz başlar
  ve yeni varsayılan depolama RAM olur.
- **1.3.0 notu:** Anonim geri bildirim butonu eklendi (metin + ekran görüntüsü
  + isteğe bağlı görsel). Ekran görüntüsü için pakete [html-to-image](https://github.com/bubkoo/html-to-image)
  (MIT) dahil edildi; kurulu boyut bu yüzden ~150 KB'den ~540 KB'ye çıkar
  (indirilen `.ipk` sıkıştırılmış olarak ~160 KB).
- **1.4.0 notu:** Hat tavanı kullanımı kutusunda indirme ve yükleme yüzdeleri
  aynı kutuda ayrı ayrı gösterilir. Yükleme yüzdeleri artık hat hızı yerine
  görülen en yüksek yükleme hızına göre hesaplanır; saatlik bölüm başlığı ve
  açıklamaları indirme/yükleme ayrımını netleştirir.

### Geri bildirim

![Geri bildirim penceresi](docs/speed-history-feedback.jpg)

- Sayfanın altındaki **💬 Geri bildirim** butonuna basınca bir pencere açılır.
  Pencere açılmadan hemen önce sayfanın ekran görüntüsü arka planda hazırlanır;
  önizlemesini görür, istemezseniz kutusunu kaldırabilirsiniz. **📎 Görsel
  ekle** ile cihazınızdan ikinci bir görsel (PNG/JPG/WebP) eklenebilir.
- **Tanılama bilgilerini ekle** kutusu varsayılan olarak işaretlidir; içeriği
  penceredeki *Gönderilecek tanılama bilgileri* bölümünden görebilir, tek
  tıkla kapatabilirsiniz. Tanılama; paket sürümünü, router modelini, OpenWrt
  sürümünü, ayarları, depolama/toplayıcı durumunu ve son Speed History
  günlük kayıtlarını içerir. Şifre, token, cihaz adı veya istemci IP'si içermez.
- **Hesap gerekmez:** Mesajınız tarayıcıdan doğrudan depodaki
  [`feedback-worker/`](feedback-worker/) Cloudflare Worker'ına gider; Worker
  mesajı, tanılamayı ve görselleri Telegram botu üzerinden geliştiriciye
  iletir. Worker hiçbir veriyi saklamaz; Telegram bot token'ı Worker secret'ı
  olarak tutulur ve pakette/depoda bulunmaz. Gönderim isteğe bağlıdır;
  butonu hiç kullanmazsanız router'dan dışarıya veri çıkmaz.
- **Gizlilik:** Ekran görüntüsü sayfada görünen cihaz adları/IP'leri gibi
  bilgileri içerebilir; göndermeden önce önizlemeye bakın. İstemezseniz
  ekran görüntüsü kutusunu kaldırın veya o kısmı kapatıp gönderin.
- **Kendi Worker'ınız:** Kendi Cloudflare hesabınızda kurmak için
  [`feedback-worker/README.md`](feedback-worker/README.md) adımlarını izleyin
  ve çıkan adresi `luci-app-speed-history/luasrc/controller/speed_history.lua`
  içindeki `FEEDBACK_URL` değerine yazın. `FEEDBACK_URL` boşken buton sayfada
  görünmez.

### Sınırlamalar

- **Cihaz bazlı sayaçlar IPv4 içindir.** IPv6 trafiği yalnızca WAN hızında
  görünür.
- Cihaz sayaçları yönlendirilen paketlerin `nftables` `forward` zincirinden
  geçmesine dayanır. **Yazılım/donanım flow offloading kapalı olmalıdır**
  (OpenWrt varsayılanı kapalıdır). Açıksa WAN hızı yine çalışır; cihaz
  listesi eksik/boş kalabilir.
- **Router'ın kendi trafiği** (güncellemeler, VPN, router üzerindeki indirmeler)
  yalnızca WAN hızında sayılır; cihaz listesinde görünmez.
- VPN/tünel kullanan cihazların hızı tünelden geçen trafik olarak ölçülür.
- Değerler 1 saniyelik örneklerin en yükseğidir. WAN ve cihaz sayaçları ayrı
  okunduğu için aynı anda bir cihazın tepe değeri WAN tepe değerinden birkaç
  puan yüksek çıkabilir.
- Geçmiş yalnızca router'da tutulur; siz **Geri bildirim** göndermedikçe
  dışarıya veri çıkmaz. Gönderirseniz mesaj, tanılama ve görseller Cloudflare
  Worker üzerinden Telegram'a iletilir.

### Kaldırma (iz bırakmadan)

`Sistem → Yazılım` listesinden **Kaldır** ya da:

```sh
opkg remove luci-app-speed-history
# veya
apk del luci-app-speed-history
```

Servis durdurulur, `inet speed_history` nftables tablosu silinir;
`/etc/config/speed_history`, `/etc/speed-history` verileri ve paket dosyaları
kaldırılır. Güncellemelerde ayarlar ve geçmiş korunur.

> Paket `luci-app-statistics` / collectd'den bağımsızdır; onu kurmaz ve mevcut
> ayarlarına dokunmaz.

### Geliştirme

Depo kökü bir OpenWrt feed'i olarak kullanılabilir:

```sh
echo "src-git speed_history https://github.com/balyiyen/luci-app-speed-history.git" >> feeds.conf.default
./scripts/feeds update speed_history && ./scripts/feeds install luci-app-speed-history
make menuconfig   # LuCI → Applications → luci-app-speed-history
```

SDK olmadan yerel `.ipk` üretmek için (OpenWrt 24.10+ `opkg`):

```sh
python scripts/build-ipk.py   # → dist/luci-app-speed-history.ipk
```

GitHub Actions her push'ta ipk (24.10) ve apk (25.12) üretir; `v*` etiketinde
Releases'e ekler.

Geri bildirim Worker'ının testleri (Telegram çağrıları taklit edilir):

```sh
node scripts/test-feedback-worker.mjs
```

### Lisans

MIT — ayrıntılar [LICENSE](LICENSE). Pakete dahil
[html-to-image](https://github.com/bubkoo/html-to-image) kütüphanesi de MIT
lisanslıdır (`html-to-image.LICENSE.txt`).

---

<a id="english" name="english"></a>

**🇬🇧 English**

**Speed History** is a small LuCI app for OpenWrt that shows, without running a
speed test, **which hour of the day reached how many Mbps** on the WAN line and
**how fast each LAN device got**. It samples WAN and per-IPv4 nftables counters
every second and keeps a compact daily history on the router.

- **.ipk** — OpenWrt 24.10 and older (`opkg`)
- **.apk** — OpenWrt 25.12 and newer (`apk`)

[![Download .ipk](https://img.shields.io/badge/Download-.ipk-f0a020?style=for-the-badge)](https://github.com/balyiyen/luci-app-speed-history/releases/latest/download/luci-app-speed-history.ipk)
[![Download .apk](https://img.shields.io/badge/Download-.apk-27ae60?style=for-the-badge)](https://github.com/balyiyen/luci-app-speed-history/releases/latest/download/luci-app-speed-history.apk)

![Speed History interface](docs/speed-history-en.jpg)

<img src="docs/speed-history-mobile-en.jpg" width="260" alt="Speed History on mobile">

### What it does

- **Hourly download and upload peak speed:** For each hour of the day, shows the
  highest download and upload speed seen on the WAN interface (e.g. `pppoe-wan`)
  separately, when it happened and its percentage (%). Download % is relative to
  the line speed; upload % is relative to the highest upload speed seen so far.
- **Devices:** Lists which LAN device reached which peak download/upload speed
  that day, with its name, IP and MAC.
- **Daily summary:** The day's peak download/upload and **line cap usage**;
  download and upload percentages are shown separately in the same box.
- **Line speed setting:** Enter your line's download cap (e.g. VDSL) in the
  **Line speed (download, Mbps)** field on the page. If left empty (default),
  the highest download speed seen so far is used. The upload percentage is
  independent of this setting and uses the highest upload speed seen so far.
- **No speed tests:** It never generates test traffic or uses extra data; it
  only counts traffic that is already flowing.
- **Simple UI:** A single LuCI page (**Services → Speed History**). The page
  opens in the LuCI interface language; the 🇹🇷 TR / 🇬🇧 EN buttons at the top
  switch both the page and the LuCI menus to that language, so only one
  language is shown at a time.
- **Storage choice:** Daily data is kept in **RAM** by default (saved to RAM
  every 1 minute, lost on reboot; no flash wear). The **Data storage** row on
  the page can switch to **Internal flash (NAND)** (written every 30 minutes)
  or **USB / external** (default every 10 minutes, adjustable 1–1440 min). If
  no USB storage is present or it is removed, data automatically falls back to
  RAM. History is kept for 30 days by default.
- **Lightweight:** Standalone; does not need collectd / `luci-app-statistics`.
- **Updates:** The button at the bottom of the page checks for a new release
  and installs it in one click. A daily automatic check can be enabled too.
- **Feedback:** The **💬 Feedback** button at the bottom of the page sends a
  message to the maintainer without any account. A screenshot of the page is
  prepared automatically (previewed, removable); an extra image from your
  device can be attached optionally. Diagnostics (version, router model,
  OpenWrt release, settings, recent logs) are included by default and can be
  turned off before sending.

### How it measures

- **Line speed (download/upload):** Reads the WAN interface's `/proc/net/dev` RX
  (download) and TX (upload) byte counters separately once per second; all
  devices and the router's own traffic are included. Works with SQM enabled.
- **Device speed:** An `nftables` table `inet speed_history` with dynamic sets
  `lan_up` / `lan_down` and `iifname`/`oifname` rules in the `forward` chain
  counts only LAN ↔ WAN IPv4 packets per device IP. Device names come from DHCP
  leases, LuCI host hints and ARP.
- Sampled every second; the highest value and its time are kept per hour and
  per device. Byte/s is converted to Mbps (1 Mbps = 1,000,000 bit/s).
- Intervals are measured with a monotonic clock at sub-second precision; a
  rate is the counter delta divided by the time that actually elapsed, so
  read delays do not inflate peaks (pre-1.2.0 records had that bug and are
  treated as invalid).

### Install

1. Grab `luci-app-speed-history.ipk` (24.10 and older) or
   `luci-app-speed-history.apk` (25.12 and newer) from
   [Releases](https://github.com/balyiyen/luci-app-speed-history/releases).
2. Copy it to the router and install:

```sh
# OpenWrt 24.10 and older (opkg)
opkg install /tmp/luci-app-speed-history.ipk

# OpenWrt 25.12 and newer (apk)
apk add --allow-untrusted /tmp/luci-app-speed-history.apk
```

The package is architecture independent (`all`). `luci-base`, `ucode`,
`ucode-mod-fs`, `ucode-mod-uci` and `curl` are pulled in automatically. The
router needs the standard `nft` command (firewall4, included since OpenWrt
22.03). `--allow-untrusted` is required because the package is not signed with
OpenWrt's official key.

You can also upload it from **System → Software → Upload Package** in LuCI.
After installation it appears under **Services → Speed History**.

### Settings (`/etc/config/speed_history`)

| Option | Default | Description |
| --- | --- | --- |
| `enabled` | `1` | Enable/disable the collector service |
| `interface` | *(empty)* | WAN interface to watch; empty = auto (default route device, e.g. `pppoe-wan`) |
| `lan_interface` | `br-lan` | LAN bridge that devices sit behind |
| `line_speed` | *(empty)* | Download line cap in Mbps; empty = auto, highest download seen so far |
| `sample_ms` | `1000` | Sampling interval in ms (250–10000) |
| `storage` | `ram` | Data storage: `ram` (temporary, written every 1 min), `flash` (internal NAND, every 30 min) or `usb` (external, default 10 min) |
| `usb_flush_seconds` | `600` | Write interval for `storage=usb` in seconds (60–86400; 600 = 10 min) |
| `retention_days` | `30` | Days of history kept (1–3650) |
| `auto_update` | `1` | Check GitHub Releases daily and install new versions automatically (`0` = off) |

```sh
# example: 100 Mbps VDSL line
uci set speed_history.main.line_speed='100'
uci commit speed_history
# back to automatic (highest speed seen so far):
uci set speed_history.main.line_speed=''
uci commit speed_history
```

`line_speed` only drives download percentages and bars (including line cap
usage); the real peak may stay lower because of SQM, ISP profiles, etc. When it
is empty, the highest download speed seen so far in the stored history is used
as the line cap. Upload percentages always use the highest upload speed seen in
the stored history as their base. The download setting can be changed from the
**Line speed (download, Mbps)** field on the page.

**Storage (`storage`):** Daily files are written as `YYYY-MM-DD.json` into the
selected directory.

- `ram` *(default)* — `/tmp/speed-history/data/days`; written every 60 seconds
  while there are changes, lost on reboot. No flash wear.
- `flash` — `/etc/speed-history/days`; written every 30 minutes (plus on stop
  and at midnight), kept across reboots.
- `usb` — `<mount>/speed-history/days` on an attached external block device
  (`/dev/sd*`, `/dev/hd*`, secondary `mmcblk*`); default every 10 minutes,
  adjustable from 1 to 1440 minutes via `usb_flush_seconds`. If no USB storage
  is found or it is unplugged, data falls back to RAM (every 1 min); when the
  device returns, missing day files are copied to it.

The easiest way is the **Data storage** row on the page: when you save, the
service is stopped, existing day files are moved to the new storage and the
service is started again. If you change it with `uci`, restart the service:

```sh
uci set speed_history.main.storage='flash'   # ram | flash | usb
uci set speed_history.main.usb_flush_seconds='900'   # 15 min for USB
uci commit speed_history
/etc/init.d/speed_history restart
```

### Updates

- **Manual:** The **Check for updates** button at the bottom of the page asks
  GitHub Releases for the newest stable tag. If a newer version exists the
  button turns into **Update to vX.Y.Z**; after confirmation the package
  (`.ipk` / `.apk`) is downloaded, installed with `opkg` / `apk` and the
  service is restarted.
- **Automatic:** With `auto_update` enabled the collector checks GitHub
  Releases shortly after WAN comes up and then once a day, installing a newer
  release in the background. Failed attempts are retried every 6 hours. The
  daily check is stamped in `/tmp/speed-history/auto-update.ok` and logged to
  `/tmp/speed-history/auto-update.log`. The **Automatic updates (daily)** box
  on the page toggles it.
- Upgrades keep `/etc/config/speed_history` settings and history. If there is
  no internet or GitHub cannot be reached, the check fails quietly and the
  current version keeps running.
- **1.2.0 note:** The measurement bug was fixed and the data schema is now
  `v2`. On the first install, invalid `v1` day files from older versions are
  moved to `/etc/speed-history/archive-1.1.0/`; history starts clean and the
  new default storage is RAM.
- **1.3.0 note:** An anonymous feedback button was added (text + screenshot +
  optional image). [html-to-image](https://github.com/bubkoo/html-to-image)
  (MIT) is bundled for the screenshot capture, so the installed size grows from
  about 150 KB to about 540 KB (the downloaded `.ipk` is about 160 KB
  compressed).
- **1.4.0 note:** The line cap usage box now shows download and upload
  percentages separately in the same box. Upload percentages are now based on
  the highest upload speed seen instead of the line speed; the hourly section
  title and notes clarify the download/upload split.

### Feedback

![Feedback dialog](docs/speed-history-feedback-en.jpg)

- Press **💬 Feedback** at the bottom of the page to open the dialog. A
  screenshot of the page is prepared in the background just before the dialog
  opens; you can preview it and untick the box if you do not want to send it.
  **📎 Attach image** adds a second image (PNG/JPG/WebP) from your device.
- **Include diagnostics** is ticked by default; you can inspect the contents
  under *Diagnostics that will be sent* and turn it off with one click.
  Diagnostics contain the package version, router model, OpenWrt release,
  settings, storage/collector state and the last Speed History log lines. They
  contain no passwords, tokens, device names or client IP addresses.
- **No account:** Your message goes from the browser straight to the Cloudflare
  Worker in [`feedback-worker/`](feedback-worker/); the Worker forwards the
  message, diagnostics and images to the maintainer through a Telegram bot. The
  Worker stores nothing; the bot token lives in a Worker secret and is never
  part of the package or this repository. Sending is optional; if you never
  use the button, nothing leaves your router.
- **Privacy:** The screenshot can contain information visible on the page,
  such as device names/IPs; check the preview before sending. If you prefer,
  untick the screenshot box or close that part of the page before sending.
- **Self-hosting:** To run the relay in your own Cloudflare account follow
  [`feedback-worker/README.md`](feedback-worker/README.md) and put the
  resulting URL into `FEEDBACK_URL` in
  `luci-app-speed-history/luasrc/controller/speed_history.lua`. While
  `FEEDBACK_URL` is empty the button is hidden.

### Limitations

- **Per-device counters are IPv4 only.** IPv6 traffic appears in the WAN speed
  only.
- Device counters rely on forwarded packets passing through the `nftables`
  `forward` chain. **Software/hardware flow offloading must be off** (the
  OpenWrt default). With offloading enabled, WAN speed still works but
  the device list may be empty/incomplete.
- **The router's own traffic** (updates, VPN, downloads on the router) is
  counted in the WAN speed only and does not appear in the device list.
- Devices using a VPN/tunnel are measured by the traffic passing through the
  tunnel.
- Values are the highest 1-second samples. WAN and device counters are read
  separately, so in the same moment a device peak can be a few percent above
  the WAN peak.
- History stays on the router; nothing leaves it unless you send **Feedback**.
  When you do, the message, diagnostics and images are relayed to Telegram via
  a Cloudflare Worker.

### Uninstall (no leftovers)

Use **Remove** in `System → Software`, or:

```sh
opkg remove luci-app-speed-history
# or
apk del luci-app-speed-history
```

The service is stopped, the `inet speed_history` nftables table is removed, and
`/etc/config/speed_history`, `/etc/speed-history` data and package files are
deleted. Settings and history survive upgrades.

> This package is independent of `luci-app-statistics` / collectd; it does not
> install it or touch its configuration.

### Development

The repository root works as an OpenWrt feed:

```sh
echo "src-git speed_history https://github.com/balyiyen/luci-app-speed-history.git" >> feeds.conf.default
./scripts/feeds update speed_history && ./scripts/feeds install luci-app-speed-history
make menuconfig   # LuCI → Applications → luci-app-speed-history
```

To build a local `.ipk` without the SDK (OpenWrt 24.10+ `opkg`):

```sh
python scripts/build-ipk.py   # → dist/luci-app-speed-history.ipk
```

GitHub Actions builds an ipk (24.10) and an apk (25.12) on every push and
attaches them to Releases on `v*` tags.

Tests for the feedback Worker (Telegram calls are mocked):

```sh
node scripts/test-feedback-worker.mjs
```

### Licence

MIT — see [LICENSE](LICENSE). The bundled
[html-to-image](https://github.com/bubkoo/html-to-image) library is MIT
licensed too (`html-to-image.LICENSE.txt`).

---

💬 [Telegram](https://t.me/yeb_dbm)

> Vibecoding ile yapıldı · Built with vibecoding.
