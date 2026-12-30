# Speed History feedback relay (Cloudflare Worker)

LuCI sayfasındaki **Geri bildirim** butonu bu küçük Cloudflare Worker'a bir form
gönderir; Worker mesajı, tanılama bilgisini ve varsa ekran görüntüsünü Telegram
botu üzerinden geliştiriciye iletir. Kullanıcıdan hesap istenmez, Worker hiçbir
veriyi saklamaz. Bot token'ı ve sohbet kimliği Worker secret'ı olarak tutulur;
bu depoya veya pakete asla girmez.

## 1. Telegram botu

1. Telegram'da [@BotFather](https://t.me/BotFather) ile `/newbot` komutunu
   kullanıp yeni bir bot oluşturun; verdiği **token**'ı not edin.
2. Oluşturduğunuz botla özel sohbeti açıp **Start**'a basın (bota bir mesaj
   gönderin). Feedback'ler bu sohbete düşer.
3. Sohbet kimliğini öğrenmek için (token'ı yerleştirin):

   ```sh
   curl "https://api.telegram.org/bot<TOKEN>/getUpdates"
   ```

   Yanıttaki `message.chat.id` değeri **chat id**'dir (ör. `123456789`).

## 2. Cloudflare'e kurulum

Gerekenler: ücretsiz Cloudflare hesabı, **Account ID** ve
`Workers Scripts: Edit` yetkili bir **API token**
(dash.cloudflare.com → My Profile → API Tokens → Create Token → Custom token).

```sh
cd feedback-worker
npx wrangler secret put TELEGRAM_BOT_TOKEN   # token'ı yapıştırın
npx wrangler secret put TELEGRAM_CHAT_ID     # chat id'yi yapıştırın
npx wrangler deploy
```

Wrangler `CLOUDFLARE_ACCOUNT_ID` ve `CLOUDFLARE_API_TOKEN` ortam değişkenlerini
kullanır. `deploy` çıktısındaki `https://speed-history-feedback.<alt-alan>.workers.dev`
adresini `luci-app-speed-history/luasrc/controller/speed_history.lua` içindeki
`FEEDBACK_URL` değerine yazın (sonuna `/feedback` ekleyin).

## İstek formatı

`POST /feedback`, `multipart/form-data`:

| Alan | Açıklama |
| --- | --- |
| `message` | Zorunlu, en fazla 4000 karakter |
| `diagnostics` | İsteğe bağlı JSON/metin (en fazla 12000 karakter) |
| `screenshot` | İsteğe bağlı JPEG/PNG/WebP (en fazla 4 MB) |
| `image` | İsteğe bağlı JPEG/PNG/WebP (en fazla 4 MB) |
| `version`, `lang` | İsteğe bağlı başlık bilgisi |
| `website` | Honeypot; doluysa istek sessizce yok sayılır |

Saatte/dakikada IP başına 3 istek sınırı vardır (`wrangler.toml` içindeki
`RATE_LIMITER`). Başarılı yanıt `{"ok":true}`; hatalar `{"ok":false,"error":"..."}`
biçimindedir. CORS tüm kaynaklara açıktır çünkü LuCI'ye LAN IP'si veya özel alan
adıyla erişilebilir.

## Test

```sh
node ../scripts/test-feedback-worker.mjs
```
