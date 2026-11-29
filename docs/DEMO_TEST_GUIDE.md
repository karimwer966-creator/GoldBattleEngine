# دليل الاختبار على حساب تجريبي — v1.20

**ما يفعله هذا الدليل:** يجعلك ترى المحرّك كاملاً (MarketData → Levels/Battle → Control/Story →
Decision → Risk → Execution → الوسيط) يعمل على **حساب تجريبي حقيقي**، بأوامر حقيقية على الخادم التجريبي.

**ما لا يفعله:** لا يعطيك استراتيجية. اتجاه الصفقات في هذا الاختبار **بالتناوب** (شمعة صاعدة الاتجاه،
والتي بعدها معاكس) لمجرد إثبات أن السباكة تعمل. هذا **اختبار أسلاك، لا استراتيجية**، ولا يجوز قياس أداء عليه.

---

## 1. الملفات التي يجب نسخها (بنفس الشجرة)

```
MQL5/Experts/GoldBattleEngine/
   GoldBattleEngine.mq5
   Core/            (كما هي)
   DataStructures/  (كما هي)
   Intelligence/    (كما هي)
   Risk/            RiskTypes.mqh  RiskManager.mqh  RiskAdapter.mqh
   Execution/       ExecTypes.mqh  Gateway.mqh  RealGateway.mqh  TradeExecutor.mqh
                    ExecLedger.mqh  ExecState.mqh
```

`Risk/` و`Execution/` **جديدتان**: إن لم تُنسخا فلن تُترجم النسخة أصلاً.

## 2. الترجمة (F7) — بهذا الترتيب

```
1  Tests/TestRegistry.mq5      ← جديد في v1.20.3 (D5)
2  Tests/TestRisk.mq5
3  Tests/TestExec.mq5
4  Tests/TestRecon.mq5
5  Tests/TestIntegration.mq5
6  Tests/TestPerf.mq5
7  Tests/TestStory.mq5
8  Tests/TestDecision.mq5
9  GoldBattleEngine.mq5
```
صفر أخطاء وصفر تحذيرات. **لا تُترجم الاختبارات القديمة** (TestControl/TestLevels/TestPhase2/...) لأن
ترويساتها لم تتغيّر.

ملاحظة v1.20.3: `TestRegistry` لا بدّ منه أولاً لأنه الوحيد الذي يلمس مسار الحالة الجديد في
`CTradeExecutor` (السجل + اليومية كنسخة). وإن ظهر خطأ ترجمة في `TradeExecutor.mqh` فسيظهر في
كل البرامج التي تشمله، لا في الاختبار وحده.

## 3. التحضير على المنصّة

1. افتح **حساباً تجريبياً** (Demo) وسجّل الدخول. الحساب الحقيقي مرفوض تلقائياً برمز `NOT_DEMO`.
2. افتح شارت **XAUUSD، إطار M5**. (المحرّك يرفض أي رمز غير XAU.)
3. زر **Algo Trading** أخضر، وفي خصائص الإكسبيرت ✔ «Allow Algo Trading».
4. انسخ `Presets/GoldBattleEngine_demo_test.set` إلى `MQL5/Presets/`، ثم في نافذة الإكسبيرت:
   **Load** ← الملف. تأكّد أن كل الحقول ظهرت بالقيم (22 مدخلاً جديداً).
5. **قبل الضغط OK**، راجع هذه الستة فقط:

| المدخل | القيمة في الملف | لماذا |
|---|---|---|
| `InpExecMode` | `2` (AUTO) | بدون AUTO لا يوجد إرسال |
| `InpExecReleaseLock` | `true` | قفل الإفراج |
| `InpExecAllowRealSend` | `true` | إذن الإرسال |
| `InpExecDemoOnly` | `true` | **لا تجاوز**: إطفاؤه يمنع التهيئة أصلاً |
| `InpExecPersistState` | `true` | إلزامي للإرسال: بلا أرضية محفوظة يُرفض التشغيل |
| `InpExecMaxOpen` | `2` | سقف المراكز المفتوحة لهذا الإكسبيرت |
| `InpTestSignal` + `InpTestSignalAck` | `1` + `true` | إشارة اختبار السباكة |

## 4. السطور التي يجب أن تراها بالترتيب

```
GoldBattleEngine v1.20 (phase 6) ...                      ← البانر
[STORE] ...
[RISK] enabled | risk v=1 | volume=0.01 | sl=500 pts | tp=1000 pts | max_risk=100.00 | ...
[TEST] signal mode is ON | candidates are synthetic (alternating direction) | this is a wiring self-test, NOT a strategy
[EXEC] real gateway preflight: OK | account=<شركة الوسيط> | demo_only=ON | magic=20261128 | deviation=30 pts | filling=0 | a send would be allowed
[EXEC] enabled | exec v=1 | requested_mode=GBE_EXEC_AUTO | gateway=real(released) | send=YES | release_lock=ON | allow_real_send=on | ...
[RISK] bar=... approved=YES reason=OK dir=BUY volume=0.01 sl:... risk:...
[EXEC] bar=... reason=OK intents=1 filled=1 rejected=0 open=1
```

ثم في تبويب **Trade** بالمنصّة: أمر بسيط (Market) على XAUUSD، حجم `0.01`، **تعليق يبدأ بـ `GBE `**،
و SL/TP مضبوطان من الوسيط. هذا هو الدليل على أن الأمر وصل الخادم فعلاً.

## 5. عند الإيقاف

| الحالة | الإجراء | الأثر |
|---|---|---|
| إيقاف فوري للإرسال الجديد | `InpExecKillSwitch=true` (يتطلب إعادة تحميل الإكسبيرت) أو إزالة الإكسبيرت من الشارت | كل طلب جديد يُرفض `KILL_SWITCH`؛ **المراكز القائمة لا تُغلق** |
| إغلاق المراكز | يدوياً من المنصّة (أو انتظار SL/TP) | المحرّك لا يدير المراكز بعد |
| عودة إلى الوضع الآمن | `InpExecReleaseLock=false` و`InpExecAllowRealSend=false` و`InpExecMode=0` | لا إرسال، وتعود بوابة `dryrun` |

## 6. إن لم يُرسل شيء: جدول التشخيص

| السطر/السبب | المعنى | الإصلاح |
|---|---|---|
| `preflight: refused=REAL_SEND_LOCKED` | أحد مفتاحي الإرسال مطفأ أو AUTO غير مختار | راجع §3.5 |
| `TRADE_NOT_ALLOWED` | الزر الأحمر / الحساب لا يسمح / الخادم يمنع الخبراء | فعّل Algo Trading، راجع الوسيط |
| `NOT_DEMO` | `InpExecDemoOnly=true` والحساب ليس تجريبياً | سجّل الدخول على حساب تجريبي |
| `SYMBOL_TRADE_DISABLED` | الرمز ليس في Market Watch أو التداول مغلق | أضف الرمز، انتظر الافتتاح |
| `PREFLIGHT_FAILED` + `[GW] refused before sending: ...` | السعر/الوقف/الحجم/الهامش لا يصلح | اقرأ نص الرفض حرفياً |
| `NOT_CONFIGURED` | `InpExecMaxOpen=0` أو `TimeoutBars=0` أو `Magic=0` | اضبطها |
| `MAX_OPEN` | بلغت `InpExecMaxOpen` مراكز مفتوحة | أغلق مركزاً أو ارفع السقف |
| `DUPLICATE_INTENT` | نفس (المستوى/الاتجاه) داخل `InpExecDedupBars` | اتركه 0 أو ارفع النافذة |
| `IDENTITY_REPLAY` | نفس القرار سبق تنفيذه (أو أرضية استئناف) | طبيعي بعد إعادة تشغيل؛ لا تفعل شيئاً |
| `NO_APPROVAL` | المخاطرة رفضت (حجم/وقف/ميزانية/هامش) | `InpRiskLogEveryBar=true` يبيّن السبب |

## 7. حدود يجب أن تعرفها قبل التشغيل

1. **لا استراتيجية**: الإشارة بالتناوب. الغرض إثبات أن الطلب يصل ويُسجّل ويُتابع.
2. **لا إدارة مراكز**: لا تتبّع ولا إغلاق جزئي ولا تعديل. الإغلاق الوحيد هو SL/TP عند الوسيط.
3. **`InpRiskMaxPositions` تُقاس على لقطة مجمّدة** (حالة الحساب عند التهيئة)؛ السقف الفعلي أثناء
   التشغيل هو `InpExecMaxOpen` على المراكز التي يملكها هذا الإكسبيرت (magic + رمز).
4. **إعادة الإنتاج**: `[RISK] replay ... MATCH` يعمل؛ `[EXEC] replay` يُتخطّى صراحةً عند البوابة
   الحقيقية (سيُطبع `skipped (real gateway selected...)`).
5. **نوع الحساب يُقرأ قبل كل إرسال**: REAL أو CONTEST أو نوع مجهول ⇒ رفض `NOT_DEMO`، والنص يقول السبب.
6. **كل تعبئة مصنّفة في اللوج**: `filled=… (mock=… demo=…)`. في أي تشغيل بلا حساب تجريبي يجب أن يكون `demo=0`.
7. **التيستر لا يرسل إلى خادم تجريبي**: Strategy Tester يعمل ببيانات تاريخية ولا يتصل بحسابك،
   فما يحدث داخله لا يصل إلى وسيطك. **لكنه ليس بوابة جافة تلقائياً**: اختيار البوابة يتبع المدخلات
   وحدها (`g_exec_real = AUTO && InpExecReleaseLock && InpExecAllowRealSend`). فإن شغّلت التيستر
   بملف `GoldBattleEngine_demo_test.set` كما هو (AUTO + القفل + الإذن) فسيُستدعى `OrderSend` **داخل
   التيستر** (أوامر التيستر الوهمية) وتصل إشعارات `OnTradeTransaction` من محرّك التيستر — وهذا نافع
   لاختبار مسار الوسيط كاملاً بلا حساب. وإن أردت بوابة جافة صراحةً: أطفئ `InpExecReleaseLock`.
   السطر `[EXEC] reconcile | fills=mock(in-memory)` أو `fills=demo-broker` يقول أي بوابة تعمل فعلاً.
8. **معرّف magic** `20261128` في الملف هو قيمة اختبار؛ غيّرها إن كان لديك إكسبيرت آخر.
9. **قيم الحجم/الوقف/الهدف في الملف هي قيم اختبار سباكة**، لا استراتيجية ولا حدود مخاطرة معتمدة؛
   استبدلها بقراراتك قبل أي تشغيل تريد قياس نتائجه.

## 8. مستوى كل اختبار (unit / integration / tester / broker)

هذا التصنيف مقروء من الترويسات: الاختبار الذي لا يذكر `_Symbol` ولا `CopyRates` ولا
`SymbolInfo*/AccountInfo*` لا يحتاج طرفية ولا حساباً.

| الاختبار | المستوى | يحتاج طرفية/حساباً؟ | ماذا يُثبت |
|---|---|---|---|
| `TestStructures` | unit | لا | الحلقات والنوافذ والطوابير |
| `TestFingerprint` | unit | لا | بصمات التكوين وثباتها |
| `TestPhase2` | unit | لا | المحرّك الأساسي (ATR/مستويات/معارك) على بيانات مُدخلة |
| `TestPhase3` | unit | لا | القصة/التحكّم على أحداث مُدخلة |
| `TestStory` | unit | لا | دورة حياة القصة وأصناف النهاية كأعداد |
| `TestControl` | unit | لا | الدرجة والهستيريسيس والانقلاب |
| `TestDecision` | unit | لا | `BUY/SELL/WATCH/NO_SIGNAL` وبوابات الرفض |
| `TestRisk` | unit | لا | الحجم والتقريب والحدود ورفض المواصفات |
| `TestExec` | unit | لا | بوابات التنفيذ والبوابات الوهمية |
| `TestRecon` | unit | لا | محاسبة الصفقات (تكرار/جزئي/فائض/متأخر/غريب) |
| `TestRegistry` | unit | لا | D5: الحجز قبل الإرسال، الإفراج، الامتلاء، الاستقلال عن اليومية |
| `TestIntegration` | integration (in-process) | لا | المسار الكامل قرار←مخاطرة←تنفيذ ببوابات وهمية |
| `TestPerf` | perf | لا | زمن مسار الشمعة (50000 شمعة) + عدم تسرّب السجل |
| `TestPerformance` | perf | لا | مجسّات الأداء نفسها |
| `TestLevels` | **tester/terminal** | **نعم** (`_Symbol` + `CDataManager`) | مزامنة المستويات على تاريخ حقيقي |
| `TestRejection` | unit | لا | رفض البيانات/السياقات غير الصالحة |

**لا شيء في هذا الجدول يُثبت سلوك وسيط حقيقي** — لا يوجد اختبار broker-level في المستودع،
وذلك مقصود: أي سلوك فعلي لـ`trans.order`/`trans.deal`/`res.order` لا يُثبت إلا بحساب تجريبي.

## 9. فحص D5 بعد الترجمة (5 دقائق)

1. شغّل `TestRegistry`: يجب أن تظهر 14 مجموعة بلا فشل، ومنها سطر القياس
   `[BENCH]` للحجز/البحث. إن ظهر `FAIL` في «الحجز مرئي من داخل Send» فالمشكلة في ترتيب
   `Reserve()` قبل `gw.Send()` في `CTradeExecutor::OnBar`.
2. شغّل `TestExec` ثم `TestRecon`: أي فشل في عدّاد دلو (filled/partial/unknown) يعني أن
   `ApplyState` لم ينقل العدّ من الدلو القديم.
3. شغّل `TestPerf`: يجب أن يبقى `filled == 50000` وأن يظهر `RegistryCount() <= 1` بعد الحلقة.
4. في تشغيل حي (Demo) يجب أن يظهر في البداية:
   `[SAFETY] account mode=DEMO … REAL account: BLOCKED … recovery after restart: RECOVERY_NOT_SUPPORTED`
   ثم `[REGISTRY] capacity=128 slots …`، وفي الملخّص سطر `[REGISTRY] capacity=… open=… full_refusals=… peak=…`
   وسطر `[DEAL]` لكل صفقة تخصّ الإكسبيرت.
5. **فخّ التيستر:** سجّل دائماً «started with inputs» وسطر `Model`، ولا تعتبر نتيجة التيستر
   اختباراً حقيقياً ولا ربحية. أي تشغيل قديم بلا سطر Model (مثل «1 minutes OHLC») لا يُقارن به.

## 10. ما لا يجوز فعله

- لا تُرسل إلى حساب حقيقي. لا يوجد مُدخل يسمح بذلك، ولا تُضف واحداً.
- لا تُشغّل `InpExecMode=AUTO` مع `InpExecReleaseLock=true` و`InpExecAllowRealSend=true`
  إلا على Demo بعد قراءة `[SAFETY]`.
- لا تحذف سطر لوج موجوداً ولا تغيّر نصّه (تُضاف سطور جديدة بعده فقط).
- لا تُرقّي `.ex5` ولا ترفعه مع الفرع.

## 11. جدول المدخلات — «شراء عند التأكيد على DEMO» (v1.20.4)

الغرض: أمر **BUY فقط** عند تأكيد صاعد، على حساب تجريبي، بلا أي SELL.
«أنت تحدده» تعني: **لا قيمة مالية مقترحة من هذا المستودع**؛ الرفض عند غيابها هو `NOT_CONFIGURED`.

### 11.1 التحليل والتأكيد (الافتراضات كافية — لا تغيّرها بلا سبب)

| المدخل | القيمة | لماذا |
|---|---|---|
| `InpM5Bars` / `InpHtfBars` / `InpAtrPeriod` | `10000` / `1000` / `14` | عمق التاريخ وATR |
| `InpWinD1..InpWinM15` | `5 / 10 / 24 / 48` | نوافذ المستويات (أعلى/أدنى) |
| `InpWinM5` | `0` | نافذة M5 معطّلة افتراضياً (لهذا يظهر 4 أطر في `[LEVEL]`) |
| **`InpBreakCloses`** | **`2`** (أو أكثر) | **هذا هو «تأكيد الكسر»: عدد الإغلاقات المتتالية** |
| `InpAttackK` / `InpTailRatio` | `0.5` / `0.5` | تعريف الاقتراب والدفاع (قيم مبدئية غير معايَرة) |
| `InpExpireBars` / `InpMaxBattles` | `24` / `64` | عمر المعركة وسعتها |
| `InpDetect` / `InpControl` / `InpStory` | `true` | الطبقات الثلاث مطلوبة |
| `InpLogEvents` | `true` | يفعّل سجل الأحداث وفحوص الإعادة |
| `InpTestSignal` | **`OFF`** | إشارة سباكة صناعية؛ لا تُستخدم في اختبار التأكيد |

### 11.2 القرار (هنا يُفرض BUY فقط)

| المدخل | القيمة | ملاحظة |
|---|---|---|
| `InpDecEnabled` | `true` | |
| `InpDecBrokenPolicy` | `1` = **BUY** | كسر مستوى ⇒ شراء |
| `InpDecUnbrokenPolicy` | `1` = **BUY** | صمود مستوى ⇒ شراء |
| **`InpDecRequireCoherence`** | **`true`** | يمنع أن يصير «دعم مكسور» شراءً |
| **`InpDecAllowedDirection`** | **`BUY_ONLY`** | أي مرشّح SELL يُرفض بـ`DIRECTION_BLOCKED` قبل المخاطرة |
| `InpDecRequireControl` | `AGREE` (اختياري) | يشترط `Control=BUYERS` وإلا `CONTROL_CONFLICT` |
| `InpDecMinStoryEvents` | `1` (أو `2` لتأكيد أقوى) | أقل عدد أحداث في القصة |
| `InpDecMaxCandidates` | `1` | مرشّح واحد لكل شمعة على الأكثر |
| `InpDecCooldownBars` | `0` | بلا تهدئة مصطنعة |
| `InpDecLogEveryBar` | `true` | لرؤية سبب الانتظار كل شمعة |

### 11.3 المخاطرة (كل الأرقام **أنت تحددها**)

| المدخل | القيمة | ملاحظة |
|---|---|---|
| `InpRiskEnabled` | `true` | |
| `InpRiskVolumeLots` | **أنت** (> 0) | صفر ⇒ `NOT_CONFIGURED` |
| `InpRiskSlPoints` | **أنت** (> 0) | صفر ⇒ `NO_STOP` (الوقف إلزامي) |
| `InpRiskTpPoints` | `0` أو **أنت** | `0` = بلا هدف |
| `InpRiskMaxRiskMoney` | **أنت** (> 0) | صفر ⇒ `NOT_CONFIGURED` |
| `InpRiskMaxOpenRisk` | `0` | `0` = البوابة التراكمية مطفأة |
| `InpRiskMaxPositions` | **أنت** (> 0) | صفر ⇒ `NOT_CONFIGURED` |
| `InpRiskMaxMarginPct` | `0` أو **أنت** (0,1] | `0` = فحص الهامش مطفأ |
| `InpRiskDupBars` / `InpRiskCooldownBars` | `0` / `0` | بلا منع تكرار مصطنع |
| `InpRiskLogEveryBar` | `true` | |
| **`InpRiskLiveSnapshot`** | **`true`** | يقرأ المراكز والهامش من المنصّة كل شمعة (حيّ فقط) |

### 11.4 التنفيذ (إرسال ديمو حقيقي)

| المدخل | القيمة | ملاحظة |
|---|---|---|
| `InpExecEnabled` | `true` | يتطلب `InpRiskEnabled=true` |
| `InpExecMode` | `2` = `AUTO` | مع `SIGNALS_ONLY` لا يُرسل شيء أبداً |
| `InpExecReleaseLock` | `true` | **قفل حقيقي**: بدونه بوابة جافة (تعبئة وهمية) |
| `InpExecAllowRealSend` | `true` | الشرط الثالث |
| `InpExecDemoOnly` | **`true`** | حساب REAL مرفوض بـ`NOT_DEMO` — لا مُدخل يتجاوزه |
| `InpExecMaxOpen` | **أنت** (> 0) | صفر ⇒ `NOT_CONFIGURED` |
| `InpExecTimeoutBars` | **أنت** (> 0) | صفر ⇒ `NOT_CONFIGURED` |
| `InpExecDedupBars` | `0` | |
| **`InpExecMagic`** | **رقمك (غير صفر)** | صفر يعني أن `OpenCount()` لا يجمع مراكزك |
| `InpExecDeviationPts` / `InpExecFilling` | `30` / `0` | حسب وسيطك |
| `InpExecPersistState` | `true` | يحفظ أرضية إعادة التشغيل |
| `InpExecKillSwitch` | `false` | أوقفه عند أول سلوك غريب |
| `InpExecLogEveryBar` | `true` | |

> **للحصول على تعبئة وهمية (بلا وسيط)** بنفس المسار: اجعل `InpExecReleaseLock=false`. عندها
> يظهر `[EXEC] reconcile | fills=mock(in-memory)`، ولا يُرسل شيء.

## 12. ما يظهر في تبويب Experts — حسب المرحلة

| المرحلة | السطر (حرفياً) |
|---|---|
| التهيئة | `[SAFETY] account mode=DEMO … REAL account: BLOCKED` ثم `[DECISION] constraints \| allowed_dir=BUY_ONLY \| coherence=ON …` ثم `[REGISTRY] capacity=128 slots …` |
| انتظار التأكيد | مع `InpDecLogEveryBar=true`: `[DECISION] bar=… dir=WATCH reason=NO_STORY` أو `STORY_TOO_YOUNG` أو `INCOHERENT` أو `DIRECTION_BLOCKED` أو `CONTROL_CONFLICT` أو `POLICY_BROKEN/UNBROKEN` (حسب الحالة) |
| ظهور تأكيد الشراء | `[DECISION] setup \| bar=… kind=RES state=BROKEN structural=BULLISH policy=BUY control=BUYERS events=3 (breaks=1 …) evidence=2 reason=POLICY_BROKEN -> BUY` |
| موافقة المخاطرة | `[RISK] bar=… approved=YES reason=OK dir=BUY volume=… sl:… risk=…` |
| إرسال الأمر وتعبئته | `[EXEC] …` (السطر القائم) ثم `[DEAL] order=… \| deal=… \| price=… \| volume=… \| result=APPLIED \| broker deal is the fill fact` |
| تغيّر لقطة الحساب | `[RISK] account snapshot refreshed (live) \| equity=… positions=1 …` |
| الرفض (أي مرحلة) | السبب بالاسم: `DIRECTION_BLOCKED` / `INCOHERENT` / `RISK_REJECTED`-family / `REGISTRY_FULL` / `UNKNOWN_EXECUTION_STATE` |
