# تسليم حملة الاختبار — v1.20

**كل الأرقام في هذا الملف متوقّعة (UNVERIFIED)**، مصدرها قراءة الكود لا تشغيله. لا يوجد في بيئة العمل
MetaEditor ولا Strategy Tester. **لا يُعدّ شيء منها ناجحاً حتى تُلصق مخرجاته الفعلية.**

---

## 1. قائمة F7 (بالتبعية)

| # | البرنامج | لماذا |
|---|---|---|
| 1 | `Tests/TestRisk.mq5` | ترويسات `Risk/*` |
| 2 | `Tests/TestExec.mq5` | `ExecTypes/Gateway/TradeExecutor` |
| 3 | `Tests/TestRecon.mq5` | ما سبق + `ExecLedger/RealGateway` |
| 4 | `Tests/TestIntegration.mq5` | السلسلة كاملة |
| 5 | `Tests/TestPerf.mq5` | المسار الساخن |
| 6 | `Tests/TestStory.mq5` | احتياط (Decision يعتمد Story) |
| 7 | `Tests/TestDecision.mq5` | احتياط |
| 8 | `GoldBattleEngine.mq5` | التجميع النهائي |

لا تُعِد ترجمة: TestControl · TestLevels · TestPhase2 · TestPhase3 · TestRejection · TestStructures ·
TestFingerprint · TestPerformance (ترويساتها لم تتغيّر).

## 2. الترتيب الإلزامي

### 2.1 الترجمة
F7 بالترتيب 1→8. المطلوب لصقه لكل برنامج: سطر MetaEditor (`0 errors, 0 warnings`) — أو نص الخطأ كاملاً.

### 2.2 اختبارات الوحدة (Scripts، لا تحتاج حساباً)
شغّل كل واحد من نافذة Navigator → Scripts. المطلوب لصقه: سطر الملخّص الأخير لكل سكربت.

| السكربت | المتوقع (UNVERIFIED) |
|---|---|
| TestRisk | 14 مجموعة · ~148 فحصاً · **0 failures** |
| TestExec | 13 مجموعة · ~110 فحوص · 0 failures |
| TestRecon | 10 مجموعات · ~120 فحصاً · 0 failures |
| TestIntegration | 4 مجموعات · 0 failures |
| TestPerf | 2 سطر `[PERF] … us/bar` + 0 failures |

### 2.3 تشغيل الأساس (لا سلوك جديد)
Strategy Tester، **XAUUSD M5**، 2026.01.01 → 2026.11.27، وكل الطبقات مطفأة:
`InpDecEnabled=false` · `InpRiskEnabled=false` · `InpExecEnabled=false` · `InpExecMode=DISABLED`.

**فخّ التيستر (إلزامي):** أكّد أن البلوك يقول «started with inputs» وأن سطر Model = `1 minutes OHLC`.
كل التشغيلات المرجعية السابقة كانت بهذا النموذج، وأي تغيير يجعل المقارنة بلا معنى.

المتوقع حرفياً (ما عدا بند D2):
- 75884 حدثاً · بصمة `EFAAEAF1CE71C0B0` · 3822/1757/2146/801 · 3339/3339/0/0 · END 3077/0
- `[CONTROL] … 0.4067/BUYERS/26/8526/362/0` · `[STORY] opened=3077 ended=3077 active=0 fed=11603`
- `[CONTROL] replay … MATCH` و`[STORY] replay … MATCH`
- **جديد ومقصود (إصلاح D2):** سطر واحد `[DECISION] enabled | … | enabled=NO | …`
- `[DECISION] replay from store: skipped (InpDecEnabled=false)` — سطر جديد (إصلاح D4)
- **صفر** سطر `[RISK]` و**صفر** سطر `[EXEC]` و**صفر** `[DECISION] bar=`

إن اختلف أي رقم غير السطرين الجديدين ⇒ **توقّف وأرسل اللوج**، لا تُكمل الحملة.

### 2.4 القرار وحده
`InpDecEnabled=true` + `InpStory=true` + `InpControl=true`، وسياسة واحدة على الأقل غير `NO_SIGNAL`
(هذه **قرارك**، لا أخترعها). المتوقع:
```
[DECISION] enabled | decision v=1 | enabled=YES | broken_policy=<سياستك> | unbroken_policy=… | control=ignored | …
[DECISION] bars=… setups=… buy=… sell=… | last=… | fp=<hex>
[DECISION] replay from store: MATCH | …
```

### 2.5 المخاطرة وحدها
`InpRiskEnabled=true` + قيم مالك صريحة: `InpRiskVolumeLots` · `InpRiskSlPoints` · `InpRiskMaxRiskMoney` ·
`InpRiskMaxPositions`. المتوقع:
```
[RISK] enabled | risk v=1 | volume=… | sl=… pts | … | point=… tick=… tick_value=… stops_level=…
[RISK] bars=… approved=… rejected=… | reason=… | fp=<hex>
[RISK] replay from store: MATCH | records=… | bars=… | approved=… | rejected=… | fp=<hex>
```

> **تمّ التحقق فعلياً (تشغيل المالك 2026-11-29):** الاختبارات الخمسة عشر نجحت كلها — 11,134 تحقّقاً،
> صفر فشل. انظر `docs/REVIEW_v1.20.md §7`. ما تبقّى غير متحقَّق: تشغيل الـEA على بيانات حقيقية،
> وإعادة الإنتاج، وأي إرسال.

### 2.6 التنفيذ على الوهمي (لا يُرسل شيئاً)
`InpExecEnabled=true` + `InpExecMode=AUTO` (أو SIGNALS_ONLY) + `InpExecMaxOpen=1000` +
`InpExecTimeoutBars=5` + ابقِ `InpExecReleaseLock=false` و`InpExecAllowRealSend=false`.
المتوقع:
```
GoldBattleEngine: AUTO مطلوب، لكن الإرسال الحقيقي مقفول (release lock=OFF | allow real send=off) | …
[EXEC] enabled | exec v=3 | requested_mode=GBE_EXEC_AUTO | gateway=dryrun | send=NO (no gateway can send) | fills=mock(in-memory) | …
[EXEC] reconcile | gateway=dryrun | fills=mock(in-memory) | positions(magic+symbol)=0 | max_open=1000 | journal=0 | kill_switch=off
[EXEC] bars=… | intents=… | filled=… (mock=… demo=0) | partial=… | rejected=… | expired=… | unknown=… | txn: seen=… applied=… | …
[EXEC] replay from store: MATCH | …
```
يجب أن يكون `demo=0` دائماً في هذا الوضع، و`rejected=0` إن كانت المخاطرة توافق كل شمعة.

### 2.7 بوابات الأمان (أربع تجارب قصيرة)
| التجربة | الإعداد | المتوقع |
|---|---|---|
| KillSwitch | `InpExecKillSwitch=true` | كل الأسباب `KILL_SWITCH`، `intents=0`، صفر تعبئة |
| SIGNALS_ONLY | `InpExecMode=1` | كل نية `DISABLED`، صفر تعبئة، سطر `[EXEC] mode=SIGNALS_ONLY …` |
| ET التناقض | `InpExecEnabled=true` + `InpExecMode=0` | `INIT_PARAMETERS_INCORRECT` برسالة التناقض |
| DemoOnly | `InpExecDemoOnly=false` | `INIT_PARAMETERS_INCORRECT` برسالة «لا تجاوز» |

### 2.8 إعادة التشغيل
شغّل مرة بـ `InpExecPersistState=true`، تأكّد من سطر
`[EXEC] restart state saved | floor bar=N | identity=<hex> | file=GBE_exec_state.bin`، ثم أعد التشغيل
وانتظر `[EXEC] restart state loaded | …`. ثم غيّر `InpExecMaxOpen` وأعد التشغيل: يجب أن يظهر
`restart state ignored: written by another configuration`.

## 3. ما يجب أن تلصقه (بالحرف)

1. سطور ترجمة F7 الثمانية.
2. سطر ملخّص كل سكربت اختبار (`Tests run … failed …`).
3. لوج تشغيل الأساس من `GoldBattleEngine … v1.20` إلى آخر `[STORY] replay`.
4. لوجات 2.4 و2.5 و2.6 كاملة.
5. مخرجات 2.7 و2.8.

## 4. الحساب التجريبي — بعد اجتياز ما فوق وبإذنك

**قبل أي شيء أحتاج قراراتك (لن أخترعها):**

| المدخل | المطلوب منك |
|---|---|
| `InpDecBrokenPolicy` / `InpDecUnbrokenPolicy` | سياسة القرار (BUY/SELL/NO_SIGNAL لكل حالة قصة) |
| `InpDecRequireControl` | 0 = تجاهل، 1 = فيتو موافقة السيطرة |
| `InpRiskVolumeLots` | حجم اللوت |
| `InpRiskSlPoints` / `InpRiskTpPoints` | الوقف والهدف بالنقاط |
| `InpRiskMaxRiskMoney` / `InpRiskMaxPositions` | سقف المخاطرة وعدد المراكز |
| `InpExecMaxOpen` / `InpExecTimeoutBars` / `InpExecDedupBars` | حدود التنفيذ |
| `InpExecDeviationPts` / `InpExecFilling` | انحراف الإرسال وطريقة التعبئة |
| `InpExecMagic` | معرّف الإرسال (≠ 0) |
| `InpTestSignal` | 0 لاستراتيجيتك، 1 لإشارة سباكة بالتناوب |

**الشروط البنيوية (غير قابلة للتفاوض في هذه النسخة):**
- الإرسال يحتاج `InpExecMode=AUTO` + `InpExecReleaseLock=true` + `InpExecAllowRealSend=true`
  + `InpExecPersistState=true` (وإلا رفضت التهيئة).
- `InpExecDemoOnly` يجب أن يبقى `true`؛ إطفاؤه يمنع التهيئة.
- نوع الحساب يُقرأ **قبل كل إرسال**؛ REAL/CONTEST/مجهول ⇒ `NOT_DEMO`.
- كل تعبئة تُصنَّف في اللوج: `mocK` (وهمية) أو `demo` (وسيط). `demo=0` في كل تجارب ما قبل الحساب التجريبي.

**لا أرسل أوامر بنفسي، ولن أشغّل تشغيلاً تجريبياً نيابةً عنك.**

## 5. حدود معلنة

1. لا إدارة مراكز (لا تعديل/إغلاق/جزئي)؛ الإغلاق الوحيد SL/TP عند الوسيط.
2. لا إدارة للحجم بعد الإرسال: لا إكمال ولا إلغاء لتعبئة جزئية. `PARTIAL` تتحوّل إلى `FILLED`
   فقط إذا وصلت صفقة تُكمل حجم النية؛ وإلا فتنتهي `UNKNOWN` عند المهلة (fail-closed).
3. إعادة الإنتاج لا تغطي إجابات الوسيط ولا حالة الحساب المتغيّرة.
4. الأدلة مقتطعة عند 8 (تُسقَط أحدث معرّفات Control).
5. `InpRiskMaxPositions` على لقطة مجمّدة؛ السقف الفعلي `InpExecMaxOpen`.
6. الوقف ليس ضماناً لأقصى خسارة.

## 6. ما تغيّر بعد أول تشغيل ناجح (v1.20.1)

- `GBE_EXEC_LOGIC_VERSION` = **3** (مسار التعبئة الحقيقية صار يعتمد على الصفقة لا على retcode).
- سطر `[EXEC]` الختامي يحمل `txn: seen=N applied=M` بدل `txn_seen=N`.
- `TestRecon` صار 11 مجموعة (المجموعة الجديدة §11).
- **F7 المطلوب الآن (5 برامج):** `TestExec` · `TestRecon` · `TestIntegration` · `TestPerf` · `GoldBattleEngine.mq5`.

## 7. ما تغيّر في v1.20.2 — محاسبة الصفقات

مراجعة PR #6 (قراءة فقط) كشفت أربعة عيوب مؤكدة في مسار المصالحة؛ هذه النسخة تُصلحها.
**لا شيء هنا مُتحقَّق منه على وسيط حقيقي**: كل ما تحت يُثبته `TestRecon` على بوابات وهمية.

| # | العيب في v1.20.1 | الإصلاح |
|---|---|---|
| D1 | الإشعار المكرّر يضيف الحجم قبل فحص التكرار ⇒ تعبئة جزئية مكرّرة تُكمل النية | فحص **تذكرة الصفقة** أولاً، قبل أي تعديل على الحجم أو الحالة |
| D1b | لا سقف على `filled_volume` | قصّ عند `intent.volume`، والفائض في `overfill_volume` مع عدّادات مستقلة |
| D2 | صفقة متأخرة تنقل `UNKNOWN` إلى `FILLED` دون إنقاص `unknown` (عدّ مزدوج) | `ApplyState` وحيد: ينقص الدلو وسببه ثم يزيد الجديد مرة واحدة |
| D3 | `txn_applied` يزيد لكل إشعار صفقة ولو لم تُطبَّق | `OnDealFill` ترجع `ENUM_GBE_DEAL_RESULT`، والـEA يعدّ `APPLIED` فقط |
| D4 | `ack.ticket = (res.order != 0) ? res.order : res.deal` يخلط فضاءي التذاكر | تذكرة الأمر فقط؛ غيابها ⇒ UNKNOWN صريح مع سطر لوج مرة واحدة |

**تغييرات السلوك بالتفصيل:**
- `GBE_EXEC_LOGIC_VERSION` = **4** ⇒ بصمة `ExecutionFingerprint` وبصمة حالة المحرّك تتغيّران (متوقّع).
- `OnDealFill(order_ticket, deal_ticket, price, volume)` — توقيع جديد وإرجاع `ENUM_GBE_DEAL_RESULT`.
- `OnTradeResult(...)` ترجع `bool` (هل تغيّرت المعاملة فعلاً).
- حجم الصفقة ≤ 0 لم يبقَ «تعبئة كاملة»: صار **مرفوضاً** (لا تخمين). صفقة بلا تذكرة أمر تُخزَّن كـ0.
- صفقة على نية `REJECTED` لا تغيّرها (عدّاد `deal_refused`).
- `FILLED` نهائية: لا تُخفَّض إلى `PARTIAL` بإجابة لاحقة (كان ممكناً عبر `OnTradeResult`).
- `ExpireOld` صار يمرّ عبر `ApplyState` ⇒ `Σ ReasonCount == Bars` يبقى صحيحاً بعد أي انتقال.
- تعبئة عبر retcode صارت تُصنَّف `mock`/`demo` بنفس قاعدة مسار الصفقة (`gw_kind`).
- الـEA لم يعد يخرج مبكراً عند `trans.order == 0`؛ السياسة كلها في المحرّك
  (تُعدّ في `deal_no_order` ولا تُطبَّق).
- **سطر لوج جديد** بعد سطر `[EXEC]` الختامي (السطر القديم بلا أي تغيير):
  `[EXEC] deals: applied=… duplicate=… refused=… unmatched=… no_order=… no_ticket=… no_volume=… overfilled=… excess=…`.

**اختبارات جديدة (`Tests/TestRecon.mq5` §12، 150 تعبير تأكيد / 165 تنفيذاً مع حلقة السعة):** تكرار جزئي · تعبئات جزئية متعددة ·
تجاوز الحجم · تكرار بعد `FILLED` · صفقة بعد `UNKNOWN` (كاملة وجزئية) · صفقة خروج ·
صفقة غريبة · تذكرة أمر غائبة · حجم غير صالح · امتلاء مخزن التذاكر · نية مرفوضة ·
نية اكتملت بـretcode ثم جاءت صدفة · ثبات `Σ ReasonCount == Bars`.

**حدود معلنة جديدة:**
1. سعة مخزن تذاكر الصفقات **16 لكل نية**. بعدها يُجمَّد الحجم (لا زيادة ولا نقصان) وتُعلَّم النية؛
   النتيجة الآمنة: تبقى `PARTIAL` ثم `UNKNOWN` عند المهلة.
2. صفقتان مختلفتان بلا تذكرة (`deal == 0`) تُدمجان في واحدة ⇒ نقص محتمل لا زيادة.
3. **غير مُتحقَّق منه على وسيط:** أي سلوك فعلي لـMT5 بشأن `trans.order`/`trans.deal`، وتقسيم
   الصفقات، و`res.order` الفارغ. كل ما فوق مُثبَت على بوابات وهمية فقط.

**F7 المطلوب الآن (6 برامج):** `TestExec` · `TestRecon` · `TestIntegration` · `TestPerf`
· `GoldBattleEngine.mq5` · `GoldBattleEngine.ex5` مميز (لا يُرفع).

**قرارا تصميم مؤجّلان (لم يُنفَّذا في هذه النسخة، بقرارك):**
- **D5 — سعة اليومية:** اليومية 64 خانة وهي المصدر الوحيد لتذاكر الأوامر؛ صفقة لعملية تجاوزها
  التدوير تُهمل بصمت. يحتاج قراراً: سعة أكبر؟ أو مخزن تذاكر مفتوحة منفصل؟
- **R6 — المصالحة بعد إعادة التشغيل:** بعد إعادة التشغيل اليومية فارغة و`ExecState` يخزّن
  (floor bar, identity, fp) فقط، فصفقة لعملية فُتحت قبل إعادة التشغيل لا تُطابَق.
  يحتاج قراراً: تخزين تذاكر الأوامر المفتوحة، أو إعلانها حداً معروفاً.

## 8. ما تغيّر في v1.20.3 — D5 سجل الأوامر النشطة

مراجعة الديمو-جاهزية (`docs/AUDIT_DEMO_READINESS.md`) أثبتت أن اليومية (64 خانة، حلقة تدور)
كانت المخزن الوحيد لتذاكر الأوامر: صفقة لعملية أقدم من 64 معاملة تصبح غير قابلة للمطابقة وهي
ما زالت حيّة عند الوسيط. هذه النسخة تفصل المسؤوليتين نهائياً.

**ما نُفِّذ:**
- `Execution/ActiveOrderRegistry.mqh`: `struct ActiveOrder` + `class CActiveOrderRegistry` بسعة
  **128** خانة ثابتة، بلا تخصيص ديناميكي في مسار الشمعة. الحقول: الهوية، تذكرة الأمر، الرمز
  (بصمة)، magic، الاتجاه، الحجم المطلوب/المعبّأ/الفائض، الحالة، السبب، retcode، زمن الإنشاء
  والتحديث، تذاكر الصفقات (16)، علم فائض الصفقات، وربط بنسخة اليومية.
- الحجز **قبل** الإرسال: تحقق ← بوابة ← سعة ← `Reserve()` ← `Send()` ← `SetOutcome()` ← مصالحة لاحقة.
- السجل هو مصدر الحالة الوحيد؛ اليومية صارت **نسخة تشخيصية** تُكتب عبر `JournalSlotOf()`/`Mirror()`
  وتُتخطّى إن دارت الحلقة (`m_j[slot].id != e.txn_id`).
- `MAX_OPEN` = الأكبر بين السجل وبوابة الوسيط (طبقتان مستقلتان، لا إلغاء لإحداهما).
- الامتلاء ⇒ `REGISTRY_FULL` **قبل** استدعاء البوابة، و`FullRefusals` يزيد: `Reserve()` هو نقطة
  السعة الوحيدة فلا يختلف العدّاد عن السجل.
- تذكرة مفقودة أو تذكرة يملكها حجز آخر ⇒ `UNKNOWN` / `UNKNOWN_OUTCOME`، تُحتسب مرة، لا تُعاد المحاولة.
- إرسال فاشل يتذكّر الهوية في `ExecLedger` (بوابة رأت النية لا تراها ثانية).
- الإفراج فقط عند حالة نهائية مؤكدة: `REJECTED`، `EXPIRED`، و`FILLED` مُصالح الحجم
  (كل الصفقات + لا فائض + `filled >= requested`). `PARTIAL` و`UNKNOWN` وفائض الصفقات ونقص
  الحجم لا تُفرج ولا تتقادم — لا حذف بالعمر إطلاقاً.
- `GBE_EXEC_LOGIC_VERSION = 5`. وأُضيف `virtual ulong Magic()` إلى البوابة ليُسجَّل في الحجز.

**سطور لوج جديدة (ولا سطر قديم تغيّر نصّه):** `[SAFETY]` (وضع الحساب، ثلاثة أعلام سماح،
demo_only، REAL BLOCKED، قفل الإفراج، إذن الإرسال، `RECOVERY_NOT_SUPPORTED`)،
`[SAFETY] refusal vocabulary`، `[REGISTRY]` عند التهيئة وفي الملخّص، `[INIT]`، `[DATA]`
(مع `INVALID_MARKET_DATA` و`INSUFFICIENT_HISTORY`)، `[MARKET_STATE]`، `[LEVEL]`، `[DEAL]`،
`[RECON]`، `[PERFORMANCE]`.

**اختبار جديد:** `Tests/TestRegistry.mq5` — 14 مجموعة: جوهر السجل والبحث · قواعد الإفراج ·
الامتلاء بلا كتابة فوق أحد · **الحجز مرئي من داخل `Send()`** · النية المكرّرة · التذكرة المشتركة ·
الاستقلال عن دوران اليومية · `UNKNOWN` محتجزة · `MAX_OPEN` من السجل · الإفراج في الشمعة التالية ·
محاسبة الصفقات في السجل · عزل التذاكر الغريبة · رفض الامتلاء قبل البوابة والصفقات تُعالج ·
قياس حجز/بحث دقيق بالميكروثانية. و`TestPerf` صار يتحقق من عدم تسرّب السجل بعد 50000 شمعة.

**حدود معلنة جديدة:**
1. **لم يُترجم ولم يُشغَّل**: لا MetaEditor ولا MT5 في بيئة العمل. ما تحقّق هنا هو القراءة
   وموازنة الأقواس وتطابق التوقيعات وموديل Python للمنطق (177 تأكيداً، 0 اختلاف) — لا المترجم.
2. سعة السجل 128: نية غير محسومة تحتجز خانتها بلا حد زمني (بالتصميم). عند الامتلاء يتوقف
   الإرسال كلياً ويُعلن `REGISTRY_FULL` — ولا إخلاء قسري.
3. **R6 لم يُنفَّذ**: `ExecState` ما زال يخزّن (floor bar, identity, fp) فقط ⇒
   `RECOVERY_NOT_SUPPORTED` معلن عند الإقلاع وفي `[RECON]`.
4. السجل في الذاكرة فقط: إعادة التشغيل تُفرغه، والحماية الباقية هي أرضية `ExecLedger`
   (منع تكرار، لا استئناف).

**قرارات ما زالت لك (لم يُغيَّر أي منها):** F3 توصيل حالة السوق بالقرار/المخاطرة، وF4 معايرة
عتبات المحلّل. تفاصيلهما في `docs/AUDIT_DEMO_READINESS.md` §3.

**F7 المطلوب الآن (8 برامج):** `TestRegistry` · `TestExec` · `TestRecon` · `TestPerf` ·
`TestIntegration` · `GoldBattleEngine.mq5` · `TestLevels` · و`GoldBattleEngine.ex5` مميز (لا يُرفع).

## 9. ما تغيّر في v1.20.4 — قرار v2 (تأكيد شراء) + لقطة حساب حيّة

### 9.1 لماذا تغيّر عقد القرار

في v1 كان الاتجاه يأتي **من السياسة وحدها**: `broken_policy` لأي قصة مكسورة و`unbroken_policy`
لأي قصة غير مكسورة، **دون نظر إلى نوع المستوى**. النتيجة: قصة دعم مكسورة (بنية هابطة) كانت تخرج
`BUY` إذا كانت `broken_policy=BUY`. هذا تناقض بنيوي، لا خيار استراتيجي.

v2 يضيف قيدين، كلاهما مدخل مالك، والافتراضات الإنتاجية تبقى خاملة
(`InpDecEnabled=false` والسياستان `NO_SIGNAL`):

| المدخل | المعنى | الافتراضي |
|---|---|---|
| `InpDecRequireCoherence` | اتجاه السياسة يجب ألا يناقض هندسة المستوى | `true` |
| `InpDecAllowedDirection` | فلتر اتجاه صلب: `BOTH` / `BUY_ONLY` / `SELL_ONLY` | `BOTH` |

الهندسة (تعريف المستوى، لا عتبة):
`مقاومة مكسورة = صعود` · `دعم صامد = صعود` · `دعم مكسور = هبوط` · `مقاومة صامدة = هبوط`.

بهذا تصبح «العائلتان» المتسقتان فقط:
- **عائلة شراء**: `broken_policy=BUY` و`unbroken_policy=BUY` ⇒ تُطلق على (مقاومة مكسورة) و(دعم صامد)،
  وترفض (دعم مكسور) و(مقاومة صامدة) بسبب `INCOHERENT`.
- **عائلة بيع**: السياستان `SELL` ⇒ العكس تماماً.

### 9.2 ترتيب البوابات في v2 (داخل `CDecisionEngine::OnBar`)

`enabled` ← `policy != NO_SIGNAL` ← اختيار أفضل قصة ← `events >= min_story_events` ← `cooldown`
← **السياسة** ← **الاتساق (INCOHERENT)** ← **فلتر الاتجاه (DIRECTION_BLOCKED)** ← فيتو التحكّم
(`CONTROL_CONFLICT`) ← `max_candidates` ← إعداد.

سببان جديدان (append-only): `GBE_DEC_R_INCOHERENT = 10`، `GBE_DEC_R_DIRECTION_BLOCKED = 11`،
و`GBE_DEC_REASONS` صار 12. `GBE_DECISION_LOGIC_VERSION = 2`.

**ضمانة «لا SELL في وضع BUY_ONLY»**: مصدر الاتجاه الوحيد في المستودع هو `CDecisionEngine`،
ومسار الاختبار الصناعي `ApplyTestSignal` صار يمرّ بنفس الفلتر أيضاً (يُسقط الدور، لا يحوّله).
`CRiskManager` ينسخ الاتجاه من نتيجة القرار، و`CTradeExecutor` ينسخه من نتيجة المخاطرة،
ولا يوجد مسار آخر يخترع اتجاهاً. الفلتر في طبقة القرار هو نقطة الحسم الوحيدة.

### 9.3 البصمات (تغيّرت — متوقّع ومعلن)

الطريقة: `CFingerprint` = FNV-1a 64 على `"name=value;"`. أُعيد إنتاج القيم الموثّقة حرفياً
(`dec config=10C2FB88251560EF` و`config=EFAAEAF1CE71C0B0` من سجلك) ثم حُسبت القيم الجديدة:

| البصمة | قبل | بعد |
|---|---|---|
| `dec config` (افتراضي خامل) | `10C2FB88251560EF` | **`3373D7E3A2045785`** |
| `dec config` (BUY_ONLY + سياستان BUY) | — | **`2B2B3F9FAFE7EAB7`** |
| `dec config` (نفسه + فيتو التحكّم AGREE) | — | **`DEE75EC7D764FCFC`** |
| `risk fp` (افتراضي) | `69FC67C83AC5CBD7` | **`9BE21A16C5FE0453`** |
| `config` (بصمة المحرّك/ملف الأحداث) | `EFAAEAF1CE71C0B0` | **بلا تغيير** |

بصمة ملف الأحداث لم تتغيّر عمداً: مدخلات القرار والمخاطرة لا تغيّر الأحداث المسجّلة، فلا أرشفة.

### 9.4 لقطة الحساب الحيّة (`InpRiskLiveSnapshot`, افتراضي `true`)

قبل كل تقييم مخاطرة في **التشغيل الحي** تُقرأ `PositionsTotal()` والمراكز الخاصة بالرمز
والهامش الحر من المنصّة (`RiskAdapter::LoadAccountWithRisk`)، بدل لقطة التهيئة. تُطبع مرة عند
كل تغيّر: `[RISK] account snapshot refreshed (live) | equity=… positions=… open_risk=…`.
**في التيستر تبقى اللقطة مجمّدة**: فحص الإعادة يعيد بناء الجلسة من لقطة التهيئة نفسها، ولو
تحرّكت لصار كل فرق إعادة «MISMATCH» كاذباً. اللقطة لا تدخل أي بصمة.

### 9.5 D1–D4 (مراجعة PR #6) — حالتها الفعلية

كلها **مُصلحة ومنشورة منذ v1.20.2** (PR #7)، وتحقّقتُ منها في الكود الحالي قبل هذه النسخة:

| العيب | موضعه الآن | الاختبار |
|---|---|---|
| D1 التكرار قبل تراكم الحجم | `CTradeExecutor::OnDealFill` — `SeenDeal` أولاً قبل أي تعديل | `TestRecon` §«duplicate partial» |
| D2 صفقة متأخرة لـ`UNKNOWN` | `ApplyState` ينقل الدلو والسبب مرة واحدة | `TestRecon` (متأخرة كاملة/جزئية) |
| D3 نتيجة صريحة للصفقة | `OnDealFill` ترجع `ENUM_GBE_DEAL_RESULT`؛ الـEA يعدّ `APPLIED` فقط | `TestRecon` §12 |
| D4 تذكرة الأمر فقط | `CRealGateway`: `ack.ticket = res.order` وحدها | `TestRecon::TestRealGatewayGuards` |

### 9.6 سطور جديدة (ولا سطر قديم تغيّر)

```
[DECISION] constraints | allowed_dir=BUY_ONLY | coherence=ON | geometry: RES+broken=BULLISH, SUP+hold=BULLISH, SUP+broken=BEARISH, RES+hold=BEARISH | version=2
[DECISION] setup | bar=… kind=RES state=BROKEN structural=BULLISH policy=BUY control=BUYERS events=3 (breaks=1 rejections=0 defenses=0) evidence=2 reason=POLICY_BROKEN -> BUY
[RISK] account snapshot refreshed (live) | equity=… balance=… free_margin=… positions=… open_risk=… unknown_stops=… | refreshes=…
```

### 9.7 اختبارات جديدة

- `TestDecision`: `TestDecisionCoherence` (6 حالات)، `TestDecisionAllowedDirection` (4)،
  `TestDecisionBuyOnlyMatrix` (5) — منها حالة ضبط تُظهر أن **إطفاء** الاتساق يعيد عيب v1.
- `TestIntegration`: `TestIntegrationConfirmedBuy` — أربعة أشكال: مقاومة مكسورة→BUY→تعبئة وهمية،
  دعم صامد→BUY→تعبئة وهمية، دعم مكسور/مقاومة صامدة→لا شيء يخرج، مع `Buys=2, Sells=0`.
- تكرار الصفقة الجزئية: مغطّى مسبقاً في `TestRecon` (لا حاجة لاختبار جديد، والقاعدة: لا تكرار بلا سبب).

### 9.8 حدود معلنة جديدة

1. **لم يُترجم ولم يُشغَّل** هنا (لا MetaEditor/MT5).
2. الاتساق **قيد بنيوي** لا عتبة، لكنه يقيّد «تداول الارتداد» (fade): من يريد عكس الهندسة يُطفئ
   `InpDecRequireCoherence` صراحةً ويرى العيب في السجل (`structural=BEARISH … -> BUY`).
3. فلتر الاتجاه في طبقة القرار فقط (بالتصميم): لا فلتر ثانٍ في المخاطرة/التنفيذ، لأن مصدر الاتجاه واحد.
4. `TestLevels` وكل تشغيل وسيط يحتاجان طرفية.

**F7 المطلوب الآن (6 برامج):** `TestDecision` · `TestIntegration` · `TestRisk` · `TestRecon` ·
`GoldBattleEngine.mq5` · و`GoldBattleEngine.ex5` مميز (لا يُرفع).
