<p align="center"><img src="assets/branding/nirang-mark.svg" width="96" alt="niraN"></p>

# niraN · Windows

A Windows VPN service app with managed servers, Xray, sing-box, Aether/Psiphon,
and a Clear Lens interface. Part of the **nira** family, alongside [niraNG for Android](https://github.com/bardia-us/niraNG).

[Download latest release](https://github.com/bardia-us/niraN/releases/latest) ·
[Report an issue](https://github.com/bardia-us/niraN/issues)

## فارسی

**نیرا یک سرویس VPN با سرورهای آماده و اشتراک مدیریت‌شده است؛ کلاینت عمومی برای واردکردن کانفیگ یا ساب شخصی نیست.** پس از تأیید دسترسی، سرورهای سرویس در برنامه دریافت می‌شوند. بخش Aether امکان ساخت اتصال شخصیِ جداگانه را هم دارد.

نیرا ویندوز؛ مدیریت کانفیگ و ساب، اتصال با Xray و رابط شیشه‌ای با تم روشن و تاریک.

### نصب و استفاده

- **Setup** برای نصب یا آپدیت با حفظ تنظیمات و اطلاعات موجود.
- **Portable ZIP** بدون نصب؛ کل پوشه را استخراج کنید و `niraN.exe` را اجرا کنید. فایل اجرایی را از DLLها و پوشهٔ `data` جدا نکنید.
- فایل‌های این انتشار برای **Windows x64** هستند؛ فایل APK مربوط به [نسخهٔ اندروید](https://github.com/bardia-us/niraNG/releases/latest) است.
- برای عبور ترافیک برنامه‌های سازگار از پراکسی سیستم، **Set System Proxy** را بزنید؛ **Clear System Proxy** آن را برمی‌دارد. **TUN** مسیر جداگانه‌ای برای ترافیک سیستم دارد و ممکن است دسترسی Administrator بخواهد.
- ضربدر پنجره برنامه را به Tray می‌فرستد؛ برای خروج کامل از آیکن کنار ساعت، **Exit** را بزنید.

### امکانات

- **جدید در ۰.۴.۱:** JSON کامل Xray و sing-box با حفظ DNS و مسیریابی، اتر شخصی با پنج حالت، سایفون، اسکن IP و مدیریت کلید؛ تنظیمات ساده و پیشرفته در بخش جداگانهٔ سرورها.
- ثبت مصرف ورودی JSON کامل Xray بدون دوباره‌شماری خروجی‌های زنجیره‌ای؛ مصرف نامعلوم به‌صورت ساختگی صفر نمی‌شود.

- مدیریت ساب و کانفیگ، پینگ واقعی، مرتب‌سازی، لاگ قابل کپی و رابط فارسی/انگلیسی.
- هستهٔ Xray و انتخاب sing-box برای پروتکل‌ها و تنظیمات سازگار؛ SOCKS و HTTP محلی مستقل از System Proxy.
- تنظیمات DNS و Routing، بای‌پس ایران و انتخاب مسیر شبکهٔ محلی.
- تنظیمات TLS/REALITY، انتخاب Fingerprint و ALPN و پشتیبانی Xray از ECH و پین گواهی سازگار.
- چیدمان قابل تغییر Home و نوار شناور قابل قرارگیری در چپ، راست یا پایین.
- نمایش مصرف اندازه‌گیری‌شدهٔ کانفیگ و مجموع روزانه/ماهانه؛ این آمار، مصرف اعلامی سرویس‌دهنده یا کل اینترنت ویندوز نیست.
- **Performance & recovery**: حالت سبک با منوهای مات و بدون Liquid Glass؛ تغییر آن با تأیید و اجرای مجدد اعمال می‌شود. برای سیستم‌هایی که شروع حالت عادی کند است، این گزینه پیشنهاد می‌شود.
- آپدیت داخل برنامه با بررسی اندازه و SHA-256؛ حفاظت DPAPI برای اطلاعات دسترسی و کش ساب.

## English

**nira is a VPN service app with ready-to-use servers and a managed subscription, rather than a general-purpose client for importing your own configurations or subscriptions.** Service servers are delivered after access approval. Aether separately supports personal connection profiles.

### Get started

- **Setup:** install or update while retaining existing settings and data.
- **Portable ZIP:** extract the entire folder and run `niraN.exe`; keep its DLLs and `data` folder together.
- Release packages target **Windows x64**. Android users should use [niraNG](https://github.com/bardia-us/niraNG/releases/latest).
- **Set/Clear System Proxy** controls the Windows proxy setting. **TUN** is a separate system-traffic option and may require Administrator privileges.
- Closing the window minimizes to the system tray; use **Tray → Exit** to quit completely.

### Highlights

- Subscriptions, real-delay tests, server ordering, selectable logs, Persian/English UI and light/dark themes.
- Bundled Xray, optional sing-box for compatible profiles, and independent local SOCKS/HTTP proxies.
- DNS and routing controls, Iran bypass and configurable local-network routing.
- TLS/REALITY profile controls, Fingerprint/ALPN choices, Xray ECH and compatible certificate pinning. Unsupported core/parameter combinations are rejected rather than silently dropping security constraints.
- Customizable Home layout, floating left/right/bottom navigation and measured per-profile, daily and monthly traffic totals.
- Clear Lens glass with animated menus, plus a restart-applied **Performance & recovery** mode with opaque lightweight menus and no Liquid Glass.
- Verified in-app update downloads and DPAPI-protected access credentials/subscription cache.

Normal-mode startup still depends on GPU/driver shader preparation; Performance
mode is the faster alternative. Traffic counters reflect traffic measured by
niraN, not provider billing or all traffic on your computer. Protocol support
depends on the selected core; Hysteria2 requires a compatible sing-box path.

## Security & notices

Download only from this repository's [Releases](https://github.com/bardia-us/niraN/releases)
and compare the provided `SHA256SUMS.txt` when needed. Never share subscription
links, access credentials or private configuration details in public issues.

See [SECURITY.md](SECURITY.md) and [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
Bundled components retain their respective licenses. The local Clear Lens
implementation builds on `liquid_glass_widgets`; optical reference work also
credits `Liquid-Glass-Android` in the shipped notices.


## 0.4.1 multicore profiles
Full Xray/sing-box subscription JSON retains its own DNS/routing. Aether supports MASQUE, WireGuard/WARP, WARP-in-WARP, MASQUE-in-MASQUE and WireGuard-over-MASQUE, with optional Psiphon and per-hop endpoint/key controls. Raw profile APIs, external files and ambiguous ingress graphs are explicitly rejected instead of exposing unsafe listeners. Subscriptions and personal Aether profiles remain separate; profile exports contain settings, never private identity files.

The bundled Xray 26.7.28 and sing-box 1.14.0 are retained. Aether 2.4.0 is rebuilt with HTTPS peer/hostname validation and Windows system roots. Psiphon carries TCP and its core's DNS adaptation; general UDP forwarding through Psiphon is not promised. A local live test confirmed HTTPS through WireGuard-over-MASQUE with and without Psiphon; plain WireGuard passed internal handshake/data validation but HTTP transfer timed out, with cause unresolved. Availability depends on the selected path.

New Windows mixed-profile negotiation requires the minimal API capability update described in [API compatibility](docs/release/0.4.1-api-capability.md). Existing Windows clients without the capability header retain ordinary-link output. No hosting change is made by installing the app.

