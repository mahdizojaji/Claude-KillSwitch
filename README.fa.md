<div dir="rtl">

# کیل‌سوییچ Claude

[English](README.md)

یک کیل‌سوییچ برای Claude روی لینوکس. با یک اسکریپت، کل ترافیک Claude از پروکسی HTTP دلخواه تو رد می‌شود: Claude Desktop، تب Code آن، دستور `claude` در ترمینال و هر پروسه‌ای که این‌ها اجرا کنند. اگر چیزی بخواهد بدون پروکسی به اینترنت وصل شود، فایروال جلویش را می‌گیرد.

پس اگر پروکسی قطع شود، Claude هم قطع می‌شود. ترافیکش هیچ‌وقت سراغ اینترنت مستقیم نمی‌رود.

> این پروژه غیررسمی است و هیچ ارتباطی با Anthropic ندارد.

## نحوه‌ی کار

همه‌چیز بر اساس **پروسه** است. دامنه‌ی مقصد در این قانون‌ها نقشی ندارد.

۱. **پروکسی:** Claude Desktop با `--proxy-server` اجرا می‌شود. برای Claude Code هم `HTTP_PROXY` و `HTTPS_PROXY` در `~/.claude/settings.json` تنظیم می‌شود.

۲. **slice:** Claude و هر پروسه‌ای که اجرا می‌کند داخل یک slice کاربری systemd به اسم `claude.slice` قرار می‌گیرند. کرنل این را خودکار به پروسه‌های فرزند منتقل می‌کند. سه چیز Claude را وارد این slice می‌کنند:
   - یک wrapper در `/usr/local/bin/claude-desktop` برای اجرا از منو و ترمینال
   - چند drop-in در systemd برای scope‌هایی که KDE و GNOME و Chromium برای Claude Desktop می‌سازند (`app-com.anthropic.Claude-*.scope`)
   - یک alias برای دستور `claude`

۳. **فایروال:** یک قانون nftables (`socket cgroupv2`) همه‌ی سوکت‌هایی را که از `claude.slice` ساخته می‌شوند بررسی می‌کند. این سوکت‌ها فقط به loopback و آدرس پروکسی دسترسی دارند. بقیه‌ی اتصال‌ها رد می‌شوند، حتی DNS مستقیم.

قبل از اجرای Claude Desktop، wrapper یک بار قفل را امتحان می‌کند. اگر اتصال مستقیم از داخل slice هنوز کار کند، Claude را اجرا نمی‌کند.

شناسه‌ی کاربر و گروه پروسه‌ها عوض نمی‌شود. برای همین قابلیت‌های دسکتاپ که از xdg-desktop-portal استفاده می‌کنند عادی کار می‌کنند، مثل تم سیستم، پنجره‌ی انتخاب فایل و میان‌برهای سراسری.

## پیش‌نیازها

- لینوکس با **systemd** و **cgroup v2**
- کرنل **5.13** یا جدیدتر و **nftables 1.0** یا جدیدتر
- دستور `curl` و دسترسی root از طریق `sudo` یا `doas` یا `pkexec`
- سشن فعال کاربری که Claude را اجرا می‌کند
- یک پروکسی HTTP، مثلاً پورت HTTP یا mixed در v2rayN، Xray، sing-box یا Clash

| وضعیت | سیستم‌ها |
|---|---|
| ✅ باید کار کند | Arch، Fedora 34 به بعد، Ubuntu 22.04 به بعد، Debian 12 به بعد، openSUSE Tumbleweed و مشابه‌ها، با KDE یا GNOME یا window managerهایی مثل sway و i3 |
| ⛔ اسکریپت بدون هیچ تغییری متوقف می‌شود | بدون systemd (Alpine، Void، Devuan، Gentoo با OpenRC)، cgroup v1 (Ubuntu 20.04، CentOS 7)، کرنل قدیمی‌تر از 5.13 (Debian 11) |
| ⚠️ پوشش داده نمی‌شود و اسکریپت هشدار می‌دهد | Claude Desktop نصب‌شده با Flatpak یا Snap یا AppImage، و Claude Code که IDE اجرایش کند |

این جدول بر اساس پیش‌نیازهای اسکریپت است، نه نتیجه‌ی تست.

### سیستم‌هایی که تست شده

تا الان اسکریپت **فقط روی یک سیستم** تست شده است:

| بخش | نسخه |
|---|---|
| توزیع | Arch Linux |
| کرنل | 7.3.7-arch1-1 |
| systemd | 262 |
| nftables | 1.1.7 |
| دسکتاپ | KDE Plasma 6.8 روی Wayland |
| Claude Desktop | بسته‌ی `claude-desktop` نسخه‌ی 18.57950.2 در Arch (`/usr/bin/claude-desktop`) |
| Claude Code | نسخه‌ی 2.1.195، نصب با installer رسمی (`~/.local/bin/claude`) |
| شل | zsh 5.9 (bash 5.3 هم نصب است) |
| DNS | systemd-resolved |
| قوانین فایروال دیگر | سرویس `iptables.service` (با iptables-nft)، Docker و Incus فعال، `nftables.service` غیرفعال |
| پروکسی | v2rayN با پورت mixed (HTTP و SOCKS) روی `127.0.0.1:10808` |

**هنوز تست نشده**، هرچند ممکن است کار کند:

- توزیع‌های دیگر مثل Debian، Ubuntu، Fedora، openSUSE و بقیه
- ابزارهای مدیریت فایروال مثل **ufw**، **firewalld** یا `nftables.service` فعال
- دسکتاپ GNOME، دسکتاپ‌های دیگر و سشن X11
- بسته‌های دیگر Claude Desktop، و Claude Code نصب‌شده با npm، nvm، Homebrew و غیره
- شل bash یا fish به عنوان شل اصلی
- پروکسی‌های غیر از v2rayN، یا پروکسی روی یک سیستم دیگر

روی سیستمی که در جدول نیست، اول `--dry-run` را اجرا کن و بعد از نصب `--check` را. نتیجه را گزارش بده، چه کار کرد چه نکرد. بخش [مشارکت](#مشارکت) را ببین.

## نصب

```bash
curl -fsSLO https://raw.githubusercontent.com/mahdizojaji/Claude-KillSwitch/main/claude-killswitch.sh
bash claude-killswitch.sh --dry-run http://127.0.0.1:10808   # پیش‌نمایش، بدون تغییر
sudo bash claude-killswitch.sh http://127.0.0.1:10808
```

به جای `http://127.0.0.1:10808` آدرس پروکسی خودت را بگذار. بعد Claude Desktop را کامل ببند (از tray گزینه‌ی Quit)، دوباره از منو بازش کن و یک ترمینال جدید باز کن.

اسکریپت در دو مرحله کار می‌کند:

۱. **بررسی:** Claude Desktop، Claude Code، شل و ابزارهای لازم را پیدا می‌کند. پروکسی را امتحان می‌کند و بررسی می‌کند که کرنل بتواند قانون فایروال را لود کند. در این مرحله هیچ تغییری روی سیستم ایجاد نمی‌شود.
   - اگر یک مورد **اجباری** پیدا نشود، اسکریپت مسیرش را می‌پرسد. اگر جوابی ندهی، بدون هیچ تغییری متوقف می‌شود.
   - اگر یک مورد **اختیاری** پیدا نشود، مثلاً Claude Desktop نصب نباشد، مسیرش را می‌پرسد. با زدن Enter فقط همان بخش رد می‌شود.

۲. **اعمال:** خلاصه‌ی تغییرات را نشان می‌دهد، تأیید می‌گیرد، فایل‌ها را می‌نویسد و در آخر نتیجه را تست می‌کند.

## استفاده

```
sudo bash claude-killswitch.sh [OPTIONS] [HTTP_PROXY]

  HTTP_PROXY       http://HOST:PORT or https://HOST:PORT; asked for when left out
  -n, --dry-run    show what would change; change nothing (no root needed)
  -y, --yes        do not ask for confirmation
  -c, --check      test that the kill switch works now (exit code 1 on failure)
      --uninstall  remove the kill switch, keep the proxy settings
      --no-color   plain output (also NO_COLOR=1)
  -h, --help       full help
```

**عوض کردن پروکسی:** اسکریپت را با پروکسی جدید دوباره اجرا کن. هر بار همه‌ی فایل‌ها از نو نوشته می‌شوند، پس اجرای چندباره مشکلی ایجاد نمی‌کند.

```bash
sudo bash claude-killswitch.sh http://127.0.0.1:2080
```

**بررسی وضعیت:**

```bash
bash claude-killswitch.sh --check
```

این دستور سرویس‌ها و slice را بررسی می‌کند. امتحان می‌کند که اتصال مستقیم بلاک باشد و اتصال از پروکسی جواب بدهد. مشخصات IP خروجی را هم نشان می‌دهد: کشور، شهر، شبکه، و اینکه IP دیتاسنتری است یا خانگی. بررسی می‌کند همه‌ی پروسه‌های Claude داخل slice باشند و تنظیمات درست باشد. اگر موردی FAIL شود، با کد خروج 1 تمام می‌شود.

دستور `--check` برای تست اتصال مستقیم به `1.1.1.1` وصل می‌شود و برای تست پروکسی به `api.anthropic.com`. برای مشخصات IP هم سراغ `ip-api.com` می‌رود، یا اگر جواب نداد `ipinfo.io`. همه‌ی این درخواست‌ها به جز تست `1.1.1.1` از طریق پروکسی فرستاده می‌شوند.

**حذف:**

```bash
sudo bash claude-killswitch.sh --uninstall
```

## فایل‌هایی که تغییر می‌کنند

| فایل | کاربرد |
|---|---|
| `/etc/claude-killswitch.nft` | قانون nftables |
| `/etc/systemd/system/claude-killswitch.service` | لود قانون در هر لاگین و بعد از ری‌استارت `nftables.service` |
| `/usr/local/bin/claude-desktop` | اجرای Claude Desktop در `claude.slice`، و اجرا نکردنش اگر قفل فعال نباشد |
| `~/.config/systemd/user/claude-anchor.service` | زنده نگه داشتن `claude.slice` در طول سشن |
| `~/.config/systemd/user/app-*Claude*.d/10-claude-killswitch.conf` | نگه داشتن scope‌های Claude Desktop در `claude.slice` |
| `~/.config/claude-desktop-flags.conf` | فلگ `--proxy-server` برای Claude Desktop |
| `~/.claude/settings.json` | متغیرهای `HTTP_PROXY` و `HTTPS_PROXY` برای Claude Code، بدون تغییر بقیه‌ی تنظیمات |
| `~/.zshrc` یا `~/.bashrc` یا تنظیمات fish | alias برای `claude`، بین علامت‌های `# >>> claude-killswitch >>>` |
| `~/.ssh/config` | یک بلوک `Match exec` در ابتدای فایل که `ssh` را فقط برای پروسه‌های داخل `claude.slice` از پروکسی رد می‌کند |

## محدودیت‌ها

- **فقط چیزی که داخل slice باشد پوشش داده می‌شود.** مثلاً Claude در مرورگر، یا Claude Code که IDE اجرایش کند، پوشش داده نمی‌شود. دستور `--check` پروسه‌های Claude بیرون از slice را گزارش می‌کند.
- **هر چیزی که از داخل Claude اجرا شود هم داخل قفل است.** ابزارهایی که `HTTP(S)_PROXY` را نمی‌خوانند نمی‌توانند وصل شوند. استثنا `ssh` است: اسکریپت یک بلوک به `~/.ssh/config` اضافه می‌کند که `ssh` و `scp` و `git` با SSH را از پروکسی رد می‌کند، ولی فقط وقتی داخل `claude.slice` اجرا شوند. ترمینال خودت مثل قبل مستقیم وصل می‌شود. برای این کار یکی از `socat` یا `ncat` یا `nc` نسخه‌ی OpenBSD لازم است و پروکسی باید `http://` باشد.

- **DNS از طریق systemd-resolved** از سوکت محلی resolved رد می‌شود و قانون فایروال آن را نمی‌بیند. این فقط اسم دامنه‌ها را لو می‌دهد، نه خود ترافیک را.
- **این یک sandbox امنیتی نیست.** هدفش جلوگیری از نشت ناخواسته‌ی ترافیک است. پروسه‌ای که داخل slice است می‌تواند از systemd بخواهد برنامه‌ای را بیرون از slice اجرا کند.
- **مسیر بعد از پروکسی دست خود پروکسی است.** اگر در routing پروکسی بعضی دامنه‌ها روی direct باشند، ترافیک Claude به آن دامنه‌ها هم مستقیم می‌رود.

## رفع مشکل

- **خطای `this system cannot load the firewall rule`:** اگر تازه کرنل را آپدیت کرده‌ای، اول سیستم را ریبوت کن. در غیر این صورت نسخه‌ی کرنل (5.13 یا بالاتر) و nftables (1.0 یا بالاتر) را بررسی کن.
- **پیام `The Claude kill switch is not active`:** وضعیت `systemctl status claude-killswitch.service` و `systemctl --user status claude-anchor.service` را ببین و بعد اسکریپت را دوباره اجرا کن.
- **وصل نشدن Claude:** مطمئن شو پروکسی روشن است و بعد `bash claude-killswitch.sh --check` را اجرا کن.
- **ابزاری که در ترمینال خودت کار می‌کند ولی داخل Claude با `EOF` یا خطای TLS قطع می‌شود:** مثلاً `kubectl` وقتی در kubeconfig مقدار `tls-server-name` تنظیم شده باشد. این ابزار به یک IP وصل می‌شود ولی اسم دیگری را به عنوان SNI می‌فرستد. وقتی sniffing روشن باشد، v2rayN و Xray و sing-box مقصد را با همین اسم عوض می‌کنند. اگر آن اسم resolve نشود، اتصال قطع می‌شود. گزینه‌ی **RouteOnly** کنار گزینه‌ی sniffing را روشن کن. در تنظیمات Xray معادلش این است: `"sniffing": {"enabled": true, "routeOnly": true}`. با این کار پروکسی اسم را فقط برای routing استفاده می‌کند و به همان IP اصلی وصل می‌شود.

## مشارکت

مفیدترین کمک در حال حاضر **تست روی سیستم‌های مختلف** است. هر گزارش یک سیستم را از لیست «تست نشده» به «تست شده» می‌برد، یا نشان می‌دهد چه چیزی باید درست شود.

۱. این دستور را با پروکسی خودت اجرا کن:

   ```bash
   bash claude-killswitch.sh --dry-run --no-color http://127.0.0.1:10808
   ```

   اگر نصبش کردی، این را هم اجرا کن:

   ```bash
   bash claude-killswitch.sh --check --no-color
   ```

۲. یک [گزارش سازگاری](https://github.com/mahdizojaji/Claude-KillSwitch/issues/new?template=compatibility-report.yml) باز کن و توزیع، نسخه‌ها، ابزار مدیریت فایروال و خروجی دستورها را بنویس. گزارش اینکه **کار کرد** هم به همان اندازه مفید است.

رفع باگ و پشتیبانی از سیستم‌های بیشتر را می‌توانی به شکل pull request بفرستی. برای نحوه‌ی تست تغییرات، [CONTRIBUTING.md](CONTRIBUTING.md) را ببین.

## مجوز

[MIT](LICENSE)

</div>
