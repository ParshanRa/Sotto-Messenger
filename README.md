<div align="center">

<img src="assets/brand/sotto-dark.png" alt="Sotto" width="96" />

# Sotto

**A peer-to-peer messenger with no server in the middle.**
**پیام‌رسان همتا‌به‌همتا، بدون سرور در میان.**

[English](#english) · [فارسی](#فارسی) · [Releases](https://github.com/ParshanRa/Sotto-Messenger/releases)

</div>

---

## English

Sotto is an open-source messenger built on one idea: private communication should not need an intermediary.

There is no central server, no phone number, no email and no registration. Your identity, keys and history live only on your own device.

### The core

- **Hybrid post-quantum encryption** — ML-KEM-768 + X25519, AES-256-GCM and a Double Ratchet, so messages resist both today's interception and tomorrow's quantum machines.
- **Direct connection first** — peers find each other on the local network automatically; over the internet, UDP hole punching opens a direct path through NAT, and a distributed DHT finds peers without any central directory.
- **Blind relays when direct fails** — if a peer is offline or unreachable, encrypted envelopes pass through public relays that see neither the content nor who is talking to whom.
- **No internet, still connected** — Bluetooth and offline mesh carry messages device to device, and a personal bridge you host yourself is another fallback path.

### Status

Sotto is early. It runs on Windows, Android and Linux, groups are unfinished, and there has been no external security audit yet. Feedback on what breaks is the most useful contribution right now.

Licensed under [AGPL-3.0](LICENSE).

---

## فارسی

سوتو پیام‌رسانی متن‌باز است که با یک ایده‌ی ساده ساخته شده: ارتباط خصوصی نباید به واسطه نیاز داشته باشد.

سرور مرکزی وجود ندارد؛ نه شماره تلفنی لازم است، نه ایمیلی و نه ثبت‌نامی. هویت، کلیدها و تاریخچه‌ی گفت‌وگوها فقط روی دستگاه خود کاربر می‌مانند.

### هسته

- **رمزنگاری ترکیبی پساکوانتومی** — ML-KEM-768 و X25519 با AES-256-GCM و Double Ratchet؛ برای مقاوم ماندن در برابر شنود امروز و تهدیدهای کوانتومی فردا.
- **اتصال مستقیم، اول** — در شبکه‌ی محلی همتایان خودکار یکدیگر را پیدا می‌کنند؛ در اینترنت، سوراخ‌کردن NAT ‏(UDP Hole Punching) مسیر مستقیم را باز می‌کند و DHT توزیع‌شده همتایان را بدون هیچ دفتر مرکزی پیدا می‌کند.
- **رله‌های کور، وقتی مستقیم نمی‌شود** — اگر گیرنده آفلاین یا دسترس‌ناپذیر باشد، پاکت‌های رمزنگاری‌شده از رله‌های عمومی می‌گذرند؛ رله نه محتوا را می‌خواند و نه می‌داند فرستنده و گیرنده چه کسانی هستند.
- **بدون اینترنت هم متصل** — بلوتوث و مش آفلاین پیام را دستگاه‌به‌دستگاه می‌رسانند و «بریج شخصی» که خود کاربر میزبانی‌اش می‌کند، مسیر پشتیبان دیگری است.

### وضعیت

سوتو هنوز در ابتدای راه است: روی ویندوز، اندروید و لینوکس اجرا می‌شود، گروه‌ها کامل نشده‌اند و هنوز ممیزی امنیتی خارجی انجام نشده است. مفیدترین کمک در این مرحله، گزارش چیزی است که خراب می‌شود.

مجوز: [AGPL-3.0](LICENSE)
