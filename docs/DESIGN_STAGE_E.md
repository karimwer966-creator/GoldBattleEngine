# المرحلة E — التنفيذ (Execution): وثيقة تصميم

**الحالة:** تصميم مكتوب قبل كود المرحلة E، بموجب تفويض المالك نفسه (D/E/F).
**مرجع الكود:** الفرع `arena/700951aa-goldbattleengine` عند `22e0388` (بعد المرحلة D).
**قاعدة حاكمة:** لا أمر وسيط، لا سياسة تداول، لا حد مالي مُخترع. كل حالة غير محدَّدة **تفشل مغلقاً**.

---

## 1. الحدود

**تدخل:** `RiskResult` المقبول فقط (لا شيء غيره) + `ExecParams` من المالك + بوابة (`gateway`).
**تخرج:** محاولة تنفيذ واحدة (transaction) بحالة صريحة، أو رفض صريح برمز سبب.

**لا تفعل:** لا تحسب حجماً ولا وقفاً ولا هدفاً (تنسخها من `RiskResult` حرفياً وتتحقق من صلاحيتها فقط)،
لا تعيد تقييم المخاطرة، لا تقرأ السوق، لا تكتب في `EventStore`، لا تسحب `CEventIdGenerator`،
لا تعيد المحاولة تلقائياً، لا تعدّل أمراً قائماً، لا تدير مركزاً مفتوحاً.

**اتجاه التبعية:** `Decision → Risk → Execution`. الملف `Execution/*` لا يستورد `Intelligence/DecisionEngine.mqh`
ولا `Risk/RiskManager.mqh`؛ يستهلك `RiskResult` (من `Risk/RiskTypes.mqh`) كبنية بيانات فقط.

## 2. عقد البيانات

| البنية | الحقول |
|---|---|
| `OrderIntent` | `symbol_key, direction, volume, price, sl_price, tp_price, bar_time, tf, kind, story_first_id, story_last_id, evidence_count, evidence[8]` — **لا** magic، **لا** نوع أمر، **لا** انزلاق: هذه قرارات بوابة |
| `GatewayAck` | `bool ok; int code; ulong ticket; double fill_price; int gateway_reason;` |
| `Transaction` | `ulong id; IntentKey key; OrderIntent intent; ENUM_GBE_TXN_STATE state; int reason; ulong ticket; double fill_price; datetime bar_time; long bar_index;` |
| `ExecParams` | `enabled; gateway; max_open; timeout_bars; dedup_bars;` (كل القيم 0/false افتراضياً = غير مهيّأ ⇒ رفض) |

`ENUM_GBE_TXN_STATE` (إضافي فقط): `NONE=0, PENDING=1, SENT=2, ACCEPTED=3, FILLED=4, REJECTED=5, EXPIRED=6`.
`ENUM_GBE_EXEC_REASON` (إضافي فقط، 12 قيمة): `OK, DISABLED, NO_APPROVAL, NOT_CONFIGURED, BAD_INTENT,
GATEWAY_REFUSED, GATEWAY_NOT_IMPLEMENTED, GATEWAY_MISMATCH, MAX_OPEN, DUPLICATE_INTENT, ID_EXHAUSTED, TIMEOUT`.

## 3. البوابات (Gateway)

`class CGBE_Gateway` — صنف أساس بلا دوال افتراضية خالصة (MQL5 لا يدعمها)، كل دالة تُرجع `false`
مع رمز `GATEWAY_NOT_IMPLEMENTED`. لا `OrderSend` في المستودع إطلاقاً.

- `CDryRunGateway : CGBE_Gateway` — التنفيذ الوحيد المتاح: يسجّل النية في مصفوفة ثابتة (سعة 64)،
  يمنح تذكرة تسلسلية داخلية (`1,2,3…`، لا وقت نظام)، يعيد `fill_price = intent.price`، ويحسب
  عدد المراكز المفتوحة من سجلّه. لا لمس لأي شيء خارج الذاكرة.
- `CLiveGateway : CGBE_Gateway` — **غير منفَّذ بقرار**: `Send` ترجع `false` برمز `GATEWAY_NOT_IMPLEMENTED`
  وتطبع سطراً مرة واحدة.
- `CRealGateway : CGBE_Gateway` — كاملة ومقفلة: `OrderSend` موجود، لكن `Send` ترفض ما لم يتحقق
  **قفل الإفراج + إذن المالك + كل فحوص المنصّة** (اتصال، تداول مسموح، Expert، demo-only، وضع الرمز، magic ≠ 0).
  في هذه النسخة القفل مطفأ ⇒ كل إرسال يُرفض بـ `REAL_SEND_LOCKED` ولا يوجد أمر واحد.

## 4. المعالجة والإخفاقات

لكل شمعة، بعد `g_risk.Evaluate`:

1. الطبقة مطفأة ⇒ `DISABLED`.
2. `!risk.approved` ⇒ `NO_APPROVAL` (لا شيء ليُنفَّذ).
3. `enabled=false` أو `timeout_bars<=0` أو `max_open<=0` ⇒ `NOT_CONFIGURED` (fail closed).
4. النية غير صالحة (حجم ≤ 0، سعر ≤ 0، وقف ≤ 0، اتجاه غير اتجاهي) ⇒ `BAD_INTENT`.
5. `open >= max_open` (من البوابة) ⇒ `MAX_OPEN`.
6. نفس المفتاح (`bar_time, tf, kind, price, direction`) أُرسل قبل أقل من `dedup_bars` ⇒ `DUPLICATE_INTENT`.
7. `gateway.Send` رجعت `false` ⇒ `GATEWAY_REFUSED` أو `GATEWAY_NOT_IMPLEMENTED` حسب رمز البوابة.
8. نجاح ⇒ `PENDING` ثم `ACCEPTED`/`FILLED` حسب `ack`، والحالة تُسجَّل في اليومية.

**المهلة:** في كل شمعة تُمرَّر `PENDING/SENT/ACCEPTED` الأقدم من `timeout_bars` إلى `EXPIRED` برمز
`TIMEOUT`، **ويُلغى تذكرتها عند البوابة** (`Cancel`) حتى يتحرّر مكانها — ولا تُعاد المحاولة تلقائياً
(إعادة المحاولة قرار مالك لا افتراض). فشل الإلغاء لا يوقف التقدّم: العملية تبقى `EXPIRED` و`max_open`
يبقى الحامي.
**الحماية من التكرار (ليست اليومية):** `CExecLedger` بسعة 128 + «أرضية إعادة التشغيل»: أي شمعة
عند أو تحت آخر شمعة محفوظة من الجلسة السابقة تُرفض (`IDENTITY_REPLAY`)، وأي هوية سبق تنفيذها تُرفض.
الهوية = بصمة (وقت الشمعة، الإطار، النوع، السعر، الاتجاه، الرمز) — لا تُسحب أي معرّفات أحداث.
**اليومية:** مصفوفة ثابتة 64 بمؤشر دائري (تشخيص فقط). عند الامتلاء يُستبدل الأقدم ويُعدّ `overwritten`
(تشخيص، يدخل بصمة الحالة فلا يختفي شيء بصمت). لا تخصيص ذاكرة، ولا رفض بسبب امتلاء اليومية لأنها
تشخيص لا قرار.
**التذاكر:** عدّاد البوابة فقط؛ عند نفاده (`ulong` أقصى) ⇒ `ID_EXHAUSTED`.

**إجابات الوسيط:** `GBE_ExecStateFromRetcode` يحوّل retcode إلى حالة: DONE ⇒ FILLED، DONE_PARTIAL ⇒ PARTIAL،
REQUOTE/PRICE_CHANGED/PRICE_OFF/TIMEOUT/CONNECTION ⇒ **UNKNOWN** (لا إعادة إرسال أبداً)، وما عداها REJECTED.
`OnTradeTransaction` في EA تمرّر `trans.order/retcode/price` إلى `CTradeExecutor::OnTradeResult`؛
الحالة النهائية لا تُستبدل برفض لاحق، والإجابة المكررة لا تُعدّ مرتين.
**KillSwitch:** `ExecParams.kill_switch` أول بوابة، قبل التعطيل وقبل كل شيء.
**التعبئة من الصفقة لا من retcode (v1.20.1):** إشعار `DEAL_ADD` يحمل عادةً `retcode = 0`؛ لذلك
`OnDealFill` تسجّل `FILLED` (أو `PARTIAL` إذا كان الحجم أقل من حجم النية) من الصفقة نفسها،
و`OnTradeResult` تتجاهل أي `retcode = 0`. إشعار بلا إجابة لا يغيّر حالة أبداً.

**محاسبة الصفقات (v1.20.2، exec v4):** مفتاحان لا يُخلطان:
- **تذكرة الأمر** (`trans.order`) تختار بند اليومية. لا تُملأ أبداً بتذكرة صفقة (`res.deal`).
  إن نجح `OrderSend` بلا `res.order` فالنتيجة **UNKNOWN** صريحة: لا رفض، لا إعادة إرسال،
  و`OpenCount()` يبقى يرى المركز الحقيقي فيحمي `MAX_OPEN`.
- **تذكرة الصفقة** (`trans.deal`) تثبت أن الإشعار جديد. تُفحص **قبل** أي تعديل على الحجم أو الحالة،
  في مخزن ثابت السعة لكل نية (`GBE_EXEC_DEAL_CAP = 16`). عند امتلائه تُرفض الصفقة
  (لا تُطبَّق أبداً) وتُعلَّم النية بـ`deal_overflow`؛ والتكرار المعروف يبقى «مكرراً» لا «مرفوضاً».
  صفقة بلا تذكرة تُخزَّن كـ0 (تُلتقط إعادة الإرسال نفسها، وقد تُدمج صفقتان بلا تذكرة ⇒ نقص لا زيادة).

**الحجم:** يُجمع في `filled_volume` ويُقصّ عند `intent.volume` دائماً. ما يزيد عن النية يذهب إلى
`overfill_volume` ويُعدّ في `m_overfilled` (مرة لكل نية) و`m_overfill_volume`، ولا يدخل `filled_volume` أبداً.
صفقة بحجم ≤ 0 غير قابلة للمحاسبة ⇒ تُرفض ولا تُخمَّن. صفقة على نية `REJECTED` لا تُحييها.

**الانتقالات المتأخرة:** `UNKNOWN`/`EXPIRED` ثم صفقة ⇒ تنتقل النية إلى `PARTIAL`/`FILLED`
عبر `ApplyState` الذي **ينقص** الدلو القديم وعدّاد سببه ثم **يزيد** الجديد مرة واحدة.
`FILLED` نهائية ولا تُخفَّض. بسبب ذلك يبقى `Σ ReasonCount == Bars` صحيحاً بعد أي واقعة متأخرة.

**إرجاع `OnDealFill`:** `ENUM_GBE_DEAL_RESULT` (NONE/DUP/APPLIED/REFUSED)؛ الـEA يزيد
`txn_applied` عند `APPLIED` فقط، و`OnTradeResult` ترجع `bool` بالمعنى نفسه.
**preflight قبل كل إرسال:** سعر سوق (Ask/Bid) موجود، الحجم على شبكة الرمز وداخل min/max،
الوقف/الهدف في الجهة الصحيحة وبمسافة `SYMBOL_TRADE_STOPS_LEVEL` على الأقل، `OrderCalcMargin` ناجح
والهامش الحر يغطيه، وطريقة التعبئة من `SYMBOL_FILLING_MODE`. أي فشل ⇒ `PREFLIGHT_FAILED` برفض،
لا تعديل صامت. والسعر المُرسل هو **سعر السوق**، لا سعر المستوى.

## 5. الحتمية والبصمة والإصدار

- `#define GBE_EXEC_LOGIC_VERSION 4` (v1.20.2: محاسبة الصفقات بالحجم والتذكرة).
  **v1.20.3:** `GBE_EXEC_LOGIC_VERSION = 5` — مصدر الحالة صار السجل (§11)؛ اليومية نسخة تشخيصية.
- بصمة مستقلة `ExecutionFingerprint()`: الإصدار + كل `ExecParams` + نوع البوابة.
- بصمة حالة تراكمية `CTradeExecutor::Fp()`: بعد كل شمعة (السبب، الحالة، الحجم، السعر، عدد التذاكر…).
- لا شيء يدخل البصمات القائمة، لا ملف أحداث، لا معرّفات أحداث.

## 6. سطور السجل (جديدة فقط)

```
[EXEC] enabled | exec v=1 | gateway=%s | max_open=%d | timeout=%d bars | dedup=%d bars | exec config=%s
[EXEC] bars=%I64d | intents=%I64d | filled=%I64d | rejected=%I64d | expired=%I64d | open=%d | last=ticket:%I64u state:%s reason:%s | fp=%s
[EXEC] replay from store: MATCH | …        (المرحلة F)
```
عند تعطيل التنفيذ لا يُطبع أي سطر `[EXEC]`.

## 7. الاختبارات — `Tests/TestExec.mq5`

`TestExecInert` · `TestExecParams` · `TestExecBadIntent` · `TestExecMaxOpen` · `TestExecDuplicate` ·
`TestExecGatewayRefusal` · `TestExecDryRun` (نية كاملة عبر البوابة الجافة: تذكرة، تعبئة، عدد مفتوح) ·
`TestExecTimeout` · `TestExecJournal` (سعة 64 والاستبدال) · `TestExecProvenance` · `TestExecDeterminism`.

## 8. قرارات غير محسومة (تفشل مغلقاً)

1. **لا تنفيذ حقيقي في هذه المرحلة**: `CLiveGateway` ترفض. لا `OrderSend`، لا `CTrade`.
2. **لا تعديل ولا إغلاق**: `Modify/Cancel` في الصنف الأساس ترجع `false` برمز `GATEWAY_NOT_IMPLEMENTED`؛
   البوابة الجافة تنفّذ `Cancel` على سجلّها فقط (لاختبار الحالة).
3. **لا تعبئة جزئية، لا انزلاق، لا عمولة**: التعبئة في البوابة الجافة بسعر النية حرفياً.
4. **لا إعادة محاولة، لا تعويض (hedging)**.
5. **`max_open` يعدّ ما تعرفه البوابة**؛ البوابة الجافة تعدّ نيّاتها المفتوحة، والحقيقية (غير المنفَّذة)
   ستعدّ مراكز الرمز — يُعلن الفرق.
6. **`gateway` في `ExecParams` يجب أن يطابق نوع البوابة المُمرَّرة** وإلا `GATEWAY_MISMATCH` (فشل مغلق
   ضد خطأ ربط في EA).
7. **التذاكر ليست معرّفات أحداث**: لا تُكتب في السجل ولا تدخل بصمة الأحداث.
8. اليومية تحتفظ بآخر 64 عملية فقط؛ ما قبلها يُستبدل ولا يُعدّ في أي فحص (تشخيص لا محاسبة).

## 9. F7

`Tests/TestExec.mq5` (جديد). لا ترويسة قائمة تغيّرت ⇒ `.ex5` الباقية لا تتغيّر.
`GoldBattleEngine.mq5` يُلمس في المرحلة F فقط.

## 10. ما بعد E

المرحلة F: ربط EA (v1.20) + إعادة إنتاج Risk/Exec + اختبار تكامل شامل بمحرّك وهمي
`Tests/TestIntegration.mq5` (Story→Control→Decision→Risk→Exec بلا منصّة).

## 11. D5 — سجل الأوامر النشطة (v1.20.3، `GBE_EXEC_LOGIC_VERSION = 5`)

### 11.1 لماذا وُجد

اليومية حلقة 64 خانة: بعد 64 معاملة تُكتب فوق الأقدم. تذكرة أمر حيّة في خانة دارت عليها الحلقة
تصبح غير قابلة للمطابقة، و`OnDealFill` لا يجد نيتها. السجل كيان آخر تماماً: **لا يكتب فوق حيّ**،
وسعته 128 (أكبر من اليومية بالتصميم).

### 11.2 دورة الحياة

```
تحقق (نية صالحة؟) ← بوابة (النوع مطابق؟) ← سعة (خانة حرّة؟)
        │
        └── Reserve(identity, …, bar)  ← الحجز قبل أي إرسال
                 │  state = PENDING
                 ├── Send() فشل صريح       → REJECTED   (GATEWAY_REFUSED)      قابل للإفراج
                 ├── Send() بلا تذكرة      → UNKNOWN    (UNKNOWN_OUTCOME)      محتجز
                 ├── Send() + retcode 0    → ACCEPTED                        محتجز
                 └── Send() + fill سعر     → FILLED (mock إن لم يكن gw_real)  يُفرج بعد المصالحة
                          │
        OnTradeResult(ticket) ── retcode → حالة (تعيين فقط، بلا إعادة إرسال)
        OnDealFill(order, deal) ── الصفقة → تراكم مقصوص + فائض منفصل
                          │
        ReleaseTerminal() (بداية كل شمعة): REJECTED · EXPIRED · FILLED مُصالح فقط
```

### 11.3 قواعد ثابتة

1. `Reserve()` هو نقطة السعة الوحيدة: `-1` تعني «ممتلئ» (و`FullRefusals++`) أو «الهوية محجوزة»
   (`Duplicate++`)، ولا كتابة فوق خانة مشغولة.
2. `MAX_OPEN` = `max(registry.OpenCount(), gateway.OpenCount())`: السجل يمنع تجاوز عدد الأوامر
   غير المحسومة، والبوابة تبقى طبقة مستقلة ثانية.
3. `UNKNOWN` و`PARTIAL` لا يُفرجان ولا يتقادمان: تبقى الخانة محتجزة حتى تأتي حقيقة (صفقة/retcode).
4. `FILLED` نهائية: `ApplyState` يرفض تخفيضها، ويُحدَّث الحجم فقط.
5. `deal_overflow` (فشل تسجيل تذكرة صفقة) يمنع الإفراج: الحجم غير موثوق.
6. لا إعادة محاولة لأي نتيجة غير محسومة، ولا افتراض أن مهلة = إلغاء.
7. اليومية لا تُقرأ للحالة؛ تُكتب فقط (`Mirror`) وتُتخطّى إن دارت.

### 11.4 السجلات

`[REGISTRY]` عند التهيئة (السعة، سياسة الرفض، لا إخلاء)، وفي الملخّص:
`capacity=… | open=… | reserved=… | released=… | full_refusals=… | duplicate_identities=… | peak=…`.

### 11.5 ما لا يفعله السجل

- لا يحفظ في ملف: إعادة التشغيل تُفرغه (R6 تصميم فقط).
- لا يُصلح أمراً: لا إعادة إرسال، لا تعديل SL/TP، لا إلغاء تلقائي (الإلغاء في `ExpireOld` عبر البوابة فقط).
- لا يُصنّف ربحاً أو خسارة: لا يعرف سعر الدخول الحالي ولا النتيجة.
