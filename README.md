<div align="center">

<img src="assets/brand/sotto-dark.png" alt="Sotto Messenger" width="112" />

# Sotto Messenger — پیام‌رسان سوتو

**Zero-Server, Post-Quantum, Multi-Path P2P Messenger for Windows, Android & Linux**  
**پیام‌رسان غیرمتمرکز، پساکوانتومی و چندمسیره برای ویندوز، اندروید و لینوکس**

[![Version](https://img.shields.io/badge/version-1.0.1-1F4D3A?style=flat-square)](https://github.com/ParshanRa/Sotto-Messenger/releases/latest)
[![Platforms](https://img.shields.io/badge/platforms-Windows%20%7C%20Android%20%7C%20Linux-171512?style=flat-square)](#)
[![License: AGPL v3](https://img.shields.io/badge/license-AGPL--3.0-1F4D3A?style=flat-square)](LICENSE)
[![Encryption](https://img.shields.io/badge/encryption-ML--KEM--768%20%2B%20X25519%20%2B%20AES--256--GCM-2E5A74?style=flat-square)](#)

[English](#-english) • [فارسی](#-فارسی)

</div>

---

## 🇬🇧 English

### Overview
**Sotto** is a native, lightweight, serverless peer-to-peer messenger built for **Windows (x64 & ARM64)**, **Android (3-ABI native)**, and **Linux**. Designed for resilience and privacy, Sotto requires **no phone number, no email, no account registration, and no central server**—your identity, keys, and chat history stay strictly on your own devices.

---

### ✨ What Makes Sotto Stand Out

- **Hybrid Post-Quantum End-to-End Encryption (PC4: X25519 + ML-KEM-768 + Double Ratchet)**
  - Messages are not merely classically encrypted: Sotto combines **X25519 (RFC 7748)** and **ML-KEM-768 (NIST FIPS 203)** with **AES-256-GCM** and a **Double Ratchet** (including periodic post-quantum re-encapsulation every 20 messages) to defend against both live interception and *Harvest Now, Decrypt Later* attacks.
  - Validated in 45 automated self-tests against official **RFC 7748** (X25519), **NIST FIPS 202** (SHA3-256), and **NIST FIPS 203** (ML-KEM-768) Known-Answer Test vectors.
  - **Anti-Downgrade Lock & Persistent Anti-Replay Guard:** Once a peer negotiates PC4, legacy fallback is permanently rejected; legacy PC3 packets are guarded by a disk-persisted SHA-256 replay cache.
  - **Constant-Time Arithmetic Note:** X25519 uses branchless radix-2¹⁶ field arithmetic and ML-KEM-768 uses branchless Fujisaki-Okamoto implicit rejection; because Sotto runs on managed JIT runtimes (`.NET Framework 4.8` / `Kotlin ART`) to remain a lightweight single-file binary, hardware microarchitectural constant-time execution cannot be formally guaranteed without native C/Rust bindings.
- **Truly Serverless (Zero Central Servers) with Resilient Multi-Path Fallbacks**
  - No phone number, no email, no cloud database, and no central metadata server.
  - **Local Wi-Fi / LAN Auto-Discovery:** Automatically finds nearby peers on the same network for instant, zero-internet messaging and calls.
  - **Direct Internet P2P:** Live 14-bit PoW & XEd25519 signed-presence DHT with `/24` subnet-quorum ranking, reliable UDP hole-punching, and multi-port probing across NAT/CGNAT. (**Transparent DHT Limitation:** Because public DHTs are permissionless without a central CA, absolute Sybil immunity is not mathematically possible; for maximum Sybil and metadata resistance, disable DHT in Settings and use a self-hosted `SottoBridge` or direct LAN/IP.)
  - **Offline Bluetooth Mesh & Friend-Assisted Blind Mesh:** Exchange messages without Wi-Fi or mobile data, with strict **explicit-add-only** protection so strangers cannot auto-add themselves.
  - **Optional Personal Bridge (`SottoBridge`):** Authenticated zero-knowledge fallback (`X25519 Challenge-Response`, pre-auth DoS caps, bucket-padded blind relay envelopes, randomized timestamps) for strict CGNAT or offline peers, with automatic chronological sync on reconnect.
- **Emergency Wipe / Duress PIN with Plausible Deniability**
  - If coerced into unlocking the app, entering your secondary **Wipe PIN** on the Lock Screen immediately and **silently** (with zero confirmation dialog) zero-wipes and destroys the entire vault, keys, messages, media, contacts, and preferences, reopening Sotto as a fresh install.
  - **Undetectable on Disk:** Whether a Wipe PIN is configured or not, stored preferences always contain an indistinguishable fixed 64-byte opaque field (`LockAuxHex` / `kAux`)—an adversary inspecting storage cannot even tell if a Wipe PIN exists.
- **Stealth Poetic Wire Format (RamzNegar Native Module)**
  - Sotto's entire post-quantum cryptographic core (`ML-KEM-768 + X25519 + Double Ratchet + AES-256-GCM`) is **100% open-source and auditable**. On top of the already-encrypted envelope, official release binaries include the proprietary native **RamzNegar** camouflage module that dresses ciphertext into natural Persian poetic lines on the wire. Community builds compiled from source use standard compact envelopes and remain 100% interoperable with official releases.
- **Hardware-Backed Local Vault Security & True Hard Delete (Zero-Wipe & No Tombstone)**
  - Local vault keys are sealed inside **Android Keystore** / **Windows DPAPI** with atomic writes, `allowBackup="false"`, and **fail-closed** protection (a corrupted or tampered key never overwrites the vault).
  - **Biometric Unlock (Fingerprint / Face)** alongside a salted PBKDF2 App Lock PIN with progressive attempt lockout.
  - Media files are stored encrypted at rest; deleting a message ("Delete for me" / "Delete for everyone") or contact **completely erases** the record and zero-wipes its media file—leaving zero empty placeholders and no *"This message was deleted"* tombstone.
- **Direct, Frictionless Contact Pairing (Even Offline or Over Sound)**
  - Add contacts directly via **128-bit one-time burn-token Short IDs (`SOT-ID`)** bound to the peer's public key (anti-MITM), **QR Code scan**, **Nearby Wi-Fi Radar**, or **Acoustic Sound Chime** (live speaker/mic or WAV).
  - Contact cards carry **XEd25519** proof-of-possession signatures, and any contact key change triggers a mandatory warning that **blocks outgoing sends** until the user verifies **4-Word Safety Words** and acknowledges the change (first-connect verification remains optional).
- **Complete Modern Messaging Experience**
  - **Direct Encrypted Voice Calls**, interactive scrubbable voice messages with slide-up recording lock, **pre-send Photo Editor (Marker, Zoom, Crop)**, photo-with-reply, multi-select bulk actions, Telegram-style smart auto-scroll, fullscreen photo & avatar viewer with Save, accurate Online / Last Seen, typing indicators, 4-stage delivery/read ticks, native background notifications, and **full bilingual Editorial UI (English LTR & Persian RTL)** with 5 themes.

---

### 🚀 Downloads & Quick Start

1. Download the binary for your platform from the **[Releases](https://github.com/ParshanRa/Sotto-Messenger/releases)** page:
   - **Windows (x64):** `Sotto-win-x64.exe` (Windows 10/11 64-bit)
   - **Windows (ARM64):** `Sotto-win-arm64.exe` (Windows 11 ARM64 / Snapdragon)
   - **Android (64-bit Modern — Recommended):** `Sotto-arm64-v8a.apk`
   - **Android (32-bit Legacy):** `Sotto-armeabi-v7a.apk`
   - **Android (Universal):** `Sotto-universal.apk`
   - **Linux (x64 & ARM64 — Node.js 18+):** `Sotto-linux.tar.gz` (extract and run `./install-linux.sh` or `./sotto.sh`)
   - **Optional Personal Bridge:** `SottoBridge-win-x64.exe`, `SottoBridge-win-arm64.exe`, or `sotto-bridge.mjs` inside `Sotto-linux.tar.gz`
2. Choose a display name and add contacts via **QR Code / Short ID**, **One-Time Burn Code**, **Nearby Wi-Fi**, or **Sound Chime**.

> **Note on Android Signing Key Rotation:** Release `v1.0.0` is signed with a dedicated production keystore (`sotto-release.jks`). If upgrading from an older development build, uninstall the previous APK once before installing this release.

---

### 🛠️ Building from Source
- **Windows:** `.\tools\build_windows.ps1` — builds x64 & ARM64 executables (`Sotto` + `SottoBridge`) and runs 45 automated self-tests.
- **Android:** `.\tools\build_android.ps1` — builds and signs 3-ABI split APKs (`arm64-v8a`, `armeabi-v7a`, `universal`) using `android\keystore.properties` or `$env:OBSIDIAN_KEYSTORE_PASS`.
- **Linux:** `.\tools\build_linux.ps1` — validates and packages `dist\Sotto-linux.tar.gz`.

---

### 📜 License
Sotto Messenger's open-source core is licensed under the **[GNU Affero General Public License v3.0 (AGPL-3.0)](LICENSE)**. Commercial / white-label licensing is available separately. The proprietary native RamzNegar poetic camouflage module distributed in official release binaries is not covered by AGPL-3.0.

### ⚖️ Legal Disclaimer & Responsible Use
**Sotto Messenger** is an independent privacy and peer-to-peer communication tool provided **"as is"**, without warranty of any kind. Users are solely responsible for ensuring that their download, installation, and use of this software—including its encryption and networking capabilities—comply with all applicable local, national, and international laws and regulations in their jurisdiction. The authors and maintainers accept no liability for any misuse, unlawful activity, or legal consequences arising from the use of this software.

---

<div dir="rtl">

## 🇮🇷 فارسی

### معرفی
**سوتو (Sotto)** یک پیام‌رسان بومی، سبک و کاملاً غیرمتمرکز (P2P) برای **ویندوز (x64 و ARM64)**، **اندروید (نسخه‌های مجزای پردازنده)** و **لینوکس** است. سوتو بدون نیاز به **شماره تلفن، ایمیل، ساخت حساب کاربری یا سرور مرکزی** کار می‌کند؛ هویت، کلیدهای رمزنگاری و تاریخچه گفتگوهای شما صرفاً روی دستگاه خودتان نگهداری می‌شود.

---

### ✨ ویژگی‌های منحصربه‌فرد سوتو

- **رمزنگاری هیبریدی پساکوانتومی واقعی (PC4: X25519 + ML-KEM-768 + Double Ratchet)**
  - پیام‌ها فقط رمزنگاری عادی نیستند؛ با ترکیب **X25519 (RFC 7748)** و **ML-KEM-768 (استاندارد NIST FIPS 203)** همراه با **AES-256-GCM** و چرخش کلید دوره‌ای (**Double Ratchet + PQ Rekey** هر ۲۰ پیام)، حتی در برابر استراق‌سمع امروز و رمزگشایی آینده (*Harvest Now, Decrypt Later*) مقاوم‌اند.
  - اعتبارسنجی‌شده در ۴۵ سلف‌تست خودکار با بردارهای رسمی **RFC 7748**، **NIST FIPS 202** و **NIST FIPS 203**، همراه با قفل ضد دانگرید و کش ضدبازپخش دائمی.
  - **توضیح شفاف درباره زمان ثابت (Constant-Time):** پیاده‌سازی X25519 از حساب میدانی بدون شاخه (radix-2¹⁶) و ML-KEM-768 از رد ضمنی بدون شاخه استفاده می‌کند؛ با این حال به دلیل اجرا روی محیط‌های managed/JIT (`.NET Framework 4.8` و `Kotlin ART`) جهت حفظ باینری تک‌فایل سبک، تضمین سخت‌افزاری Constant-Time در سطح CPU بدون کتابخانه بومی C/Rust ممکن نیست.
- **کاملاً بدون سرور مرکزی (Serverless P2P) با چندین مسیر پشتیبان برای شرایط محدودیت و قطعی**
  - بدون شماره تلفن، بدون ایمیل، بدون ثبت‌نام و بدون هیچ سرور مرکزی برای ذخیرهٔ پیام‌ها یا متادیتا.
  - **رادار شبکهٔ محلی (Wi-Fi / LAN):** شناسایی آنی دستگاه‌های هم‌شبکه برای پیام و تماس بدون نیاز به اینترنت.
  - **اتصال مستقیم اینترنتی (P2P):** عبور از NAT با UDP قابل‌اطمینان، پویش چندپورتی و DHT مقاوم‌شده در برابر Sybil (اثبات کار ۱۴ بیتی، سقف IP/زیرشبکه، رکورد حضور امضاشده با XEd25519 و رتبه‌بندی اکثریت زیرشبکه `/24`). **محدودیت ذاتی:** در شبکه‌های DHT عمومی بدون مرجع مرکزی، مصونیت مطلق در برابر Sybil ممکن نیست؛ برای حداکثر مقاومت می‌توانید DHT را خاموش کرده و از گرهٔ شخصی (`SottoBridge`) یا شبکهٔ محلی استفاده کنید.
  - **مش بلوتوث آفلاین، مش کور با کمک دوستان و گرهٔ شخصی (`SottoBridge`):** مسیرهای پشتیبان بدون دانش (Zero-Knowledge) با احراز مالکیت X25519 برای عبور از CGNAT شدید و تحویل پیام‌های آفلاین با همگام‌سازی خودکار.
- **رمز نابودی اضطراری با انکارپذیری موجه (Duress PIN + Plausible Deniability)**
  - اگر کاربر تحت فشار مجبور به باز کردن برنامه شود، با وارد کردن رمز دوم در صفحهٔ قفل، **بدون هیچ پیام تأییدی** کل گاوصندوق، کلیدها، پیام‌ها، رسانه‌ها، مخاطبین و تنظیمات **صفرنویسی و نابود** می‌شوند و برنامه مثل نصب تازه باز می‌شود.
  - **غیرقابل‌تشخیص روی حافظه:** از روی فایل‌های ذخیره‌شده روی گوشی یا کامپیوتر حتی قابل تشخیص نیست که چنین رمزی تنظیم شده یا نه (فیلد `LockAuxHex` / `kAux` همواره ۶۴ بایت تصادفی و یک‌شکل است).
- **استتار شاعرانهٔ ترافیک روی شبکه (ماژول بومی رمزنگار)**
  - هستهٔ سوتو و تمام لایه‌های رمزنگاری پساکوانتومی (`ML-KEM-768 + X25519 + Double Ratchet + AES-256-GCM`) **۱۰۰٪ متن‌باز و قابل بررسی** هستند. در بیلدهای رسمی، ماژول بومی و اختصاصی **رمزنگار** روی بسته‌های از قبل رمزنگاری‌شده می‌نشیند و آن‌ها را در قالب شعر فارسی روی شبکه منتقل می‌کند. بیلدهای گرفته‌شده از سورس عمومی از قالب استاندارد استفاده می‌کنند و به‌طور کامل با نسخه‌های رسمی سازگارند.
- **امنیت سخت‌افزاری خزانهٔ محلی + حذف واقعی (Zero-Wipe & No Tombstone)**
  - کلید خزانه در اندروید درون **Android Keystore** و در ویندوز درون **DPAPI** قفل می‌شود و در صورت دستکاری کلید، به‌صورت **Fail-Closed** عمل می‌کند و هرگز روی خزانه بازنویسی نمی‌کند (`allowBackup="false"`).
  - **ورود با اثر انگشت / بیومتریک** در کنار رمز ورود PBKDF2 نمک‌دار با محدودیت تلاش.
  - رسانه‌ها به‌صورت رمزنگاری‌شده روی دیسک ذخیره می‌شوند و هنگام حذف پیام یا مخاطب، رکورد و فایل رسانه به‌طور کامل از دیسک پاک و صفرنویسی می‌شود و **هیچ جای خالی یا متن «پیام حذف شد» باقی نمی‌ماند**.
- **افزودن مخاطب بدون واسطه با روش‌های متنوع (حتی با صدا و بدون اینترنت)**
  - معرفی مخاطب از طریق **شناسهٔ کوتاه یک‌بارمصرف با توکن ۱۲۸ بیتی ضد MITM (`SOT-ID`)**، **اسکن QR**، **رادار وای‌فای محلی** و **نغمهٔ صوتی (Acoustic Chime)** — همراه با امضای XEd25519 و **مسدودسازی خودکار ارسال در صورت تغییر کلید مخاطب تا زمان تأیید کلمات ایمنی** (تأیید در اولین اتصال اختیاری است).
- **تجربهٔ کامل یک پیام‌رسان مدرن**
  - تماس صوتی مستقیم رمزنگاری‌شده، پیام صوتی تعاملی با قفل ضبط کشویی، **ویرایشگر عکس پیش از ارسال (ماژیک، زوم و برش)**، ارسال عکس همراه با ریپلای، انتخاب چندتایی پیام‌ها، اسکرول هوشمند به سبک تلگرام، نمایش تمام‌صفحه و ذخیرهٔ عکس‌ها و آواتار، وضعیت آنلاین/آخرین بازدید، تیک‌های چهارمرحله‌ای، اعلان‌های بومی و رابط کاربری دوزبانه (فارسی/انگلیسی) با ۵ پوسته.

---

### 🚀 دانلود و شروع سریع

۱. فایل متناسب با دستگاه خود را از بخش **[Releases](https://github.com/ParshanRa/Sotto-Messenger/releases)** دانلود کنید:
   - **ویندوز ۶۴ بیتی (x64):** `Sotto-win-x64.exe`
   - **ویندوز ARM64 (لپ‌تاپ‌های اسنپدراگون):** `Sotto-win-arm64.exe`
   - **اندروید ۶۴ بیتی (پیشنهادی برای گوشی‌های جدید):** `Sotto-arm64-v8a.apk`
   - **اندروید ۳۲ بیتی (گوشی‌های قدیمی‌تر):** `Sotto-armeabi-v7a.apk`
   - **اندروید جامع (همه پردازنده‌ها):** `Sotto-universal.apk`
   - **لینوکس (x64 و ARM64 — نیازمند Node.js 18+):** `Sotto-linux.tar.gz` (استخراج کرده و `./install-linux.sh` یا `./sotto.sh` را اجرا کنید)
   - **گره شخصی اختیاری (Bridge):** `SottoBridge-win-x64.exe`، `SottoBridge-win-arm64.exe` یا `sotto-bridge.mjs` داخل بسته لینوکس

۲. نام نمایشی خود را بسازید و از بخش **افزودن مخاطب** از طریق کد QR، شناسه کوتاه، کد یک‌بارمصرف، وای‌فای محلی یا نغمهٔ صوتی متصل شوید.

> **نکته برای ارتقا در اندروید:** نسخه `v1.0.0` با کلید امضای اختصاصی جدید (`sotto-release.jks`) امضا شده است. اگر نسخه آزمایشی قبلی را نصب دارید، یک بار آن را حذف کرده و سپس نسخه جدید را نصب کنید.

---

### 📜 مجوز (License)
هستهٔ متن‌باز پیام‌رسان سوتو تحت مجوز **[GNU AGPL-3.0](LICENSE)** منتشر شده است. هرگونه استفادهٔ تجاری یا اختصاصیِ بسته نیازمند دریافت لایسنس تجاری جداگانه است. ماژول بومی و اختصاصی «رمزنگار» در بیلدهای رسمی مشمول AGPL-3.0 نیست.

### ⚖️ سلب مسئولیت و رعایت قوانین
**پیام‌رسان سوتو (Sotto Messenger)** یک ابزار مستقل برای ارتباط همتابه‌همتا و حفظ حریم خصوصی است که «همان‌گونه که هست» (As-Is) و بدون هرگونه ضمانت ارائه می‌شود. مسئولیت کامل نحوهٔ استفاده از این نرم‌افزار، از جمله بهره‌گیری از قابلیت‌های رمزنگاری و شبکه‌ای آن، و نیز **اطمینان از انطباق کامل با قوانین و مقررات کشور و حوزهٔ قضایی محل سکونت کاربر**، منحصراً بر عهدهٔ شخص کاربر است. توسعه‌دهندگان و نگهدارندگان پروژه هیچ‌گونه مسئولیتی در قبال سوءاستفاده، کاربردهای غیرقانونی یا پیامدهای حقوقی ناشی از استفاده از این نرم‌افزار ندارند.

</div>
