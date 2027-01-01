<div align="center">

<img src="assets/brand/sotto-dark.png" alt="Sotto" width="96" />

# Sotto

**A peer-to-peer messenger with no server in the middle.**
**پیام‌رسان همتا‌به‌همتا، بدون سرور در میان.**

[![Version](https://img.shields.io/github/v/release/ParshanRa/Sotto-Messenger?style=flat-square&color=1F4D3A&label=version)](https://github.com/ParshanRa/Sotto-Messenger/releases/latest)
[![Platforms](https://img.shields.io/badge/platforms-Windows%20%7C%20Android%20%7C%20Linux-171512?style=flat-square)](#download)
[![License: AGPL v3](https://img.shields.io/badge/license-AGPL--3.0-1F4D3A?style=flat-square)](LICENSE)
[![Encryption](https://img.shields.io/badge/ML--KEM--768%20%2B%20X25519%20%2B%20AES--256--GCM-post--quantum-2E5A74?style=flat-square)](#the-core)

[![Download](https://img.shields.io/badge/Download-latest%20release-1F4D3A?style=for-the-badge)](https://github.com/ParshanRa/Sotto-Messenger/releases/latest)

[English](#english) · [فارسی](#فارسی)

</div>

---

## English

Sotto is an open-source messenger built on one idea: private communication should not need an intermediary.

There is no central server, no phone number, no email and no registration. Your identity, keys and history live only on your own device — there is no account to create, no cloud copy of your conversations, and no company that can read, sell or hand over what was never theirs.

### The core

- **Hybrid post-quantum encryption** — ML-KEM-768 + X25519 with AES-256-GCM and a Double Ratchet. Messages are protected against interception today and against quantum machines tomorrow, including the "harvest now, decrypt later" attack.
- **Direct connection first** — on a local network, peers find each other automatically. Over the internet, UDP hole punching opens a direct path through NAT, and a distributed DHT finds peers without any central directory. When a direct path exists, nothing stands between the two devices.
- **Blind relays when direct fails** — if a peer is offline or unreachable, encrypted envelopes pass through public relays. A relay sees neither the content nor who is talking to whom; it carries a sealed packet and nothing more.
- **No internet, still connected** — Bluetooth and offline mesh carry messages device to device, and a personal bridge you host yourself is another fallback path for hard networks.

### Download

**[⬇ Download the latest version](https://github.com/ParshanRa/Sotto-Messenger/releases/latest)** — Windows, Android and Linux builds are attached to the latest release. Pick the file for your platform, install it, and you are in: no sign-up, no phone number.

### Status

Sotto is early and moving fast. There has been no external security audit yet, so treat it as a project to test and improve, not a finished product. Feedback on what breaks — and pull requests that fix it — are the most useful contributions right now.

Licensed under [AGPL-3.0](LICENSE).

---

## فارسی

سوتو پیام‌رسانی متن‌باز است که با یک ایده‌ی ساده ساخته شده: ارتباط خصوصی نباید به واسطه نیاز داشته باشد.

سرور مرکزی وجود ندارد؛ نه شماره تلفنی لازم است، نه ایمیلی و نه ثبت‌نامی. هویت، کلیدها و تاریخچه‌ی گفت‌وگوها فقط روی دستگاه خود کاربر می‌مانند؛ حسابی برای ساختن نیست، نسخه‌ی ابری از گفت‌وگوها وجود ندارد و شرکتی نیست که چیزی را بخواند، بفروشد یا تحویل بدهد که اصلاً مال او نبوده است.

### هسته

- **رمزنگاری ترکیبی پساکوانتومی** — ML-KEM-768 و X25519 با AES-256-GCM و Double Ratchet؛ پیام‌ها هم در برابر شنود امروز محافظت می‌شوند، هم در برابر ماشین‌های کوانتومی فردا، از جمله حمله‌ی «امروز جمع کن، فردا رمزگشایی کن».
- **اتصال مستقیم، اول** — در شبکه‌ی محلی همتایان خودکار یکدیگر را پیدا می‌کنند؛ در اینترنت، سوراخ‌کردن NAT ‏(UDP Hole Punching) مسیر مستقیم را باز می‌کند و DHT توزیع‌شده همتایان را بدون هیچ دفتر مرکزی پیدا می‌کند. وقتی مسیر مستقیم هست، هیچ‌چیز میان دو دستگاه نمی‌ایستد.
- **رله‌های کور، وقتی مستقیم نمی‌شود** — اگر گیرنده آفلاین یا دسترس‌ناپذیر باشد، پاکت‌های رمزنگاری‌شده از رله‌های عمومی می‌گذرند؛ رله نه محتوا را می‌خواند و نه می‌داند فرستنده و گیرنده چه کسانی هستند؛ فقط یک پاکت مهرشده را جابه‌جا می‌کند.
- **بدون اینترنت هم متصل** — بلوتوث و مش آفلاین پیام را دستگاه‌به‌دستگاه می‌رسانند و «بریج شخصی» که خود کاربر میزبانی‌اش می‌کند، مسیر پشتیبان دیگری برای شبکه‌های دشوار است.

### دانلود

**[⬇ دانلود آخرین نسخه](https://github.com/ParshanRa/Sotto-Messenger/releases/latest)** — نسخه‌های ویندوز، اندروید و لینوکس به آخرین ریلیز پیوست شده‌اند. فایل پلتفرم خودتان را بگیرید و نصب کنید؛ نه ثبت‌نامی لازم است، نه شماره تلفنی.

### وضعیت

سوتو هنوز در ابتدای راه است و سریع پیش می‌رود. ممیزی امنیتی خارجی هنوز انجام نشده، پس آن را پروژه‌ای برای آزمودن و بهتر کردن بدانید، نه محصولی تمام‌شده. مفیدترین کمک در این مرحله، گزارش چیزی است که خراب می‌شود و پول‌ریکوئستی که درستش می‌کند.

مجوز: [AGPL-3.0](LICENSE)
