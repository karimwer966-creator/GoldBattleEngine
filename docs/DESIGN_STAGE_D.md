# المرحلة D — طبقة المخاطرة (Risk): وثيقة تصميم

**الحالة:** تصميم مكتوب **قبل** الكود، بموجب تفويض المالك (2026-11-28): تصميم + كود للمراحل D/E/F،
مع منع صريح لاختراع سياسة تداول أو حدود مالية أو أوامر وسيط.
**مرجع الكود:** الفرع `arena/700951aa-goldbattleengine` عند `878095d` (بعد v1.19).
**قاعدة حاكمة في هذه الوثيقة:** كل سلوك مالي غير محدَّد من المالك **يفشل مغلقاً (fail closed)**؛
لا قيمة افتراضية «معقولة»، ولا حد مُخترع، ولا وقف/حجم/هدف يُستنتج من السوق.

---

## 1. ما هي هذه الطبقة وما ليست

**هي:** بوابة قرار ثانية بعد `CDecisionEngine`. تأخذ مرشّحاً واحداً + مواصفات الرمز + لقطة حساب
+ معاملات يضعها المالك، وتُعيد **قبولاً أو رفضاً صريحاً مع رمز سبب**، وحجماً وسعرَي وقف/هدف محسوبين
من أرقام المالك فقط.

**ليست:**
- ليست مصدر اتجاه (الاتجاه يأتي من `Decision` وحده).
- ليست مصدر عتبة أو نسبة أو مبلغ: `max_risk_money`, `volume_lots`, `sl_points`, `max_positions`
  كلها مدخلات مستخدم؛ قيمتها الافتراضية `0` = **غير مهيّأ ⇒ رفض**.
- لا تفتح أمراً، ولا تتكلّم مع الوسيط، ولا تقرأ السوق مباشرة (كل قراءة منصّة معزولة في `RiskAdapter`).
- لا تكتب حدثاً في `EventStore`, ولا تسحب معرّفاً من `CEventIdGenerator`, ولا تدخل في أي من البصمات القائمة.

## 2. عقد البيانات (POD فقط، بلا `string`, بلا مصفوفات ديناميكية)

| البنية | الحقول | من يملؤها |
|---|---|---|
| `SymbolSpec` | `point, tick_size, tick_value, contract_size, volume_min, volume_max, volume_step, digits, stops_level, freeze_level, spread_points, valid` | `RiskAdapter` (من `SymbolInfo*`) أو الاختبار |
| `AccountSnapshot` | `equity, balance, margin_free, margin_required, open_positions, server_time` | `RiskAdapter` |
| `RiskRequest` | `has_candidate, direction, tf, kind, price, bar_time, story_first_id, story_last_id, evidence_count, evidence[8]` | طبقة التكامل من `DecisionResult` |
| `RiskParams` | `enabled, volume_lots, sl_points, tp_points, max_risk_money, max_positions, max_margin_pct, dup_window_bars, cooldown_bars` | المالك (مدخلات EA) |
| `RiskResult` | `approved, reason, direction, tf, kind, price, volume, sl_price, tp_price, risk_money, risk_pct, margin_required, bar_time, story ids, evidence[]` | `CRiskManager` |

**لماذا `RiskRequest` وليس `DecisionResult` مباشرة؟** حتى لا تعتمد طبقة المخاطرة على ترويسة طبقة القرار
(تبعية اتجاهها Decision → Risk → Execution، لا العكس). المحوّل في EA ينسخ الحقول صراحةً، والنسخ نفسه
يُختبر في المرحلة F.

## 3. خط الأنابيب وترتيبه (ثابت، لا يُعاد ترتيبه بلا رفع إصدار المنطق)

لكل نداء `Evaluate()` — **مرة واحدة لكل شمعة مغلقة، بعد `g_decision.OnBar`**:

| # | الفحص | رمز الرفض |
|---|---|---|
| 1 | الطبقة مطفأة | `DISABLED` |
| 2 | لا مرشّح (`has_candidate=false`) أو الاتجاه ليس BUY/SELL | `NO_REQUEST` |
| 3 | `volume_lots<=0` أو `max_risk_money<=0` أو `max_positions<=0` | `NOT_CONFIGURED` |
| 4 | `sl_points<=0` (لا وقف ⇒ لا يمكن قياس المخاطرة) | `NO_STOP` |
| 5 | `SymbolSpec` غير صالح | `BAD_SPEC` |
| 6 | `equity<=0` | `ACCOUNT_INVALID` |
| 7 | `volume_lots < volume_min` | `VOLUME_BELOW_MIN` |
| 8 | `volume_lots > volume_max` | `VOLUME_ABOVE_MAX` |
| 9 | الحجم ليس من مضاعفات `volume_step` | `VOLUME_NOT_STEP` |
| 10 | `sl_points < stops_level` | `STOP_TOO_CLOSE` |
| 11 | داخل `cooldown_bars` من آخر قبول | `COOLDOWN` |
| 12 | نفس المستوى (`tf,kind,price`) قُبل قبل أقل من `dup_window_bars` | `DUPLICATE_LEVEL` |
| 13 | `risk_money > max_risk_money` | `RISK_OVER_BUDGET` |
| 13b | ميزانية تراكمية مفعّلة والانكشاف مجهول | `EXPOSURE_UNKNOWN` |
| 13c | `open_risk + risk > max_open_risk_money` | `EXPOSURE_OVER` |
| 14 | `open_positions >= max_positions` | `MAX_POSITIONS` |
| 15 | `max_margin_pct>0` والهامش المطلوب مجهول | `MARGIN_UNKNOWN` |
| 16 | `margin_required > equity * max_margin_pct` | `MARGIN_OVER` |
| — | خلاف ذلك | `OK` (قبول) |

الرموز **إضافية فقط** (`ENUM_GBE_RISK_REASON`): تُضاف في النهاية، ولا يُعاد ترتيب موجود، لأنها تُطبع في
السجل. العدد الحالي 17.

## 4. الحساب الخالص (بدون أي رقم مخترع)

```
distance_price = sl_points * spec.point
ticks          = distance_price / spec.tick_size          (spec.tick_size > 0 مفروض في Ok())
risk_money     = ticks * spec.tick_value * volume
risk_pct       = risk_money / equity
sl_price       = price - sl_points*point   (BUY)
                 price + sl_points*point   (SELL)
tp_price       = tp_points>0 ? (price + tp_points*point للشراء، price - ... للبيع) : 0
volume         = (round(volume_lots / step)) * step      (بعد اجتياز فحص المضاعفة)
```

- `NormalizeVolume(v, spec, out)` دالة ساكنة خالصة: ترفض ما هو خارج الشبكة أو خارج المضاعفة،
  ولا تقصّ أبداً. يستهلكها المدير والاختبارات معاً.
- **الميزانية التراكمية اختيارية**: `max_open_risk_money = 0` يعني البوابة مطفأة؛ وعند تشغيلها يكون
  الانكشاف مجهولاً ⇒ رفض (`EXPOSURE_UNKNOWN`) لا تجاوز. الانكشاف يُحسب في `RiskAdapter` من وقف كل مركز.
- **مقارنة الميزانية مقارنة صارمة `>`**: `risk_money == max_risk_money` **يُقبل** (قاعدة L-15: لا هوامش،
  لا تقريب، ولا تُطبع القيمتان إلا عند الاختلاف).
- فحص المضاعفة يستعمل تفاوتاً **تمثيلياً فقط** `step * 1e-9` (لأن `0.3/0.1` لا تساوي 3 في الفاصلة العائمة)،
  وهو ليس عتبة تداول ولا يُستخدم في أي قرار مالي آخر.
- لا توجد أي مقارنة بـ ATR أو سبريد أو تقلّب كعتبة: السبريد يُقرأ تشخيصياً ويُطبع، ولا يرفض شيئاً.

## 5. الحتمية والإصدار والبصمة

- `#define GBE_RISK_LOGIC_VERSION 1` — يُرفع كلما تغيّرت **نتائج** الطبقة.
- بصمة مستقلة `RiskFingerprint()`: الإصدار + كل حقل في `RiskParams` (بما فيه `enabled`).
- بصمة حالة داخلية `CRiskManager::Fp()` تراكمية: تُخلط بعد **كل** شمعة (القبول، السبب، الاتجاه،
  الإطار، النوع، الحجم، المخاطرة، العدّادات) — قابلة للمقارنة حياً/إعادة إنتاج.
- **لا تدخل** `EFAAEAF1CE71C0B0` ولا `6F32040EB3005BAE` ولا بصمة القصة أو القرار، ولا يُمسّ ملف الأحداث.
- لا وقت نظام، لا عشوائية، لا اعتماد على ترتيب الفتحات: كل شيء دالة في (المدخلات، اللقطة، العدّادات).

## 6. عزل المنصّة — `RiskAdapter`

- الملف الوحيد الذي يستدعي `SymbolInfoDouble/Integer`, `AccountInfoDouble`, `PositionsTotal`, `OrderCalcMargin`.
- `Load(symbol, SymbolSpec&)` · `LoadAccount(AccountSnapshot&)` · `MarginRequired(is_buy, volume, price, double&)`.
- `margin_required` يبقى `0` ما لم يُستدعَ `MarginRequired`؛ وفحص الهامش مطفأ افتراضياً (`max_margin_pct=0`).
  عند تشغيله وغياب الرقم: `MARGIN_UNKNOWN` — **رفض، لا تجاوز**.

## 7. المسار الساخن والذاكرة

- لكل شمعة: فحوص ثابتة O(1) + مسح سجل التكرار (16 خانة ثابتة كحد أقصى).
- الذاكرة: `RiskResult` واحد كعضو + `long m_reason[17]` + سجل 16×4 حقول. لا `new`, لا `ArrayResize`,
  لا نصوص تُبنى إلا عند الطباعة.
- لا شيء من هذا على مسار التِك: `Evaluate` تُنادى من مسار الشمعة فقط.

## 8. سطور السجل (جديدة فقط؛ لا سطر قديم يتغيّر)

```
[RISK] enabled | risk v=1 | volume=%s | sl=%d pts | tp=%d pts | max_risk=%s | max_positions=%d | margin_pct=%.4f | dup=%d bars | cooldown=%d bars | risk config=%s
[RISK] bars=%I64d | approved=%I64d | rejected=%I64d | last=bar:%s tf:%s kind:%s dir:%s volume=%.2f sl:%.3f tp:%.3f risk=%.2f (%.4f%%) | reason=%s | fp=%s
[RISK] replay from store: MATCH | bars=%I64d | approved=%I64d | rejected=%I64d | fp=%s | %.1f ms
[RISK] replay from store: MISMATCH |<field> | live: … | replay: …        (القيمتان فقط عند الاختلاف)
[RISK] replay from store: skipped (<السبب>)
```
عند تعطيل الطبقة (`InpRiskEnabled=false`) لا يُطبع أي سطر `[RISK]` — فيبقى سجل v1.19/V1.18 كما هو
حرفياً، وهذا يخالف عمداً نمط «سطر enabled دائماً» في وثيقة C (D2 قائمة كخلل معروف، لا يُعالج هنا).

## 9. الاختبارات — `Tests/TestRisk.mq5` (11 مجموعة، بلا أي قراءة منصّة)

`TestRiskInert` · `TestRiskNotConfigured` · `TestRiskSpec` · `TestRiskVolume` · `TestRiskStops` ·
`TestRiskMoney` · `TestRiskGates` · `TestRiskMargin` · `TestRiskDuplicate` · `TestRiskProvenance` ·
`TestRiskDeterminism`.

`RiskAdapter` **بلا اختبار وحدة مباشر** (يقرأ منصّة)؛ يُمارَس في تشغيل EA بالمرحلة F — يُعلن ذلك صراحةً
كما في H-01.

## 10. قرارات غير محسومة + افتراضات مُعلنة (كلها تفشل مغلقاً)

1. **عملة الحساب = عملة المخاطرة.** `max_risk_money` بعملة الحساب؛ لا تحويل عملات في هذه المرحلة.
2. **`tick_value` من الوسيط** هو أساس تقييم الحركة؛ لو أعاد الوسيط 0 ⇒ `BAD_SPEC` ⇒ رفض.
3. **الوقف إلزامي**: لا تُقبل صفقة بلا وقف (`NO_STOP`)، لأن المخاطرة بلا وقف غير قابلة للقياس.
4. **الهدف اختياري** (`tp_points=0` ⇒ `tp_price=0`)، ولا يدخل في أي حساب مخاطرة.
5. **لا تنفيذ جزئي، لا انزلاق، لا عمولة** في هذه المرحلة: المخاطرة المعروضة هي المخاطرة الاسمية عند الوقف.
   **الوقف ليس ضماناً لأقصى خسارة**: الانزلاق والفجوات وأسعار التنفيذ الأسوأ تجعل الخسارة الفعلية أكبر من
   `risk_money`، وقد يُرفض الوقف/الهدف عند الوسيط إذا كان قريباً من `SYMBOL_TRADE_STOPS_LEVEL`.
6. **الهامش مجهول = رفض** عند تشغيل الفحص فقط.
7. **`max_positions` إلزامي** (0 = غير مهيّأ ⇒ رفض) لأن «بلا حد» قيمة مالية مخترعة.
8. **التكرار بالمستوى** يُقاس بسجل داخلي للسعة 16، لا بقراءة المراكز من المنصّة (المرحلة F قد توسّعه).
9. **سعر المستوى يُقارن تساوياً تاماً** في فحص التكرار: القيمة منسوخة بايتاً من `StoryBattle`، فأي تفاوت
   سيكون خطأً لا حماية.
10. **`max_risk_money` حدّ لكل صفقة على حدة**، لا ميزانية تراكمية: لا يوجد في هذه المرحلة نموذج تعرّض
    إجمالي (ولا يُخترع). من يريد سقفاً تراكمياً يضيفه في مرحلة لاحقة بتفويض صريح ومدخل خاص به.
11. **سجل التكرار داخلي (16 خانة)** ولا يقرأ المراكز المفتوحة؛ فحص `max_positions` يعتمد على
    `AccountSnapshot.open_positions` الذي يملؤه `RiskAdapter` من `PositionsTotal()` — وهذا يشمل كل رموز
    الحساب، لا الرمز الحالي؛ يُعلن ذلك لأنه قد يرفض صفقة بسبب مراكز رمز آخر (اختيار «يفشل مغلقاً»).
12. **D1 و D2 من مراجعة v1.19 أُغلقا في v1.20** (أنظر `docs/REVIEW_v1.20.md` §3): صار `InpDecRequireControl`
    من نوع `enum NONE/AGREE` كما تنصّ `DESIGN_STAGE_C §2.4`، وصار سطر `[DECISION] enabled` يظهر دائماً
    ويحمل `enabled=%s` كما تنصّ `§8`. تبدّل السطر موثّق ومقصود (تصحيح خلل مسجّل)، وملفات `.set` القديمة
    التي تحمل `InpDecRequireControl=false/true` يجب تحديثها إلى `0/1`.

## 11. F7 عند التنفيذ

`Tests/TestRisk.mq5` (جديد) + `GoldBattleEngine.mq5` عند ربط الطبقة (المرحلة F).
`TestDecision`، `TestStory`، `TestControl`، وباقي البرامج: `.ex5` **لا يتغيّر** (لا ترويسة مشتركة تغيّرت).

## 12. التبعية الصريحة القادمة

`Decision → Risk → Execution`. المرحلة E تُستهلك `RiskResult` فقط، ولا تعيد تقييم المخاطرة.
إن ظهر تعارض (مثلاً حجم محسوب لا يقبله الوسيط) فالمرحلة E **ترفض** ولا تصحّح الحجم من عندها.
