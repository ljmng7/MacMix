<div dir="rtl">

<p align="center">
  <img src="../images/og-image.webp" alt="MacMix — كل أصوات جهاز Mac، في MacMix. خلاط أصلي لشريط القائمة في macOS: مستوى صوت النظام وأجهزة الإخراج والإدخال وصوت كل تطبيق." width="100%">
</p>

<p align="center">
  <a href="https://github.com/ljmng7/MacMix/releases/latest"><img src="https://img.shields.io/github/v/release/ljmng7/MacMix?label=release&color=7A5CFA" alt="Latest release"></a>
  <a href="https://github.com/ljmng7/MacMix/stargazers"><img src="https://img.shields.io/github/stars/ljmng7/MacMix?style=flat&color=F5B301&logo=github" alt="GitHub stars"></a>
  <a href="https://github.com/ljmng7/MacMix/releases"><img src="https://img.shields.io/github/downloads/ljmng7/MacMix/total?color=2F80ED" alt="Downloads"></a>
  <img src="https://img.shields.io/badge/macOS-14.4%2B-111111?logo=apple&logoColor=white" alt="macOS 14.4+">
  <img src="https://img.shields.io/badge/Swift-SwiftUI-F05138?logo=swift&logoColor=white" alt="Swift, SwiftUI">
  <a href="../../LICENSE"><img src="https://img.shields.io/badge/license-GPL--3.0-3DA639" alt="GPL-3.0"></a>
</p>

<p align="center">
  <a href="https://x.com/jazminli57"><img src="https://img.shields.io/badge/Follow-%40jazminli57-000000?logo=x&logoColor=white" alt="Follow @jazminli57 on X"></a>
</p>

<p align="center">
  <a href="https://trendshift.io/repositories/197969?utm_source=trendshift-badge&amp;utm_medium=badge&amp;utm_campaign=badge-trendshift-197969" target="_blank" rel="noopener noreferrer"><img src="https://trendshift.io/api/badge/trendshift/repositories/197969/daily?language=Swift" alt="ljmng7%2FMacMix | Trendshift" width="250" height="55"/></a>
</p>

<p align="center">
  <a href="../../README.md">English</a> · <a href="README.zh-Hans.md">简体中文</a> · <a href="README.zh-Hant.md">繁體中文</a> · <a href="README.ja.md">日本語</a> · <a href="README.ko.md">한국어</a> · <a href="README.fr.md">Français</a> · <a href="README.de.md">Deutsch</a> · <a href="README.es.md">Español</a> · <a href="README.it.md">Italiano</a> · <a href="README.pt-BR.md">Português (Brasil)</a> · <a href="README.ru.md">Русский</a> · <b>العربية</b> · <a href="README.hi.md">हिन्दी</a> · <a href="README.id.md">Bahasa Indonesia</a> · <a href="README.th.md">ไทย</a> · <a href="README.vi.md">Tiếng Việt</a> · <a href="README.tr.md">Türkçe</a> · <a href="README.nl.md">Nederlands</a> · <a href="README.pl.md">Polski</a>
</p>

<p align="center">
  <a href="https://github.com/ljmng7/MacMix/releases/latest/download/MacMix.dmg">
    <img src="https://img.shields.io/badge/%D8%AA%D9%86%D8%B2%D9%8A%D9%84_%D9%84%D9%86%D8%B8%D8%A7%D9%85_macOS-MacMix.dmg-111111?style=for-the-badge&logo=apple&logoColor=white&labelColor=7A5CFA" alt="تنزيل MacMix لنظام macOS">
  </a>
</p>

<p align="center">
  <a href="#الميزات">الميزات</a> ·
  <a href="#نسخة-المصدر-المفتوح-وdistribution">المصدر المفتوح وDistribution</a> ·
  <a href="#التثبيت">التثبيت</a> ·
  <a href="#الخصوصية">الخصوصية</a> ·
  <a href="#البناء-من-المصدر">البناء من المصدر</a> ·
  <a href="#ادعم-macmix">الدعم</a> ·
  <a href="#الترخيص-والعلامة-التجارية">الترخيص</a>
</p>

---

> [!CAUTION]
> يتطلب البناء من المصدر Xcode 26 أو أحدث، ويُنصح باستخدام Xcode 27. لا يمكن بناء MacMix باستخدام Xcode 16 أو الإصدارات الأقدم. راجع [البناء من المصدر](#البناء-من-المصدر).

## لماذا MacMix

يمنحك macOS شريط تمرير واحدًا لمستوى الصوت، ويمنحك MacMix الباقي: اخفض صوت تطبيق مزعج دون المساس بموسيقاك، وتنقّل بين AirPods ومكبرات الصوت والشاشة بنقرة واحدة، واختر الميكروفون المناسب قبل المكالمة. كل ذلك من لوحة أصلية صغيرة في شريط القائمة، دون فتح إعدادات النظام.

## الميزات

### 🔊 مستوى الصوت

- **مستوى صوت النظام** لجهاز الإخراج الحالي، مباشرةً من شريط القائمة.
- **مكبرات صوت الشاشات الخارجية** عبر DDC/CI عندما لا يوفّر macOS التحكم في الصوت، مع إصلاحات للشاشات التي تُبلغ عن نطاقات غير معتادة.
- **صفر حقيقي**: عند خفض شريط التمرير إلى 0% يصمت الجهاز تمامًا دون أي صوت متبقٍّ.

### 🎧 الأجهزة

- **بدّل الإخراج** بين مكبرات الصوت وسماعات الرأس وAirPods والشاشات وغيرها.
- **أجهزة استقبال AirPlay بأسمائها**: لكل HomePod أو مكبر صوت AirPlay صف خاص، ويمكنك الانتقال من مجموعة نشطة إلى جهاز استقبال واحد.
- **أيقونات مألوفة** لأجهزة AirPods وBeats وHomePod وApple TV والشاشات الخارجية ومكبرات صوت Mac المدمجة، إضافةً إلى الأيقونة التي يوفّرها الجهاز نفسه.
- **بدّل الميكروفون** واضبط مستوى صوت الإدخال من اللوحة نفسها.
- **عناصر تحكم احترافية**: اعرف مستوى بطارية أجهزة Bluetooth وبدّل وضع الاستماع والصوت المكاني.
- **التثبيت والإخفاء**: ثبّت أجهزة الإدخال والإخراج المفضّلة في اللوحة أو أخفِ الأجهزة التي لا تحتاجها.

### 🎚️ مزج كل تطبيق

- **اخفض صوت أي تطبيق** أثناء التشغيل، أو ارفعه حتى **200%** (اختياري من الإعدادات).
- **يتذكّر مستوياتك** ويستعيدها عندما يعود التطبيق إلى التشغيل.
- **يحدّد التطبيق الحقيقي** وراء التشغيل عبر الويب، بما في ذلك تطبيقات iPad التي تشغّل الوسائط عبر WebKit.
- **التثبيت والإخفاء والقائمة السوداء**: ثبّت التطبيقات أو أخفِها في المازج؛ وتتزامن التطبيقات المخفية مع القائمة السوداء لاستبعادها من المزج.

### 🍃 خفيف بطبيعته

- يعمل بهدوء في شريط القائمة، مع نافذة إعدادات اختيارية.
- SwiftUI أصلي، ويُعالَج الصوت محليًا في الوقت الفعلي، دون حاجة إلى حساب.
- يحدّث التطبيق الرسمي نفسه تلقائيًا عبر Sparkle.

## نسخة المصدر المفتوح وDistribution

**كل ميزات MacMix مفتوحة المصدر، بما فيها MacMix Studio.** ابنِ هذا المستودع بنفسك وستحصل على التطبيق كاملًا بكل ميزاته مفتوحة: دون ترخيص، ودون حساب، ودون أي شيء محجوب.

التنزيل من صفحة Releases هو **Distribution**: البناء الرسمي للتطبيق نفسه. استخدامه مجاني، و**MacMix Studio** شراء اختياري لمرة واحدة (مع تجربة مجانية لمدة 14 يومًا) يفتح ميزات Studio في هذا البناء. لا يوجد «تطبيق Studio» منفصل؛ فالترخيص يفتح الميزات في التطبيق نفسه، وتبقى إعداداتك كما هي.

| الميزات المضمّنة | <div align="center">البناء من المصدر<br><sub>(هذا المستودع)</sub><br><sub>&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;</sub></div> | <div align="center">Distribution<br><sub>(مجانية)</sub><br><sub>&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;</sub></div> | <div align="center">Distribution<br><sub>(Studio)</sub><br><sub>&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;</sub></div> |
| --- | :---: | :---: | :---: |
| مستوى صوت النظام والشاشة وكل تطبيق | ✅ | ✅ | ✅ |
| التبديل بين أجهزة الإخراج وAirPlay والإدخال | ✅ | ✅ | ✅ |
| تضخيم كل تطبيق حتى 200% | ✅ | ✅ | ✅ |
| إرسال الملاحظات مع سجلات تشخيص مجهولة الهوية | ✅ | ✅ | ✅ |
| **عناصر تحكم احترافية** — مستوى بطارية أجهزة Bluetooth ووضع الاستماع والصوت المكاني | ✅ | ✅ | ✅ |
| **القائمة السوداء** — استبعد تطبيقات محددة من المزج | ✅ | ✅ | ✅ |
| **التثبيت والإخفاء** — ثبّت أو أخفِ الأجهزة والتطبيقات في اللوحة | ✅ | ✅ | ✅ |
| **EQ مخصص** — اضبط صوت كل تطبيق واحفظ إعداداتك المسبقة | ✅ | — | ✅ |
| **الإخراج إلى أجهزة متعددة** — تطبيق واحد على عدة أجهزة في آن واحد، لكلٍّ منها مستوى صوت خاص | ✅ | — | ✅ |
| **تركيز الصوت** — خفض صوت التطبيقات الأخرى تلقائيًا عند استخدام الميكروفون أو عندما تشغّل التطبيقات المحددة الصوت | ✅ | — | ✅ |
| **قيد التشغيل** — اعرض الوسائط الحالية وتحكّم فيها من شريط القوائم وشاشة القفل | ✅ | — | ✅ |
| **إعدادات المشاهد** — احفظ الأجهزة ومستويات صوت التطبيقات وبدّل بنقرة واحدة | ✅ | — | ✅ |
| **عناصر التحكم في مستوى صوت النظام** — تولَّ مفاتيح الصوت لتحكم أكثر سلاسة، مع اختصارات المزج والمشاهد | ✅ | — | ✅ |
| **قفل جهاز الإدخال** — امنع macOS من تبديل الميكروفون | ✅ | — | ✅ |
| **تخصيص** — ألوان سمة مخصصة وأنماط أيقونة شريط القوائم والتبديل الديناميكي | ✅ | — | ✅ |
| موقّعة وموثّقة من المطوّر | — | ✅ | ✅ |
| التحديثات التلقائية | — | ✅ | ✅ |
| **تجربة إصدارات Beta مبكرًا** — جرّب الميزات الجديدة أولًا | — | ✅ | ✅ |

> [!NOTE]
> الأجزاء الوحيدة التي تبقى خاصة هي تلك الموجودة من أجل Distribution فقط: تفعيل الترخيص، ومسار الشراء، وشاشة التعريف الأولى، والمحدِّث. لا يلزم أيٌّ منها لبناء MacMix أو تشغيله، ولا تحتوي الإصدارات المبنية من هذا المستودع على أيٍّ منها.

## التثبيت

1. نزّل [`MacMix.dmg`](https://github.com/ljmng7/MacMix/releases/latest/download/MacMix.dmg) من أحدث إصدار.
2. افتح صورة القرص واسحب **MacMix** إلى مجلد **التطبيقات**.
3. شغّل MacMix وانقر على أيقونته في شريط القائمة.

**المتطلبات:** macOS Sonoma 14.4 أو أحدث. يطلب مزج كل تطبيق إذن **تسجيل صوت النظام** عند استخدامه أول مرة، وكل ما عداه يعمل دونه.

## الخصوصية

يعالج MacMix الصوت **محليًا على جهاز Mac**. لا يسجّل الصوت ولا يحفظه ولا يرفعه أبدًا.

يعتمد مزج كل تطبيق على نقاط التقاط عمليات الصوت في macOS، ولهذا يطلب macOS إذن تسجيل صوت النظام قبل أن يتمكن MacMix من تغيير مستوى صوت تطبيق آخر. يستخدم MacMix هذا الإذن للمزج المحلي في الوقت الفعلي فقط.

## البناء من المصدر

يتطلب البناء من المصدر Xcode 26 أو أحدث، ويُنصح باستخدام Xcode 27. لا يمكن بناء MacMix باستخدام Xcode 16 أو الإصدارات الأقدم.

```sh
git clone https://github.com/ljmng7/MacMix.git
cd MacMix
open MacMix.xcodeproj
```

اختر المخطط **MacMix** واضغط **Run**. يجلب Xcode حزم Swift (MenuBarExtraAccess وSwift Atomics) تلقائيًا. تكون كل ميزات Studio مفتوحة في البناء الخاص بك.

دون فريق تطوير، يوقّع Xcode التطبيق للتشغيل المحلي فقط، وقد يطلب macOS إذن **تسجيل صوت النظام** من جديد بعد كل بناء. للاحتفاظ بالإذن، انسخ `Config/Local.example.xcconfig` إلى `Config/Local.xcconfig` واضبط `DEVELOPMENT_TEAM` الخاص بك. يتجاهل Git هذا الملف.

لا تُحدّث الإصدارات المبنية من المصدر نفسها. للتحديث، اجلب أحدث شيفرة مصدرية وأعد البناء.

اختبارات الانحدار سكربتات بسيطة لا تحتاج إلا إلى أدوات سطر الأوامر في Xcode:

```sh
for test in tests/run-*.sh; do bash "$test"; done
```

<details>
<summary><strong>ملاحظات وقيود</strong></summary>

<br>

- لا تظهر التطبيقات في الخلاط إلا عندما يُبلغ macOS أنها تُخرج صوتًا.
- تُحفظ مستويات كل تطبيق محليًا وتُستعاد عندما يعود التطبيق نفسه إلى التشغيل.
- يتطلب صوت الشاشة شاشة تدعم مستوى صوت مكبرات DDC/CI ‏(VCP `0x62`) عبر الكابل أو الموزّع الحالي. قد لا توفّر ذلك محوّلات DisplayLink وبعض وصلات HDMI وأجهزة التلفزيون والشاشات التي عُطّل فيها DDC/CI من قائمة الشاشة.
- تأتي أسماء أجهزة استقبال AirPlay من مصادر بيانات جهاز AirPlay. إذا لم يُبلغ macOS عن الاسم، يعرض MacMix جهاز AirPlay العام بدلًا من التخمين.

</details>

## ادعم MacMix

البناء من المصدر مجاني وسيبقى كذلك. إذا أصبح MacMix جزءًا من يومك، ففكّر في شراء **MacMix Studio**: شراء لمرة واحدة يفتح ميزات Studio في Distribution — التطبيق الموقّع والموثّق الذي يحدّث نفسه — ويموّل تطوير MacMix مباشرة.

<p align="center">
  <a href="https://macmix.jazminli.com/studio"><img src="https://img.shields.io/badge/%D8%A7%D8%AD%D8%B5%D9%84_%D8%B9%D9%84%D9%89-MacMix_Studio-7A5CFA?style=for-the-badge&labelColor=241A3D" alt="احصل على MacMix Studio"></a>
</p>

نرحّب ببلاغات الأخطاء والأفكار في [Issues](https://github.com/ljmng7/MacMix/issues). للمساهمة بالشيفرة، راجع [دليل المساهمة](../../CONTRIBUTING.md)؛ تتطلب طلبات السحب توقيع اتفاقية ترخيص المساهم (CLA).

## الترخيص والعلامة التجارية

MacMix برنامج حر: يمكنك إعادة توزيعه و/أو تعديله وفق شروط [رخصة جنو العمومية، الإصدار 3](../../LICENSE) (GPL-3.0). صدرت الإصدارات حتى 2.3.2 بما فيها بموجب ترخيص MIT؛ وتبقى الشيفرة التي حصلت عليها وفق تلك الشروط متاحة بموجبها.

**العلامة التجارية.** يدل اسم «MacMix» وأيقونة تطبيق MacMix على التطبيق الرسمي، وهما مخصصان للإصدارات الرسمية فقط. تغطي رخصة GPL الشيفرة، لا الاسم ولا العلامة. إذا وزّعت نسخة متفرعة أو بناءً معدّلًا، فامنحه اسمًا مختلفًا وأيقونة مختلفة ومعرّف حزمة مختلفًا، ولا تقدّمه على أنه MacMix الرسمي. بناء MacMix وتشغيله لنفسك مسموح دائمًا.

أيقونة التطبيق ولقطات الشاشة وغيرها من عناصر العلامة التجارية **غير** مشمولة برخصة GPL، ولا يجوز إعادة استخدامها دون إذن — راجع [عناصر العلامة التجارية](../../BRAND-ASSETS.md).
