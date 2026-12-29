# xArt Contacts 5.0.0

ساخت و حذف انبوه مخاطب با مسیر Native ثابت و آفلاین. Package: `com.xart.contacts` — نام: `xArt Contacts` — نسخه: `5.0.0+6`.

## تغییرات مسیر ثبت
- **۲۰ محدودهٔ منطقی حفظ شده:** تقسیم deterministic و بدون هم‌پوشانی برای dashboard و ownership ادامه دارد؛ این محدوده‌ها به معنی ۲۰ thread یا ۲۰ نویسنده نیستند.
- **Batch ثابت ۵۰ در مسیر عادی:** یک فراخوانی MethodChannel برای کل اجرا، تولید و اعتبارسنجی یک‌بار، سپس ۲۰۰ واحد ۵۰ تایی برای ۱۰٬۰۰۰ مخاطب. برای تعداد غیرمضرب ۵۰ فقط آخرین واحد کوتاه می‌شود و مخاطب جعلی ساخته نمی‌شود.
- **یک نویسندهٔ Native در مسیر عادی:** producer روی worker موجود MainActivity عملیات بعدی را آماده می‌کند و صف bounded بین writerها قرار دارد. تعداد ۱/۲/۴/۸ فقط برای بنچمارک قابل مقایسه است؛ adaptive batch-size و تأخیر ثابت بین Batchها وجود ندارد.
- **کمتر شدن عملیات Provider:** برای هر مخاطب جدید سه عملیات (raw contact، نام، تلفن) ساخته می‌شود. `SOURCE_ID` ownership marker است؛ fallbackNote برای مخاطبان قدیمی نسخه‌های قبل حفظ شده است.
- **موفقیت Provider-verified:** هر مخاطب فقط پس از پیدا شدن raw contact زنده، نام دقیق و شمارهٔ تأییدشده در Provider شمارش می‌شود. نتیجهٔ هر contact جداگانه اعمال می‌شود و خطاها مخفی نمی‌شوند.
- **کنترل منابع و persistence:** validation و تولید داده قبل از شروع writers انجام می‌شود؛ ID file در پایان یک‌بار نوشته می‌شود و ledger حداکثر هر ۵ ثانیه به‌روز می‌شود. duplicate pre-scan از تکرار بعد از kill جلوگیری می‌کند.
- **HyperIsland و dashboard:** completed/total batches، مخاطبان تأییدشده، سرعت، elapsed، خطاها، writers و وضعیت ۲۰ موتور نمایش داده می‌شود. رویداد detailed per-contact فقط diagnostic است و در مسیر سریع استفاده نمی‌شود.
- **بنچمارک دستگاه:** دکمهٔ مقایسهٔ Batchهای ۱۰/۲۵/۵۰/۱۰۰/۲۰۰ روی ۱۰٬۰۰۰ مخاطب، علاوه بر ماتریس writers موجود است. هر run ایجاد، verification و delete تأییدشده دارد و گزارش `benchmark_report.txt` زمان prep/native/verification، transactions، queries و خطاها را ثبت می‌کند.
- **قابلیت‌های قبلی حفظ شده:** preview، حذف همه/بازه، history/number management، صفحه‌های delete/settings/numbers و تم.

## بیلد و CI
Push به `main` یا `workflow_dispatch` روی branch ← Actions:
1. `flutter analyze`
2. `flutter test`
3. `cd android && ./gradlew :app:testDebugUnitTest --tests 'com.xart.contacts.*'` (partition، identity، accounting و fixed-batch planner)
4. `flutter build apk --release`
5. بررسی یکپارچگی ZIP، امضای APK، package/activity و checksum فایل APK دانلودشده از release

خروجی‌ها به عنوان assets release `v5.0.0` منتشر می‌شوند: `app-release.apk`، `app-release.apk.sha256` و diagnostics (`analysis.txt`، `test.txt`، `gradle-test.txt`، `build-apk.txt` و `apk-validation.txt`). اگر secret امضا موجود نباشد، CI از debug keystore برای APK قابل نصب استفاده می‌کند.

## وضعیت صادقانهٔ validation
- CI analyzer، Dart tests، Kotlin unit tests، release build و static APK validation اجرا می‌کند. تست pure ثابت می‌کند ۱۰٬۰۰۰ contact به دقیقاً ۲۰۰ batch از ۵۰ contact تبدیل می‌شود.
- **هیچ دستگاه Android واقعی یا ADB در این محیط در دسترس نیست.** بنابراین نصب APK، رفتار واقعی Contacts Provider، سرعت دستگاه و نتیجهٔ ۱۰٬۰۰۰ مخاطب روی گوشی هنوز اثبات نشده و به‌عنوان نتیجهٔ دستگاه ادعا نمی‌شود. برای اندازه‌گیری واقعی از دکمهٔ بنچمارک داخل اپ استفاده کنید؛ گزارش شامل device model و metrics است.
- فقط برای شماره‌هایی استفاده کنید که مالک آن‌ها هستید یا اجازهٔ ذخیره‌شان را دارید.

## ساختار
`android/.../CreateEngine.kt` (fixed-batch producer/writer + ledger + benchmark) · `EnginePrimitives.kt` (identity/accounting/batching خالص) · `EnginePartition.kt` (logical partition) · `MainActivity.kt` (MethodChannel + delete) · `lib/core/` · `lib/ui/` · `lib/pages/` · `tools/make_icon.py`
