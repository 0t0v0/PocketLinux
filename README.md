# PocketLinux — تطبيق آيفون لتشغيل نظام لينكس (RISC-V)

تطبيق iOS أصلي مكتوب بلغة **SwiftUI** ويضم نواة محاكاة **TinyEMU** (مرخّصة بـ MIT) لتشغيل نظام **Linux حقيقي بمعمارية RISC-V 64-بت و32-بت** مباشرة على الآيفون **بدون الحاجة إلى JIT أو جلبريك**.

---

## المميزات الرئيسية

- **تشغيل نواة لينكس حقيقية محلياً** (Linux 4.15 + BusyBox) بوضع المفسّر (Interpreter) المتوافق مع قيود Apple iOS (بدون JIT).
- **واجهة طرفية احترافية (SwiftUI)** تدعم ألوان ANSI/VT100، نسخ ولصق النصوص، 4 سمات لونية داكنة، تعديل حجم الخط، والاهتزاز اللمسي.
- **دعم اللغة العربية (RTL)** في واجهة التطبيق مع إبقاء نافذة الطرفية من اليسار إلى اليمين (`LTR`) لعرض أوامر لينكس بشكل سليم.
- **شريط مفاتيح المطور (`ExtraKeysBar`)**: `ESC`, `TAB`, `CTRL`, `ALT`, `^C`, `^D`, `^L`, الأسهم، والرموز البرمجية (`/ | ~ - _ : > $`).
- **شبكة مدمجة (SLIRP User-Mode NAT)** تعمل بدون صلاحيات root أو VPN.
- **مشاركة الملفات مع تطبيق "الملفات" في الآيفون (`virtio-9p`)**: أي ملف تضعه في `PocketLinux/Shared` يمكن الوصول إليه داخل لينكس عبر الأمر:
  ```sh
  mount -t 9p /dev/root /mnt
  ls -la /mnt
  ```
- **وضع اللقطة الآمنة (Snapshot Mode)** للحفاظ على صورة القرص الأصلية، مع خيار تفعيل الحفظ الدائم (`RW Mode`).
- **إدارة الأنظمة والصور**: تحميل تلقائي بضغطة واحدة لحزمة لينكس الرسمية (~8 MB) وفك ضغطها داخل التطبيق باستخدام `zlib` المدمجة، بالإضافة إلى استيراد صور نواة/أقراص خاصة من تطبيق الملفات.
- **أيقونة تطبيق جاهزة** بدقة `1024x1024` وإعداد **XcodeGen + GitHub Actions** لبناء ملف `.ipa` تلقائياً.

---

## هيكل المشروع

```text
PocketLinux/
├── project.yml                           # تعريف مشروع XcodeGen
├── .github/workflows/build-ios.yml       # بناء تلقائي على macOS لتوليد .ipa
├── scripts/
│   ├── test-core-linux.sh                # اختبار ترجمة النواة وإقلاع لينكس محلياً
│   ├── test_bridge.c                     # برنامج اختبار لجسر TinyEMU C
│   └── generate-xcodeproj.sh             # توليد وفتح PocketLinux.xcodeproj على Mac
└── PocketLinux/
    ├── Core/
    │   ├── include/tinyemu_bridge.h      # واجهة C المربوطة بـ Swift
    │   ├── include/tinyemu_platform.h    # معالجة exit()/vm_error() بأمان داخل iOS
    │   ├── tinyemu_bridge.c              # جسر متعدد الخيوط + SLIRP + zlib gunzip
    │   └── tinyemu/                      # نواة TinyEMU RISC-V + SLIRP (MIT)
    ├── App/
    │   ├── PocketLinuxApp.swift
    │   ├── Models/ (VMProfile, TerminalBuffer)
    │   ├── Engine/ (LinuxVMManager, ImageManager, TarExtractor)
    │   └── Views/  (ContentView, TerminalView, ExtraKeysBar, MachinesView, SettingsView)
    └── Resources/
        ├── Info.plist
        ├── Assets.xcassets/              # AppIcon + AccentColor
        └── vm_configs/                   # أمثلة إعدادات riscv64 و riscv32
```

---

## كيف تبني وتثبّت التطبيق على الآيفون؟

### الطريقة 1: بدون Mac (عبر GitHub Actions)
1. أنشئ مستودعاً جديداً على GitHub وارفع محتويات مجلد `PocketLinux`.
2. توجّه إلى تبويب **Actions** وشغّل مسار **Build iOS App (.ipa)**.
3. بعد انتهاء البناء على `macos-26-intel`، حمّل الملف المضغوط **`PocketLinux-iOS-IPA`** الذي يحتوي على `PocketLinux-unsigned.ipa`.
4. ثبّت ملف `.ipa` على الآيفون باستخدام أي أداة توقيع/تثبيت جانبي مثل **AltStore** أو **SideStore** أو **Sideloadly** (أو **TrollStore** للأجهزة المدعومة).

### الطريقة 2: باستخدام Mac وXcode
```bash
brew install xcodegen
./scripts/generate-xcodeproj.sh
```
بعدها اختر حساب المطوّر (Signing & Capabilities → Team)، وصل الآيفون، واضغط **Run**.

---

## اختبار نواة المحاكاة محلياً (على Linux)

يمكن التحقق من ترجمة النواة وجسر اللغة C وإقلاع نواة Linux RISC-V 64-بت الحقيقية عبر:
```bash
bash scripts/test-core-linux.sh --boot
```

---

## أوامر سريعة داخل لينكس بعد الإقلاع

| الوظيفة | الأمر |
|---|---|
| معلومات النظام والنواة | `uname -a` |
| معلومات المعالج | `cat /proc/cpuinfo` |
| الذاكرة المتاحة | `free -m` |
| ربط مجلد الملفات المشتركة مع الآيفون | `mount -t 9p /dev/root /mnt` |
| حالة الشبكة | `ifconfig` |
| إيقاف تشغيل الآلة الافتراضية | `poweroff -f` |

---

## التراخيص
- كود التطبيق وواجهة SwiftUI وجسر C: مفتوح المصدر.
- نواة المحاكاة `TinyEMU` و`SLIRP`: مرخّصة تحت [MIT-LICENSE.txt](PocketLinux/Core/tinyemu/MIT-LICENSE.txt) (حقوق Fabrice Bellard).
- صورة لينكس الاختيارية التي يحمّلها التطبيق عند أول تشغيل تُجلب مباشرة من `bellard.org/tinyemu/`.
