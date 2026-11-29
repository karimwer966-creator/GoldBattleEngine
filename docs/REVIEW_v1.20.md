# مراجعة v1.20 — جدول التتبّع (Review traceability)

**الفرع:** `arena/700951aa-goldbattleengine` · **رأس المراجعة:** `bce6aed` · **main:** `0c9222c` · **وسوم:** 0
**الكود:** EA `#property version "1.20"` (1595 سطراً بعد إصلاحات هذه المراجعة).
**منهجية:** قراءة + فحوص آلية (توازن، أسماء، بصمات، فروق). **لا MetaEditor هنا ⇒ كل نتيجة ترجمة/تشغيل UNVERIFIED.**

---

## 1. جدول التتبّع

الرموز: ✅ سليم · 🔧 خُلل مؤكَّد وأُصلح في هذه المراجعة · ⚠️ قيد معلن (لا يُصلَح بالكود) · 🧪 اختبار

| # | المتطلب | التنفيذ (ملف:سطر) | النتيجة | الإصلاح | الاختبار |
|---|---|---|---|---|---|
| 1 | شموع مغلقة فقط، `CMarketData` وحدها تملك `CopyRates` | `Core/DataManager.mqh:21,54` | ✅ يبدأ من الشمعة 1 (مغلقة)، لا `CopyRates` خارجها | — | TestPhase2 / TestPerformance (قائمة) |
| 2 | ترتيب الأطر من الأعلى للأسفل | `InpWinD1..InpWinM5` + `LevelSync` | ✅ | — | TestLevels (قائمة) |
| 3 | ترتيب التغذية: أحداث الشمعة → Control.OnBar → Decision → Risk → Exec | `GoldBattleEngine.mq5:1403-1465` | ✅ ترتيب واحد، لا استدعاء مزدوج للشمعة | — | TestIntegration |
| 4 | لكل حدث زمن + معرّف فريد + مصدر | `Core/Types.mqh`, `Record()` | ✅ | — | TestStructures (قائمة) |
| 5 | BattleTracker: هجوم/دفاع/كسر/رفض/نهاية | `Intelligence/BattleTracker.mqh` | ✅ لم يُمَس | — | TestPhase3 (قائمة) |
| 6 | Control + إعادة إنتاج | `ControlAnalyzer.mqh:127`, `EA:414` | ✅ | — | TestControl (قائمة) |
| 7 | Story: دورة حياة + إعادة إنتاج | `StoryEngine.mqh:336`, `EA:504` | ✅ | — | TestStory |
| 8 | Decision: حتمية + أدلة قابلة للتفسير | `DecisionEngine.mqh:269,333-343` | ✅ الترتيب حتمي (TfIndex ثم السعر)، الأدلة = معرّفا القصة + معرّفات Control مرتبة تصاعدياً | ⚠️ **اقتطاع الأدلة:** السعة 8؛ عند الامتلاء تُسقَط **أحدث** معرّفات Control (لأنها تُغذّى من الأقدم). موثّق في §4 | TestDecision |
| 9 | Decision: افتراضي خامل | `EA:88-94`، `DecisionParams` | 🔧 **D1**: `InpDecRequireControl` كان `bool` خلافاً لـ `DESIGN_STAGE_C §2.4` (enum) | صار `ENUM_GBE_CTRL_GATE { IGNORED=0, AGREE=1 }`؛ القيمة الدلالية داخل `DecisionParams` بقيت `bool` ⇒ **البصمة لا تتغيّر** | TestDecision (بلا تغيير) + تحديث `.set` |
| 10 | سطر `[DECISION] enabled` يظهر دائماً وبـ `enabled=%s` | `EA:1341-1347` | 🔧 **D2**: كان يظهر فقط عند التشغيل وبلا `enabled` | صار يُطبع دائماً مع `enabled=YES/NO`، وبصمة الإعداد تُحسب قبل كتلة التهيئة (سطر 1149) | يدوي (لوج) |
| 11 | أسباب تخطي الإعادة تشمل `disabled` | `EA:579-584` | 🔧 **D4**: كان يعود بلا سطر | صار يطبع `skipped (InpDecEnabled=false)` | يدوي |
| 12 | Risk: حساب خالص منفصل عن المنصّة | `RiskManager.mqh:24` / `RiskAdapter.mqh` | ✅ القراءات كلها في المحوّل | — | TestRisk |
| 13 | Risk: تطبيع الحجم بلا قصّ | `RiskManager.mqh:169` | ✅ دالة ساكنة خالصة، ترفض الخروج عن الشبكة | — | TestRisk §13 |
| 14 | Risk: المدخلات الناقصة ترفض برموز واضحة | `RiskTypes` + بوابات 1..15 | ✅ كلها `0` = غير مهيّأ ⇒ رفض | — | TestRisk §1-2 |
| 15 | Risk: هامش/انكشاف/عدد مراكز | `RiskManager.mqh` (13b, 14, 15) | ✅ البوابات الاختيارية مطفأة عند 0، والانكشاف المجهول يرفض | — | TestRisk §14 |
| 16 | Risk: قيود الوسيط (stops level، شبكة الحجم) | `RiskManager` + `RealGateway:180` | ✅ مزدوجة: تحذير في المخاطرة ورفض قبل الإرسال | — | TestRisk + TestRecon §8 |
| 17 | حقن لقطة الحساب/الرمز | `EA:1180-1215` (لقطة مجمّدة) | ✅ لا قراءة منصّة في مسار الشمعة | — | سطور replay |
| 18 | آلة حالات التنفيذ + retcodes | `TradeExecutor.mqh:246` | 🔧 **الوقت المستنفَد كان يفترض نجاح الإلغاء** | صار: إلغاء مؤكَّد ⇒ `EXPIRED/TIMEOUT`؛ فاشل ⇒ `UNKNOWN/UNKNOWN_OUTCOME` | TestRecon §9 |
| 19 | منع التكرار عبر الحلقة وإعادة التشغيل | `ExecLedger` + `ExecState` + EA | 🔧 الإرسال الحقيقي كان ممكناً بلا أرضية محفوظة | صار **يرفض التهيئة** إن كان `g_exec_real && !InpExecPersistState` (فشل مغلق) | TestRecon §5/§7 |
| 20 | `OnTradeTransaction` | `EA:1490` | ✅ ترشيح DEAL/ORDER وتحديث الحالة | — | TestRecon §4 |
| 21 | KillSwitch أول بوابة | `TradeExecutor.mqh:271` | ✅ | — | TestRecon §2 |
| 22 | فصل البوابات (mock/demo/live-stub) | `Gateway.mqh` + `RealGateway.mqh` | ✅ | — | TestExec/TestRecon |
| 23 | **الحساب الحقيقي ممنوع بلا تجاوز** | `RealGateway.mqh:150-165` + `EA:1035-1040` | 🔧 كان `InpExecDemoOnly=false` يُلغي الفحص | صار الفحص **غير مشروط**، والتهيئة ترفض `InpExecDemoOnly=false` | TestRecon §8 (القفل) + UNVERIFIED للحساب |
| 24 | فحص نوع الحساب **قبل كل إرسال**، والمجهول يرفض | `RealGateway.mqh:114,150` | ✅ يُقرأ داخل كل `Send` (عبر `PreflightIntent`)، والمجهول رسالته `account type unknown` | — | UNVERIFIED (يحتاج منصّة) |
| 25 | تمييز تعبئة mock عن تعبئة وسيط | `ExecTypes:139`, `TradeExecutor:318`, سطور اللوج | 🔧 لم يكن مميَّزاً | `Transaction.gw_kind` + عدّادا `FilledMock/FilledDemo` + `fills=mock(in-memory)|demo-broker` | TestRecon §9 |
| 26 | التنفيذ يستهلك `RiskResult` فقط | `TradeExecutor.mqh:250-262` | ✅ نسخ بايت ببايت، لا إعادة حساب | — | TestExec |
| 27 | إعادة إنتاج كاملة على mock | `EA:898` | ✅ وتُتخطّى صراحةً عند البوابة الحقيقية | — | TestIntegration |
| 28 | أوضاع: معطّل / إشارات فقط / demo-auto | `EA:1043-1070,1237-1240` | 🔧 وضع الإشارات كان يُنتج تعبئة وهمية | `SIGNALS_ONLY` ⇒ `ExecParams.enabled=false` ⇒ كل نية `DISABLED`، ويُطبع سطر صريح | TestExec (مسار معطّل) + يدوي |
| 29 | حارس XAUUSD | `EA:1027` | ✅ | — | قائم |
| 30 | لا تخصيص ديناميكي في مسار الشمعة | فحص `grep` على الطبقات | ✅ صفر `new/ArrayResize/CopyRates` | — | TestPerf |
| 31 | نطاقات البصمات | `ConfigFingerprint` + EA | ⚠️ **إصدار منطق التنفيذ 1→2** (تغيّرت نتائج المهلة) ⇒ `fp_exec` جديد | مُعلن، ولا يدخل بصمة الأحداث/التحكّم | TestFingerprint (قائمة) |
| 32 | الحفاظ على سطور التحقق | فرق كامل مقابل v1.19 | ⚠️ سطر واحد تغيّر: `[DECISION] enabled` (تصحيح D2) + البانر | مُعلن في التقرير | يدوي |

## 2. ما هو حقيقي وما هو وهمي وما هو غير متحقَّق

| المكوّن | الحالة |
|---|---|
| MarketData / Levels / BattleTracker / Control | **حقيقي**، ومتحقَّق سابقاً بتشغيل المالك (v1.17) |
| Story / Decision / Risk | **حقيقي**، لم يُشغَّل قط (UNVERIFIED) |
| `CDryRunGateway` | **وهمي بالتصميم** (تذاكر متسلسلة، تعبئة بسعر النية) — كل تعبئته تُصنَّف `mock` |
| `CLiveGateway` | **stub يرفض** دائماً (`GATEWAY_NOT_IMPLEMENTED`) |
| `CRealGateway` | **حقيقي** لكنه مقفل افتراضياً؛ لم يُرسل أمراً واحداً في هذه البيئة |
| إعادة الإنتاج | تعيد بناء Control/Story/Decision/Risk/Exec من السجل + لقطة مجمّدة؛ **لا** تعيد إجابات الوسيط |
| TestRisk/Exec/Recon/Integration/Perf | **مكتوبة، لم تُشغَّل** |

## 3. الانحرافات D1/D2 — ما جرى بالضبط

- **D1** (`docs/AUDIT_v1.19.md` §2): الوثيقة `DESIGN_STAGE_C §2.4` تنصّ أن مدخل فيتو السيطرة **enum** `NONE/AGREE`،
  والكود كان `bool`. **الإصلاح:** أُضيف `ENUM_GBE_CTRL_GATE` في EA (سطر 89-94) وصار المدخل منه؛ القيمة
  داخل `DecisionParams.require_control` بقيت `bool` ⇒ **`dec fp` لا يتغيّر** لقيمة مكافئة.
  **الأثر على المالك:** أي `.set` قديم فيه `InpDecRequireControl=false/true` لا يُطبَّق ويجب تحويله إلى `0/1`.
- **D2**: الوثيقة `§8` تنصّ أن `[DECISION] enabled` يظهر **دائماً** ويحمل `enabled=%s`. **الإصلاح:** السطر
  صار يُطبع دائماً (حتى مع `InpDecEnabled=false`) ويحمل `enabled=YES/NO`، وبصمة الإعداد تُحسب قبل التهيئة.
  **الأثر:** تشغيل الأساس بالافتراضيات سيُظهر **سطراً واحداً** `[DECISION] enabled … enabled=NO` لم يكن موجوداً
  في v1.18/v1.19؛ كل الأرقام الأخرى يجب أن تبقى كما هي.
- **D4** (تابع لـ D2): `ReplayDecisionCheck` كان يعود صامتاً عند التعطيل؛ صار يطبع سبب التخطي.
- **D3/D5**: انحرافات شكل تسمية/ترتيب أسباب فقط، بلا أثر على أي رقم — تُركت كما هي عمداً (تغييرها يغيّر
  سطور تحقق بلا فائدة سلوكية).

## 4. قيود إعادة الإنتاج المعلنة

1. **الأدلة مقتطعة عند 8**: عند تجاوز السعة تُسقَط أحدث معرّفات Control (تُغذّى من الأقدم). القرار يبقى
   حتمياً بالنظر إلى نفس المدخلات، لكن **الدليل الكامل** ليس محفوظاً في كل الحالات.
2. **إجابات الوسيط غير قابلة للإعادة**: الإعادة تعيد بناء ما أرسله المحرّك، لا ما ردّ به الخادم.
3. **حالة الحساب مجمّدة عند التهيئة**: لا تُقرأ أثناء الجلسة، وهذا شرط قابلية الإعادة، ويعني أن
   `max_positions` في المخاطرة لا يتحدّث ذاتياً (السقف الفعلي `InpExecMaxOpen`).
4. **الوقف ليس ضماناً**: الانزلاق/الفجوات/رفض الوقف تجعل الخسارة الفعلية أكبر من `risk_money`.

## 5. تبعيات الترويسات (من يحتاج F7)

| ترويسة تغيّرت | البرامج المتأثرة |
|---|---|
| `Execution/ExecTypes.mqh` (إصدار 2، `gw_kind`، سبب جديد) | TestRecon · TestExec · TestIntegration · TestPerf · EA |
| `Execution/TradeExecutor.mqh` | TestRecon · TestExec · TestIntegration · TestPerf · EA |
| `Execution/RealGateway.mqh` | TestRecon · EA |
| `Execution/Gateway.mqh` (Preflight في الأساس) | TestRecon · TestExec · TestIntegration · TestPerf · EA |
| `Risk/*` | TestRisk · TestIntegration · EA |
| `Intelligence/DecisionEngine.mqh` (لم يتغيّر) | — |

⇒ **F7 الإلزامي (7 برامج):** TestRisk، TestExec، TestRecon، TestIntegration، TestPerf، **TestStory** (لأن
`TestDecision` يعتمد StoryEngine وقد تغيّر لاحقاً في المرحلة B؛ يُعاد للاحتياط)، TestDecision، ثم
`GoldBattleEngine.mq5`.

## 6. مخرجات الترجمة الفعلية (تشغيل المالك، 2026-11-28)

16 ملفاً · **13 نجحت بـ 0 errors / 0 warnings** · 3 فشلت بـ 10 أخطاء.

| البرنامج | النتيجة |
|---|---|
| `GoldBattleEngine.mq5` | **0 errors, 0 warnings** (2148 ms) |
| TestRecon · TestPerf · TestDecision · TestStory · TestControl | 0 / 0 |
| TestLevels · TestPhase2 · TestPhase3 · TestRejection · TestStructures · TestFingerprint · TestPerformance | 0 / 0 |
| **TestExec.mq5** | 1 error — `constant expected` عند `18:38` |
| **TestRisk.mq5** | 1 error — `constant expected` عند `49:70` |
| **TestIntegration.mq5** | 8 errors عند `248` — `GBE_Hex64` غير معرّف |

### السبب والإصلاح (منفَّذ، بانتظار إعادة F7)

| الملف | السبب الحقيقي | الإصلاح |
|---|---|---|
| `TestExec.mq5:18` | معامل افتراضي `const datetime t = TE0`؛ **MQL5 لا يقبل متغيّراً عامّاً `const` كقيمة افتراضية** | صار `t = 0` كقيمة حراسة، وداخل الدالة `bar_time = (t == 0) ? TE0 : t` |
| `TestRisk.mq5:49` | نفس القاعدة مع `TR0` | نفس النمط |
| `TestIntegration.mq5` | `GBE_Hex64` معرّفة في `DataStructures/EventStore.mqh` (لم يكن مُضمَّناً) | أُضيف الترويسة |

### ما تأكّد فعلياً بهذه الترجمة

- الترجمة الناجحة لـ EA تُغلق **كل** بنود «مخاطر الترجمة» الخمسة في `AUDIT_v1.19.md §3`:
  `EnumToString(dr.tf)` · التصريح المزدوج `const int a, b` · إرجاع البنى بالقيمة في اختبارات القرار ·
  `StoryBattle best; best = c;` · تحذيرات «غير مستعمل».
- `TestRecon` (10 مجموعات) و`TestPerf` تُرجمتا بصفر تحذير ⇒ الواجهات الجديدة متسقة.
- **لم يُشغَّل أي برنامج بعد**: الترجمة ليست اختباراً. كل الأرقام لا تزال UNVERIFIED.

## 7. سجل التحقق الفعلي — تشغيل المالك (2026-11-29)

مُشغَّل على شارت XAUUSD M15 (سكربتات). **15 برنامجاً · 11,134 تحقّقاً · 0 فشل.**

| البرنامج | النتيجة | ملاحظة |
|---|---|---|
| TestControl | 152 / 0 | |
| TestDecision | 5153 / 0 | `walk: bars=2000 setups=2000 buy=1994 sell=6` |
| TestExec | 117 / 0 | `journal: newest id=70 oldest kept id=7 overwritten=6` |
| TestFingerprint | 128 / 0 | `EA-default config fingerprint (XAUUSD) = EFAAEAF1CE71C0B0` |
| TestIntegration | 57 / 0 | `chain: setups=600 approvals=600 fills=600 risk_rej=0` |
| TestLevels | 34 / 0 | |
| TestPerf | 5 / 0 | `risk only 0.058 us/bar` · `risk+exec 0.246 us/bar` |
| TestPerformance | bench | RingBuffer 2.1 ns/op · deque vs naive صحيح |
| TestPhase2 | 503 / 0 | |
| TestPhase3 | 185 / 0 | `created=321 expired=97 evicted=223 active=1` |
| TestRecon | 124 / 0 | يشمل بوابات البوابة الحقيقية و`[GW] refused … release lock is OFF` |
| TestRejection | 79 / 0 | |
| TestRisk | 151 / 0 | |
| TestStory | 4355 / 0 | |
| TestStructures | 91 / 0 | |

**ما يعنيه هذا:** محرّك الأحداث والمستويات والمعارك والتحكّم والقصة والقرار والمخاطرة والتنفيذ الوهمي
تعمل كما تصف اختباراتها، وبصمة الإعداد الافتراضي لم تتغيّر. **ثلاثة البرامج التي فشلت ترجمتها سابقاً
تعمل الآن** (TestExec · TestRisk · TestIntegration) ⇒ إصلاح PR #5 صحيح.

**ما لا يعنيه:** لم يُشغَّل الـEA على بيانات حقيقية، ولا إعادة الإنتاج، ولا أي إرسال.

## 8. خلل مؤكَّد اكتُشف بعد التشغيل وأُصلح

| # | الموضع | الجذر | الخطورة |
|---|---|---|---|
| **E1** | `TradeExecutor::OnTradeResult` + `EA::OnTradeTransaction` | `GBE_ExecStateFromRetcode(0)` يعيد `REJECTED`، وإشعارات `ORDER_UPDATE`/`DEAL_ADD` في المنصّة تحمل **retcode = 0** غالباً ⇒ كانت ستُسجّل صفقة حيّة «مرفوضة»، والأخطر: **تعبئة حقيقية لا تُسجَّل أبداً** لأن `DEAL_ADD` لا يحمل retcode | عالية (مسار حقيقي فقط؛ الاختبارات تمرّر retcodes صريحة فلا تراها) |

**الإصلاح (جذري، لا تجميلي):**
1. `OnTradeResult`: `if(retcode == 0) return;` — إشعار بلا إجابة لا يغيّر حالة.
2. `OnDealFill(ticket, price, volume)` جديدة: **الصفقة حقيقة**، تُسجّل `FILLED` (أو `PARTIAL` إذا كان
   حجم الصفقة أقل من حجم النية)، ومعاملة مكرّرة لا تُعدّ مرتين، وتذكرة لا نعرفها تُتجاهل.
3. EA: `OnTradeTransaction` صار يوجّه `DEAL_ADD` إلى `OnDealFill`، ويُهمل إشعارات الأوامر بلا retcode،
   ويُهمل رموزاً غير رمز الشارت، ويعدّ `seen` مقابل `applied` في الملخّص.
4. `CRealGateway::Cancel`: يُعلن مرة واحدة أن الإلغاء غير منفَّذ (أمر سوق لا يُسترد) ⇒ المصير `UNKNOWN`
   لا «ملغى».
5. `GBE_EXEC_LOGIC_VERSION` 2 → **3** (تغيّر نتيجة مسار التعبئة الحقيقية).
6. اختبار جديد `TestRecon §11`: retcode 0 لا يغيّر شيئاً · صفقة كاملة ⇒ FILLED (demo) · صفقة مكرّرة ⇒ لا
   عدّ مزدوج · صفقة جزئية ⇒ PARTIAL محصّنة ضد رفض لاحق · تذكرة غريبة ⇒ تُتجاهل.
