# CP-Tunnel Auto & Manager (`cp-mgr`)

اسکریپت نصب خودکار و ابزار مدیریت ساده برای **CP-Tunnel v1.0.2** (سازگار با Ubuntu 22.04 و 24.04).

## امکانات اسکریپت مدیریتی (`cp-mgr`)
* **نمایش وضعیت و مانیتورینگ ترافیک:** نمایش دقیق ترافیک آپلود و دانلود (به `B / KB / MB / GB`)، تعداد استریم‌های فعال، خطاها و پورت‌های تنظیم‌شده.
* **مانیتور زنده ترافیک (`Live Watch`):** نمایش لحظه‌ای سرعت آپلود/دانلود (`KB/s` / `MB/s`) هر ۲ ثانیه.
* **کنترل سرویس:** ری‌استارت، استارت و استاپ سریع `cp-tunnel` و `cp-tunnel-core`.
* **مدیریت مسیرها و پورت‌های پنل:** افزودن خودکار مسیر رندوم یا دلخواه به پنل (مثل `3x-ui`) و حذف مسیرهای قبلی.
* **مدیریت کاربران (در گره خارج):** ساخت، حذف، لیست کاربران و دریافت لینک/JSON.
* **بررسی لاگ و وضعیت گواهی SSL.**

---

## نصب سریع فقط اسکریپت مدیریتی روی سرورهای فعلی
روی هر دو سرور (ایران و خارج) دستور زیر را در ترمینال اجرا کنید:

```bash
curl -fsSL https://raw.githubusercontent.com/erfan22011/CP-Tunnel-Auto/main/cp-manager.sh | sudo tee /usr/local/bin/cp-mgr >/dev/null && sudo chmod +x /usr/local/bin/cp-mgr && sudo cp-mgr
```

پس از نصب، هر زمان فقط با دستور زیر منو باز می‌شود:
```bash
sudo cp-mgr
```

یا دستورات سریع:
```bash
sudo cp-mgr status   # نمایش وضعیت و ترافیک آپلود/دانلود
sudo cp-mgr watch    # مانیتورینگ زنده ترافیک
sudo cp-mgr restart  # ری‌استارت سرویس‌های تانل
sudo cp-mgr logs     # نمایش لاگ‌های اخیر
```

---

## نصب خودکار روی سرورهای جدید
این اسکریپت بستهٔ رسمی امضاشدهٔ `CP-Tunnel v1.0.2` را با بررسی امضا و هش دریافت کرده، باگ `systemd 249` روی Ubuntu 22.04 را به‌صورت خودکار اصلاح می‌کند، گواهی Let's Encrypt می‌گیرد و `cp-mgr` را نصب می‌نماید:

```bash
curl -fsSL https://raw.githubusercontent.com/erfan22011/CP-Tunnel-Auto/main/auto-install.sh -o auto-install.sh && sudo bash auto-install.sh
```
