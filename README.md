# xArt Contacts 5.0.0

ساخت و حذف انبوه مخاطب با موتور موازی **۲۰ بخشی**، کاملاً آفلاین. Package: `com.xart.contacts` — نام: `xArt Contacts` — نسخه: `5.0.0+6`.

## تغییرات 5.0.0 — موتور ۲۰ بخشی
- **دقیقاً ۲۰ موتور منطقی:** هر درخواست قبل از اجرا به ۲۰ محدودهٔ قطعی، متعادل و بدون هم‌پوشانی تقسیم می‌شود (`base = count ~/ 20`، باقی‌مانده به موتورهای اول). تقسیم ۱۰٬۰۰۰ مخاطب در کسری از ثانیه انجام می‌شود و هر موتور دقیقاً ۵۰۰ مخاطب دارد.
- **نام و شماره همیشه جفت و یکتا:** نام و شمارهٔ هر مخاطب فقط از اندیس سراسری همان موتور ساخته می‌شود؛ محدوده‌ها range-bound هستند و هیچ‌وقت بین موتورها جابه‌جا نمی‌شوند. حالت بدون‌نام وجود ندارد.
- **شروع هم‌زمان و نویسنده‌های تطبیقی:** ۲۰ موتور از یک گیت مشترک آزاد می‌شوند و یک صف محدود را تغذیه می‌کنند. تعداد نویسنده‌های واقعی Provider بین ۱ تا ۸ و بر اساس تأخیر اندازه‌گیری‌شده تنظیم می‌شود؛ ۲۰ موتور به معنی ۲۰ نویسندهٔ کورکورانه نیست.
- **موفقیت مستقل و Provider-verified:** هر مخاطب جداگانه ثبت می‌شود. «ساخته‌شده» فقط پس از کوئری تازهٔ Provider و پیدا شدن raw contact، نام دقیق و شمارهٔ همان مخاطب شمارش می‌شود. Batch ناموفق نصف/بازیابی می‌شود و هرگز کورکورانه موفق حساب نمی‌شود.
- **شمارندهٔ تک‌به‌تک:** counters جهانی و هر موتور یکی‌یکی پس از تأیید هر مخاطب به‌روز می‌شوند؛ retry یک اندیس، وضعیت قبلی را جایگزین می‌کند و دوبار شمارش نمی‌کند. رویدادهای `contactResult` اختیاری نیز همین counters را تک‌به‌تک گزارش می‌دهند.
- **توقف / مکث / ادامه / retry / بازیابی:** وضعیت هر اندیس در `engine_ledger.txt` و مارکرهای یکتای `SOURCE_ID`/Note ذخیره می‌شود. بعد از بستن برنامه یا کشته‌شدن پروسس، ادامه فقط مخاطبان unresolved/failed را retry می‌کند و مخاطبان موفق را دوباره نمی‌سازد. سطر‌های ناقص partial write در صورت ممکن بودن تعمیر می‌شوند.
- **HyperIsland و داشبورد زنده:** ۲۰ چیپ موتور با وضعیت، range، created/failed و خطا؛ plus requested/created/remaining/failed، سرعت لحظه‌ای و متوسط، elapsed، ETA، progress و دکمه‌های pause/resume/stop.
- **بنچمارک واقعی دستگاه:** اندازه‌های ۵۰۰ / ۱۰۰۰ / ۵۰۰۰ / ۱۰۰۰۰ و ماتریس نویسنده/اندازهٔ Batch (۱/۲/۴/۸ و ۵۰/۱۰۰/۲۰۰). هر اندازه ساخته، per-contact verify و سپس با delete تأییدشده پاک می‌شود. گزارش در `benchmark_report.txt` و در UI قابل مشاهده/انتخاب است؛ اگر حذف ناقص بماند، بنچمارک متوقف می‌شود تا اندازه‌گیری بعدیduplicate نشود.
- **قابلیت‌های قبلی حفظ شده:** preview، حذف همه/بازه، history/number management، صفحه‌های delete/settings/numbers و تم سیاه مینیمال.

## بیلد و CI
Push به `main` یا `workflow_dispatch` روی branch ← Actions:
1. `flutter analyze`
2. `flutter test`
3. `cd android && ./gradlew :app:testDebugUnitTest --tests 'com.xart.contacts.*'` (تست‌های خالص Kotlin برای partition، identity و accounting)
4. `flutter build apk --release`
5. بررسی یکپارچگی ZIP، امضای APK، package/activity و checksum فایل APK دانلودشده از release

خروجی‌ها به عنوان assets release `v5.0.0` منتشر می‌شوند: `app-release.apk`، `app-release.apk.sha256` و فایلهای diagnostics (`analysis.txt`، `test.txt`، `gradle-test.txt`، `build-apk.txt` و `apk-validation.txt`). اگر secret امضا موجود نباشد، CI از debug keystore برای APK قابل نصب استفاده می‌کند.

## وضعیت صادقانهٔ validation
- Kotlin native در این workspace با Kotlin compiler و stubهای Android/Flutter API کامپایل شد؛ ۱۴ تست خالص Kotlin پاس شد.
- تست‌های simulated correctness (not device proof) پاس شدند: ۵۰۰ مخاطب با ۲۰ موتور و detailed events، جلوگیری از duplicate، cancel/resume، retry بعد از partial write، scale ۱۰٬۰۰۰ و benchmark matrix با delete تأییدشده.
- Flutter analyze/tests، APK build و اعتبارسنجی استاتیک APK توسط CI انجام می‌شود؛ نصب APK روی دستگاه هنوز اثبات نشده است. **هیچ دستگاه Android واقعی یا ADB در این محیط در دسترس نیست؛ بنابراین benchmark سرعت واقعی دستگاه، گزارش ۱۰٬۰۰۰ مخاطب واقعی و اثبات acceptance هنوز انجام نشده و ادعا نمی‌شود.** سرعت واقعی به ROM/CPU/Provider وابسته است و باید با بنچمارک داخلی روی گوشی اندازه‌گیری شود.
- فقط برای شماره‌هایی استفاده کنید که مالک آن‌ها هستید یا اجازهٔ ذخیره‌شان را دارید.

## ساختار
`android/.../CreateEngine.kt` ( coordinator ۲۰ موتور + ledger + benchmark) · `EnginePrimitives.kt` (identity/accounting خالص) · `EnginePartition.kt` (partition قطعی) · `MainActivity.kt` (MethodChannel + حذف) · `lib/core/` · `lib/ui/` · `lib/pages/` · `tools/make_icon.py`
