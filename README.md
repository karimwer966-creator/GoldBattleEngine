# GoldBattleEngine — محرّك تحليل وتنفيذ لـ XAUUSD على MetaTrader 5

> **English summary.** An MT5 Expert Advisor for XAUUSD only: market data → ATR/levels →
> battle events → story → control → decision → risk → execution → gateway. Execution is
> **DEMO-only** and locked behind three independent switches; real sending is never
> authorized by design. The active-order registry (D5) is implemented; restart recovery
> (R6) is design-only and the EA reports `RECOVERY_NOT_SUPPORTED`.
> **Status: not validated in the current environment** — no MetaEditor/MT5 here, so no
> compile, test or tester result is claimed. See `docs/AUDIT_DEMO_READINESS.md`.

---

## ما هذا المستودع

إكسبيرت واحد (`GoldBattleEngine.mq5`) + طبقاته في ترويسات `.mqh`، و16 حزمة اختبار في `Tests/`.
الرمز الوحيد المسموح به `XAUUSD` (حارس رمز عند التهيئة). لا تداول حقيقي: كل مسار الإرسال
الحقيقي مقفل بثلاثة شروط معاً + وضع حساب Demo.

## حالة النسخة — v1.20.4 (D5 + قرار v2)

| البند | الحالة |
|---|---|
| التحليل (بيانات/ATR/مستويات/معارك/قصة/تحكّم/قرار) | مُنفَّذ ومُوصَّل في المسار الحي |
| المخاطرة (حجم من مواصفات الوسيط، تقريب لأسفل، رفض عند تعذّر الحساب) | مُنفَّذ |
| التنفيذ على الوهمي (dry-run) | مُنفَّذ |
| التنفيذ الحقيقي | **مقفل بالتصميم** (لا مُدخل يسمح بحساب REAL) |
| D5 — سجل الأوامر النشطة | **مُنفَّذ على هذا الفرع** — لم يُترجم بعد في بيئة العمل |
| قرار v2 — اتساق بنيوي + حصر الاتجاه (`BUY_ONLY`) | **مُنفَّذ على هذا الفرع** — افتراضات الإنتاج تبقى خاملة |
| مخاطرة v2 — لقطة حساب حيّة كل شمعة (`InpRiskLiveSnapshot`) | **مُنفَّذ**؛ مجمّدة في التيستر عمداً |
| R6 — الاستئناف بعد إعادة التشغيل | **تصميم فقط** ⇒ `RECOVERY_NOT_SUPPORTED` معلن |
| تحقق مترجم/اختبارات/تيستر | **غير مُنفَّذ هنا** (لا MetaEditor/MT5) |

## خريطة الملفات

| المسار | الدور |
|---|---|
| `GoldBattleEngine.mq5` | الـEA: مدخلات، تهيئة، `OnTick`، `OnTradeTransaction`، سطور السجل |
| `Core/` | `Types.mqh` (الثوابت/التعدادات)، `DataManager.mqh` (شموع مغلقة فقط)، `ConfigFingerprint.mqh`، `Performance.mqh` |
| `Analysis/VolatilityAnalyzer.mqh` | `CIncrementalATR` تزايدي |
| `DataStructures/` | `EventStore` (سجل أحداث دائم)، حلقات، نوافذ، `ZoneIndex` |
| `Intelligence/` | `MarketStateMachine`, `LevelBook`, `LevelSync`, `BattleDetectors`, `BattleTracker`, `ControlAnalyzer`, `StoryEngine`, `DecisionEngine` |
| `Risk/` | `RiskTypes`, `RiskAdapter` (من الوسيط)، `RiskManager` (الحجم/الحدود) |
| `Execution/` | `ExecTypes`, `ActiveOrderRegistry` (D5), `TradeExecutor`, `ExecLedger`, `ExecState`, `Gateway`, `RealGateway` |
| `Tests/` | 16 حزمة؛ المستويات في `docs/DEMO_TEST_GUIDE.md` §8 |
| `Presets/` | `GoldBattleEngine_demo_test.set` (تكوين ديمو اختباري، لا استراتيجية) |
| `docs/` | مراجعة، تصميم، تدقيق، دليل تشغيل |

## المسار (بار مغلق واحد)

```
CMarketData (shift ≥ 1)                                    ← لا شمعة جارية، لا نظر للمستقبل
   └─ CIncrementalATR ─ GBE_SyncLevels(CLevelBook) ─ Detect(BattleDetectors) → CBattleTracker
         └─ Record(MarketEvent) → CEventStore(ملف) + الذاكرة
               ├─ CStoryEngine     (أحداث المعركة → قصة)
               ├─ CControlAnalyzer (نافذة موزونة + هستيريسيس)
               │    └─ CDecisionEngine (BUY/SELL/WATCH/NO_SIGNAL + أسباب)
               │         └─ CRiskManager (حجم/وقف/هدف + حدود)
               │              └─ CTradeExecutor::OnBar → CGBE_Gateway::Send
               │                   ├─ Reserve() قبل Send()   ← D5
               └─ CMarketStateMachine (تشخيص فقط؛ لا يغذّي القرار)
OnTradeTransaction ─→ OnTradeResult / OnDealFill  (تعيين حالة فقط، بلا إعادة إرسال)
```

## البناء والاختبار

1. انسخ الشجرة كما هي إلى `MQL5/Experts/` (الترويسات نسبية).
2. اتبع ترتيب الترجمة في `docs/DEMO_TEST_GUIDE.md` §2 (يبدأ بـ`TestRegistry`).
3. صفر أخطاء وصفر تحذيرات.
4. شغّل الاختبارات كـScripts: 15 حزمة لا تحتاج طرفية، و`TestLevels` يحتاج تاريخاً حقيقياً.
5. التيستر: سجّل «started with inputs» + سطر `Model` ولا تقارن بتشغيل بلا نموذج.

## الأمان (أربع طبقات مستقلة)

1. **وضع الحساب**: Demo فقط؛ REAL/CONTEST/مجهول ⇒ رفض `NOT_DEMO` قبل أي إرسال.
2. **قفل الإفراج + إذن الإرسال + `AUTO`**: ثلاثة شروط معاً، وإلا فالبوابة جافة.
3. **السجل**: أمر لا يمكن تتبّعه لا يُرسل (الحجز قبل الإرسال)، والامتلاء يرفض قبل البوابة.
4. **بلا إعادة محاولة**: كل نتيجة غير محسومة `UNKNOWN` تحتجز خانتها ولا تتقادم أبداً.

## حدود معلنة

- لا إدارة مراكز: لا تتبّع، لا إغلاق جزئي، لا تعديل SL/TP بعد الإرسال.
- لا استئناف بعد إعادة التشغيل (R6 تصميم فقط).
- اليومية (64) تشخيصية فقط؛ السجل (128) هو المرجع.
- عتبات محلّل التحكّم وقواعد حالة السوق قيم مبدئية غير معايَرة (معلنة في اللوج).
- لا ربحية مُدّعاة من أي اختبار؛ نتائج التيستر ليست اختباراً أمامياً.

## فهرس الوثائق

| الملف | المحتوى |
|---|---|
| `docs/AUDIT_DEMO_READINESS.md` | تدقيق الديمو-جاهزية: 20 وحدة، عيوب، قرارات، تحقق |
| `docs/HANDOFF_v1.20.md` | خطوات F7، حدود، وتغيّرات v1.20.1/2/3 |
| `docs/DESIGN_STAGE_E.md` | تصميم التنفيذ + §11 سجل الأوامر (D5) |
| `docs/REPLAY_AND_RECOVERY.md` | الإعادة، الاستئناف، ولماذا R6 مؤجّل |
| `docs/DEMO_TEST_GUIDE.md` | ترتيب الترجمة، مستويات الاختبار، فخّ التيستر |
| `docs/AUDIT_v1.19.md`, `docs/AUDIT_COMPLETENESS.md`, `docs/REVIEW_v1.17.md`, `docs/REVIEW_v1.20.md` | مراجعات سابقة |
