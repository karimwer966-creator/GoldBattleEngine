#property copyright "GoldBattleEngine"
#property version   "1.20"
// v1.20 (phase 7): decision, risk gates, and execution lifecycle verification.
// الإرسال الحقيقي ممكن على حساب تجريبي فقط، ويحتاج ثلاثة مفاتيح معاً:
//   InpExecMode=AUTO + InpExecReleaseLock=true + InpExecAllowRealSend=true
// مع InpExecDemoOnly=true (افتراضي) يُرفض أي حساب حقيقي برمز NOT_DEMO.
// بالافتراضيات (كلها مطفأة) لا يوجد إرسال ولا يتغيّر أي سطر من سطور النسخة السابقة.

#include "Core/Types.mqh"
#include "Core/Performance.mqh"
#include "Core/DataManager.mqh"
#include "Core/ConfigFingerprint.mqh"
#include "DataStructures/RingBuffer.mqh"
#include "DataStructures/EventStore.mqh"
#include "Analysis/VolatilityAnalyzer.mqh"
#include "Intelligence/MarketStateMachine.mqh"
#include "Intelligence/LevelBook.mqh"
#include "Intelligence/LevelSync.mqh"
#include "Intelligence/BattleTracker.mqh"
#include "Intelligence/ControlAnalyzer.mqh"
#include "Intelligence/StoryEngine.mqh"
#include "Intelligence/DecisionEngine.mqh"
#include "Risk/RiskTypes.mqh"
#include "Risk/RiskManager.mqh"
#include "Risk/RiskAdapter.mqh"
#include "Execution/ExecTypes.mqh"
#include "Execution/Gateway.mqh"
#include "Execution/RealGateway.mqh"
#include "Execution/TradeExecutor.mqh"
#include "Execution/ExecState.mqh"
#include "Execution/ExecRecovery.mqh"

// سعة مصفوفة أحداث الشمعة الواحدة. الحد الأقصى النظري من المتتبّع:
// 3 أحداث لكل مستوى (Attack/Defense + EVICTED + Break/Rejection) × (GBE_NTF*2) مستوى
// + حتى InpMaxBattles حدث EXPIRED. لذلك يُرفض InpMaxBattles الأكبر من (GBE_OUT_CAP - 30).
#define GBE_OUT_CAP     256
#define GBE_OUT_RESERVE (3 * GBE_NTF * 2)
#define GBE_TF_SCAN_MAX 64   // CB-05: max rows read per timeframe per closed M5 bar (bounded, self-healing)

input ENUM_GBE_EXEC_MODE InpExecMode  = GBE_EXEC_DISABLED;  // وضع التنفيذ (افتراضي: معطّل)
input int                InpM5Bars    = 10000;              // عمق تاريخ M5
input int                InpHtfBars   = 1000;               // عمق تاريخ الأطر الأعلى
input int                InpAtrPeriod = 14;                 // فترة ATR (M5)
input bool               InpLogEvents = false;              // تسجيل الأحداث في ملف ثنائي
input bool               InpProfile   = true;               // قياس الأداء (أطفئه عند قياس السرعة)

// ---- كواشف المعركة ----
// تنبيه: القيم الافتراضية أدناه تقنية لتجربة خط المعالجة فقط، وليست معايَرة على الذهب.
input bool               InpDetect      = true;             // تشغيل كواشف Attack/Defense/Break/Rejection
input int                InpWinD1       = 5;                // نافذة مستويات D1  (0 = غير مستخدم)
input int                InpWinH4       = 10;               // نافذة مستويات H4
input int                InpWinH1       = 24;               // نافذة مستويات H1
input int                InpWinM15      = 48;               // نافذة مستويات M15
input int                InpWinM5       = 0;                // نافذة مستويات M5
input double             InpAttackK     = 0.5;              // الاختراق: مضاعف ATR
input double             InpTailRatio   = 0.5;              // الدفاع: نسبة الذيل إلى المدى (0..1]
input int                InpBreakCloses = 2;                // الكسر: عدد الإغلاقات المتتالية
input int                InpExpireBars  = 24;               // شموع الخمول قبل انتهاء المعركة
input int                InpMaxBattles  = 64;               // سعة المعارك النشطة (تقني)
// CB-05: strength = range / ATR. false = legacy behaviour: every level is
// normalised by the single M5 ATR (the v1.20 baseline, fingerprint unchanged).
// true = each level is normalised by the ATR of its own timeframe.
input bool               InpAtrPerTimeframe = false;        // تطبيع القوة بـATR كل إطار (يغيّر الأحداث ⇒ أرشفة)

// ---- محلّل السيطرة (Control Analyzer) ----
// يقرأ أحداث المعركة فقط. الأوزان 1.0 = محايد تقنياً (لا تفضيل).
// العتبة والـ hysteresis أرقام placeholder اعتباطية وليست معايَرة: عايِرهما قبل أي استخدام للتصنيف.
input bool               InpControl         = true;         // تشغيل محلّل السيطرة
input int                InpCtrlWindowBars  = 288;          // طول النافذة: آخر N شمعة M5 مغلقة (بالعدد لا بالزمن)
input double             InpCtrlWAttack     = 1.0;          // وزن نوع Attack
input double             InpCtrlWDefense    = 1.0;          // وزن نوع Defense
input double             InpCtrlWBreak      = 1.0;          // وزن نوع Break
input double             InpCtrlWRejection  = 1.0;          // وزن نوع Rejection
input double             InpCtrlWD1         = 1.0;          // وزن إطار D1
input double             InpCtrlWH4         = 1.0;          // وزن إطار H4
input double             InpCtrlWH1         = 1.0;          // وزن إطار H1
input double             InpCtrlWM15        = 1.0;          // وزن إطار M15
input double             InpCtrlWM5         = 1.0;          // وزن إطار M5
input double             InpCtrlThreshold   = 0.20;         // عتبة التنازع (placeholder غير معايَر)
input double             InpCtrlHysteresis  = 0.05;         // تهدئة التذبذب (placeholder غير معايَر)

// ---- محرك القصة (Story Engine) ----
// لا عتبات ولا أوزان في هذه الطبقة: لا شيء قابل للمعايرة هنا.
// سعته = InpMaxBattles، وله بصمة وإصدار منطق مستقلان عن بصمة ملف الأحداث.
input bool               InpStory          = true;         // تشغيل محرك القصة (يحتاج InpDetect=true)

// ---- طبقة القرار (Decision) ----
// ممنوع أن تخترع هذه الطبقة استراتيجية: الاتجاه يأتي من سياستين تحددهما أنت فقط.
// الافتراضيان NO_SIGNAL = الطبقة لا تُنتج أي مرشّح إطلاقاً (لا شراء ولا بيع).
// لا يوجد هنا أي حجم أو وقف أو هدف أو حد مخاطرة: هذه ليست مسؤولية هذه الطبقة.
input bool               InpDecEnabled      = false;                    // تشغيل طبقة القرار (يحتاج InpStory=true)
input ENUM_GBE_DEC_POLICY InpDecBrokenPolicy   = GBE_DEC_NO_SIGNAL;    // معنى المستوى المكسور (أنت تحدده)
input ENUM_GBE_DEC_POLICY InpDecUnbrokenPolicy = GBE_DEC_NO_SIGNAL;    // معنى المستوى غير المكسور (أنت تحدده)
// بوابة السيطرة كما في DESIGN_STAGE_C §2.4: نوعها enum لا bool.
enum ENUM_GBE_CTRL_GATE
{
   GBE_CTRL_IGNORED = 0,   // لا فيتو: تصنيف السيطرة يُنسخ ولا يُحكم
   GBE_CTRL_AGREE   = 1    // فيتو: لا مرشّح إلا إذا وافق تصنيف السيطرة الاتجاه
};
input ENUM_GBE_CTRL_GATE InpDecRequireControl = GBE_CTRL_IGNORED;          // فيتو السيطرة (NONE/AGREE)
input int                InpDecMinStoryEvents = 1;                      // أقل عدد أحداث في القصة (الحد الرياضي = 1)
input int                InpDecMaxCandidates  = 1;                      // 0 = كتم؛ نُبلّغ مرشّحاً واحداً لكل شمعة على الأكثر
input int                InpDecCooldownBars   = 0;                      // 0 = بلا تهدئة (لا مسافة مخترعة)
input bool               InpDecLogEveryBar    = false;                  // سطر تشخيصي لكل شمعة (سجل كبير)
input bool               InpDecRequireCoherence = true;                  // v2: اتجاه السياسة يجب ألا يناقض هندسة المستوى (كسر سقف=صعود، كسر أرضية=هبوط)
input ENUM_GBE_DEC_ALLOWED_DIR InpDecAllowedDirection = GBE_DEC_ALLOW_BOTH; // v2: فلتر اتجاه صلب (BOTH/BUY_ONLY/SELL_ONLY)

// ---- طبقة المخاطرة (Risk) ----
// لا حد مالي واحد هنا له قيمة افتراضية «معقولة»: كلها 0 = غير مهيّأ ⇒ رفض صريح.
input bool               InpRiskEnabled         = false;   // تشغيل المخاطرة (يحتاج InpDecEnabled)
input double             InpRiskVolumeLots      = 0.0;     // الحجم باللوت (0 = غير مهيّأ)
input int                InpRiskSlPoints        = 0;       // الوقف بالنقاط (0 = لا وقف ⇒ رفض)
input int                InpRiskTpPoints        = 0;       // الهدف بالنقاط (0 = بلا هدف)
input double             InpRiskMaxRiskMoney    = 0.0;     // أقصى مخاطرة للصفقة (عملة الحساب)
input double             InpRiskMaxOpenRisk     = 0.0;     // ميزانية تراكمية (0 = البوابة مطفأة)
input int                InpRiskMaxPositions    = 0;       // أقصى عدد مراكز (0 = غير مهيّأ ⇒ رفض)
input double             InpRiskMaxMarginPct    = 0.0;     // 0 = فحص حدّ الهامش مطفأ، وإلا (0,1]
input double             InpRiskMaxSpreadPoints = 0.0;     // 0 = مطفأ؛ إرسال DEMO الحقيقي يشترط حداً صريحاً > 0
input double             InpRiskMinRR           = 0.0;     // 0 = مطفأ؛ إرسال DEMO الحقيقي يشترط نسبة موجبة صريحة
input double             InpRiskMaxDailyLossMoney = 0.0;    // سقف خسارة يومية؛ 0 = مطفأ، DEMO الحقيقي يشترط قيمة موجبة
input int                InpRiskEntrySlippageBufferPoints = 0; // احتياطي انزلاق سلبي، يضاف للمخاطرة ويخصم من RR
input int                InpRiskDupBars         = 0;       // نافذة منع تكرار المستوى (0 = مطفأة)
input int                InpRiskCooldownBars    = 0;       // تهدئة بين القبولات (0 = مطفأة)
input bool               InpRiskLogEveryBar     = false;   // سطر تشخيصي لكل شمعة
input bool               InpRiskLiveSnapshot    = true;    // v1.20.4: اقرأ لقطة الحساب/المراكز من المنصّة كل شمعة (حيّ فقط؛ التيستر يبقى مجمّداً)

// ---- طبقة التنفيذ (Execution) ----
// الإرسال الحقيقي يحتاج المفاتيح الثلاثة معاً (AUTO + القفل + الإذن) وإلا فالبوابة جافة.
// إشارة اختبار السباكة فقط (ليست استراتيجية ولا تدخل محرّك القرار).
enum ENUM_GBE_TESTSIG
{
   GBE_TESTSIG_OFF       = 0,
   GBE_TESTSIG_ALTERNATE = 1
};

input bool               InpExecEnabled         = false;   // تشغيل التنفيذ (يحتاج InpRiskEnabled)
input int                InpExecMaxOpen         = 0;       // أقصى ما تفتحه البوابة (0 = غير مهيّأ ⇒ رفض)
input int                InpExecCloseConfirmBars = 0;      // نافذة تأكيد الإغلاق بالشموع (0 = مثل مهلة الصفقة ×1)
input int                InpExecTimeoutBars     = 12;      // مهلة الصفقة المفتوحة بالشموع (12 = افتراضي الإنتاج، 0 = غير مهيّأ ⇒ رفض)
input int                InpExecDedupBars       = 0;       // نافذة منع تكرار النية (0 = مطفأة)
input bool               InpExecKillSwitch      = false;   // مفتاح إيقاف: يرفض كل شيء أولاً
input bool               InpExecReleaseLock     = false;   // قفل الإفراج (true فقط لاختبار تجريبي صريح)
input bool               InpExecAllowRealSend   = false;   // إذن الإرسال الحقيقي (منفصل عن القفل)
input bool               InpExecDemoOnly        = true;    // البوابة الحقيقية: حساب تجريبي فقط
input ulong              InpExecMagic           = 0;       // معرّف الطلبات (0 = غير مهيّأ للبوابة الحقيقية)
input bool               InpExecLogEveryBar     = false;   // سطر تشخيصي لكل شمعة
input bool               InpExecPersistState    = false;   // حفظ/تحميل أرضية إعادة التشغيل (ملف صغير)
input string             InpExecStateFile       = "GBE_exec_state.bin";  // اسم الملف في MQL5/Files
input int                InpExecDeviationPts    = 0;       // انحراف السعر المسموح (نقاط) — قرارك أنت
input int                InpExecFilling         = 0;       // طريقة التنفيذ: 0=auto 1=FOK 2=IOC 3=RETURN
input group "===== إشارة اختبار السباكة (ليست استراتيجية) ====="
input ENUM_GBE_TESTSIG   InpTestSignal          = GBE_TESTSIG_OFF;   // OFF = لا شيء يُصطنع
input bool               InpTestSignalAck       = false;   // تأكيد صريح مطلوب لتشغيلها

CDataManager              g_data;
CRingBuffer<MarketEvent>  g_events;      // الذاكرة القصيرة (Hybrid)
CEventStore               g_store;       // السجل التاريخي (Hybrid)
CEventIdGenerator         g_ids;
CIncrementalATR           g_atr;
CIncrementalATR           g_atr_tf[GBE_NTF];   // CB-05: one ATR per timeframe (D1..M5), only when InpAtrPerTimeframe
datetime                  g_atr_last[GBE_NTF]; // CB-05: last bar consumed per timeframe
CMarketStateMachine       g_sm;
CLevelBook                g_book;
CBattleTracker            g_battles;
CControlAnalyzer          g_control;
CStoryEngine              g_story;
CDecisionEngine           g_decision;
CRiskManager              g_risk;
CRiskAdapter              g_risk_adapter;
// 4b: set only once init has fully succeeded. MQL5 calls OnDeinit even after a
// failed OnInit, so without this a refused start would overwrite a good state
// file with a fresh unseeded one -- destroying the very floor that protects the
// next restart.
bool                      g_init_complete = false;

CDryRunGateway            g_gw_mock;     // البوابة الوحيدة المستخدمة في هذه النسخة
CRealGateway              g_gw_real;     // كاملة ومقفلة
CTradeExecutor            g_exec;
CExecStateStore           g_exec_state;   // أرضية إعادة التشغيل (اختيارية)
RiskParams                g_rp;          // مدخلات المخاطرة (للتهيئة وللبصمة)
ExecParams                g_xp;          // مدخلات التنفيذ (للتهيئة وللبصمة)
SymbolSpec                g_spec;        // لقطة مجمّدة عند التهيئة: نفسها للحي والإعادة
AccountSnapshot           g_acct;        // لقطة مجمّدة: لا تُقرأ المنصّة في الإعادة
ControlParams             g_cp;          // مدخلات المحلّل (تُستعمل أيضاً في فحص Replay)
CPerfProbe                g_probe_tick, g_probe_data, g_probe_bar;

BattleLevel               g_levels[GBE_NTF * 2];
MarketEvent               g_out[GBE_OUT_CAP];
ENUM_GBE_EXEC_MODE        g_mode = GBE_EXEC_DISABLED;

bool   g_warm       = false;   // تم تمرير التاريخ المحمّل على الوحدات التراكمية
bool   g_detect     = false;
bool   g_ctrl_on    = false;
bool   g_story_on   = false;
bool   g_dec_on     = false;   // طبقة القرار
bool   g_risk_on    = false;   // طبقة المخاطرة
bool   g_exec_on    = false;   // طبقة التنفيذ
bool   g_exec_real  = false;   // بوابة حقيقية؟ (تبقى false في هذه النسخة)
ulong  g_fp         = 0;       // بصمة التكوين (تحدد أي ملف أحداث نكمل)
ulong  g_fp_ctrl    = 0;       // بصمة مدخلات المحلّل (لا تدخل في ملف الأحداث)
ulong  g_fp_story   = 0;       // بصمة محرك القصة (لا تدخل في ملف الأحداث)
ulong  g_fp_dec     = 0;       // بصمة طبقة القرار (لا تدخل في ملف الأحداث)
ulong  g_fp_risk    = 0;       // بصمة المخاطرة
ulong  g_fp_exec    = 0;       // بصمة التنفيذ
ulong  g_sym_hash   = 0;       // بصمة الرمز (لأصل النية لا للبصمات القائمة)
long   g_txn_seen   = 0;       // أحداث OnTradeTransaction المستلمة
long   g_txn_applied = 0;      // إشعارات غيّرت معاملة فعلاً (لا الصفقات الغريبة ولا المكرّرة)
int    g_deal_foreign = 0;     // صفقات لا تخصّ أي حجز (تُطبع أول 5 فقط، ثم تُعدّ بصمت)
long   g_acct_refresh  = 0;    // مرات تغيّرت لقطة الحساب فعلاً في التشغيل الحي
long   g_acct_fail     = 0;    // مرات تعذّرت قراءة اللقطة الحيّة
long   g_acct_same     = 0;    // مرات كانت اللقطة مطابقة للسابقة
long   g_data_bad      = 0;    // شموع غير قابلة للاستخدام (INVALID_MARKET_DATA)
long   g_data_wait     = 0;    // مرات انتظار التاريخ (INSUFFICIENT_HISTORY)
bool   g_data_exec_block_noted = false;
long   g_bars_done  = 0;       // شموع M5 المعالجة بعد الـ warm-up
long   g_store_fail = 0;
bool   g_store_exec_block_noted = false;
long   g_store_start = 0;      // عدد سجلات الملف عند بدء هذه الجلسة (بداية Replay)
long   g_n_attack   = 0;
long   g_n_defense  = 0;
long   g_n_break    = 0;
long   g_n_reject   = 0;
long   g_n_expired  = 0;       // أحداث BATTLE_EXPIRED المسجّلة (بعد الـ warm-up)
long   g_n_evicted  = 0;       // أحداث BATTLE_EVICTED المسجّلة (بعد الـ warm-up)
long   g_w_created  = 0;       // عدّادات المتتبّع لحظة انتهاء الـ warm-up (أحداث الـ warm-up لا تُسجَّل)
long   g_w_expired  = 0;
long   g_w_evicted  = 0;
long   g_ctrl_fed   = 0;       // أحداث دخلت المحلّل فعلاً
long   g_ctrl_flips = 0;       // مرات تغيّر التصنيف
long   g_story_fed  = 0;       // أحداث دخلت محرك القصة فعلاً
ENUM_GBE_CONTROL g_ctrl_prev = GBE_CONTROL_CONTESTED;

string CtrlName(const ENUM_GBE_CONTROL c)
{
   if(c == GBE_CONTROL_BUYERS)  return "BUYERS";
   if(c == GBE_CONTROL_SELLERS) return "SELLERS";
   return "CONTESTED";
}

// ترتيب الأطر في ناتج المحلّل: 0=D1 1=H4 2=H1 3=M15 4=M5
string TfShort(const int k)
{
   switch(k)
   {
      case 0:  return "D1";
      case 1:  return "H4";
      case 2:  return "H1";
      case 3:  return "M15";
      case 4:  return "M5";
      default: return "?";
   }
}

// المحلّل يقرأ الأنواع الأربعة فقط. أحداث النهاية (EXPIRED/EVICTED) و NEW_BAR لا تدخله.
bool IsControlEvent(const ENUM_GBE_EVENT_TYPE t)
{
   return t == GBE_EVT_ATTACK || t == GBE_EVT_DEFENSE ||
          t == GBE_EVT_BREAK  || t == GBE_EVT_REJECTION;
}

// محرك القصة يقرأ ما يقرأه المحلّل + حدثي النهاية (لأنهما يُؤرشفان قصة قائمة).
// NEW_BAR و STATE_CHANGE لا يدخلانه، وأحداث النهاية لا تدخل المحلّل أبداً.
bool IsStoryEvent(const ENUM_GBE_EVENT_TYPE t)
{
   return IsControlEvent(t) || t == GBE_EVT_BATTLE_EXPIRED || t == GBE_EVT_BATTLE_EVICTED;
}

// بصمة مستقلة لمحرك القصة: إصدار المنطق + السعة. لا عتبات فيه، فلا شيء آخر يُضاف.
// لا تدخل في بصمة ملف الأحداث عمداً: القصة لا تغيّر الأحداث المسجّلة.
ulong StoryFingerprint()
{
   CFingerprint f;
   f.AddInt("story_ver", GBE_STORY_LOGIC_VERSION);
   f.AddInt("story_cap", InpMaxBattles);
   return f.Value();
}

string DecPolicyName(const ENUM_GBE_DEC_POLICY p)
{
   if(p == GBE_DEC_BUY)  return "BUY";
   if(p == GBE_DEC_SELL) return "SELL";
   return "NO_SIGNAL";
}

string DecName(const ENUM_GBE_DECISION d)
{
   if(d == GBE_BUY)  return "BUY";
   if(d == GBE_SELL) return "SELL";
   return "WATCH";
}

string MarketStateName(const MARKET_STATE state)
{
   switch(state)
   {
      case STATE_BALANCE:             return "BALANCE";
      case STATE_TESTING:             return "TESTING";
      case STATE_REJECTION:           return "REJECTION";
      case STATE_BULLISH_IMBALANCE:   return "BULLISH_IMBALANCE";
      case STATE_BEARISH_IMBALANCE:   return "BEARISH_IMBALANCE";
      case STATE_RETRACEMENT:         return "RETRACEMENT";
   }
   return "UNKNOWN";
}

string DecReasonName(const int r)
{
   switch(r)
   {
      case GBE_DEC_R_DISABLED:         return "DISABLED";
      case GBE_DEC_R_NO_POLICY:        return "NO_POLICY";
      case GBE_DEC_R_NO_STORY:         return "NO_STORY";
      case GBE_DEC_R_STORY_TOO_YOUNG:  return "STORY_TOO_YOUNG";
      case GBE_DEC_R_CONTROL_CONFLICT: return "CONTROL_CONFLICT";
      case GBE_DEC_R_COOLDOWN:         return "COOLDOWN";
      case GBE_DEC_R_CAPACITY:         return "CAPACITY";
      case GBE_DEC_R_POLICY_BROKEN:    return "POLICY_BROKEN";
      case GBE_DEC_R_POLICY_UNBROKEN:  return "POLICY_UNBROKEN";
      case GBE_DEC_R_INCOHERENT:       return "INCOHERENT";
      case GBE_DEC_R_DIRECTION_BLOCKED: return "DIRECTION_BLOCKED";
      case GBE_DEC_R_DUPLICATE_SETUP:   return "DUPLICATE_SETUP";
      case GBE_DEC_R_SETUP_ID_UNKNOWN:  return "SETUP_ID_UNKNOWN";
      default:                         return "NONE";
   }
}

string KindName(const int k)
{
   if(k > 0) return "RES";
   if(k < 0) return "SUP";
   return "-";
}

// v2: اتجاه البنية الذي تفرضه هندسة المستوى (+1 صعود، -1 هبوط، 0 غير معروف).
string StructDirName(const int d)
{
   if(d > 0) return "BULLISH";
   if(d < 0) return "BEARISH";
   return "unknown";
}

// v2: فلتر الاتجاه بصيغة مقروءة (يدخل السجل فقط، لا يقرّر شيئاً).
string AllowedDirName(const ENUM_GBE_DEC_ALLOWED_DIR a)
{
   if(a == GBE_DEC_ALLOW_BUY_ONLY)  return "BUY_ONLY";
   if(a == GBE_DEC_ALLOW_SELL_ONLY) return "SELL_ONLY";
   return "BOTH";
}

// ملخّص الأدلة كقائمة معرّفات (يُبنى عند الطباعة فقط، لا في المسار الحي)
string EvidenceStr(const DecisionResult &r)
{
   if(r.evidence_count <= 0) return "-";
   string s = "";
   for(int i = 0; i < r.evidence_count; i++)
      s += (i > 0 ? "," : "") + IntegerToString((long)r.evidence[i]);
   return s;
}

// مدخلات القرار في مكان واحد: OnInit وفحص الـ Replay يستعملان الشيء نفسه.
void FillDecisionParams(DecisionParams &p)
{
   p.Reset();
   p.enabled = InpDecEnabled;
   p.broken_policy = InpDecBrokenPolicy;
   p.unbroken_policy = InpDecUnbrokenPolicy;
   p.require_control = (InpDecRequireControl == GBE_CTRL_AGREE);
   p.min_story_events = InpDecMinStoryEvents;
   p.max_candidates = InpDecMaxCandidates;
   p.cooldown_bars = InpDecCooldownBars;
   p.require_coherence = InpDecRequireCoherence;
   p.allowed = InpDecAllowedDirection;
}

// بصمة مستقلة لطبقة القرار: إصدارها + كل مدخلاتها. لا تدخل في بصمة ملف الأحداث
// ولا في بصمة المحلّل: تغيير سياسة القرار لا يغيّر أي حدث مسجّل.
ulong DecisionFingerprint()
{
   CFingerprint f;
   f.AddInt("dec_ver", GBE_DECISION_LOGIC_VERSION);
   f.AddInt("enabled", InpDecEnabled ? 1 : 0);
   f.AddInt("broken_policy", (long)InpDecBrokenPolicy);
   f.AddInt("unbroken_policy", (long)InpDecUnbrokenPolicy);
   f.AddInt("require_control", (InpDecRequireControl == GBE_CTRL_AGREE) ? 1 : 0);
   f.AddInt("min_events", InpDecMinStoryEvents);
   f.AddInt("max_candidates", InpDecMaxCandidates);
   f.AddInt("cooldown", InpDecCooldownBars);
   // v1.20.4 (decision v2): the two new constraints enter the fingerprint.
   f.AddInt("allowed_dir", (long)InpDecAllowedDirection);
   f.AddInt("coherence", InpDecRequireCoherence ? 1 : 0);
   return f.Value();
}

// بصمة مستقلة لمدخلات المحلّل. لا تدخل في بصمة ملف الأحداث عمداً:
// تغيير وزن لا يغيّر الأحداث المسجّلة، فلا يجوز أن يؤرشف الملف.
// تتضمن GBE_CONTROL_LOGIC_VERSION: تغيّر منطق المحلّل يغيّر البصمة.
ulong ControlFingerprint()
{
   CFingerprint f;
   f.AddInt("ctrl_ver", GBE_CONTROL_LOGIC_VERSION);
   f.AddInt("window_bars", InpCtrlWindowBars);
   f.AddDouble("w_attack",    InpCtrlWAttack);
   f.AddDouble("w_defense",   InpCtrlWDefense);
   f.AddDouble("w_break",     InpCtrlWBreak);
   f.AddDouble("w_rejection", InpCtrlWRejection);
   f.AddDouble("w_d1",  InpCtrlWD1);
   f.AddDouble("w_h4",  InpCtrlWH4);
   f.AddDouble("w_h1",  InpCtrlWH1);
   f.AddDouble("w_m15", InpCtrlWM15);
   f.AddDouble("w_m5",  InpCtrlWM5);
   f.AddDouble("threshold",  InpCtrlThreshold);
   f.AddDouble("hysteresis", InpCtrlHysteresis);
   return f.Value();
}

// تسجيل حدث: EventStore (اختياري) + الذاكرة القصيرة + عدّادات الأنواع
void Record(MarketEvent &e)
{
   if(InpLogEvents && !g_store.Append(e))
   {
      g_store_fail++;
      if(g_store_fail <= 5) PrintFormat("EventStore.Append failed for event %I64u", e.id);
   }
   g_events.Push(e);
   if(e.type == GBE_EVT_ATTACK)         g_n_attack++;
   if(e.type == GBE_EVT_DEFENSE)        g_n_defense++;
   if(e.type == GBE_EVT_BREAK)          g_n_break++;
   if(e.type == GBE_EVT_REJECTION)      g_n_reject++;
   if(e.type == GBE_EVT_BATTLE_EXPIRED) g_n_expired++;
   if(e.type == GBE_EVT_BATTLE_EVICTED) g_n_evicted++;
}

// CB-05 helper: advance the per-timeframe ATRs by the bars of each timeframe
// that closed at or before T. Closed bars only (shift >= 1 through CMarketData),
// chronological order, each bar consumed exactly once.
//
// Scope: only frames the tracker is allowed to READ a level from are advanced.
// CLevelBook::Init() rejects a zero window, so g_book.Tf(k) is always one of the
// five, but Frame() can still return NULL for an uninitialised frame; the guard
// below is what keeps this from being called on a dead pointer.
//
// Cost: the scan starts at the NEWEST bar and stops at the first bar already
// consumed, so the normal case (one M5 step, at most one new bar per timeframe)
// touches a handful of entries, not the whole frame. Walking the whole frame on
// every closed M5 bar would be ~5 x InpHtfBars reads per bar for nothing.
// Applying in reverse index order keeps the ATR update chronological, which
// matters after a disconnection that delivers several bars at once.
void UpdateTfAtr(const datetime T)
{
   MqlRates q;
   for(int k = 0; k < GBE_NTF; k++)
   {
      CMarketData *f = g_data.Frame(g_book.Tf(k));
      if(f == NULL || !f.IsReady()) continue;
      const ENUM_TIMEFRAMES tfp = g_book.Tf(k);
      const int    n    = f.Count();
      const datetime last = g_atr_last[k];

      // 1) Rows are chosen by the pure selector (unit-tested in
      //    Tests/TestPhase3::TestClosedRowSelection) so the shipped loop and the
      //    tested loop are the same code, not two look-alikes.
      //
      //    Fixed stack buffer, no allocation, and the fill stops at the
      //    watermark: the normal case reads 1-3 rows per timeframe, not the whole
      //    frame. GBE_TF_SCAN_MAX only matters after a long gap; if it is ever
      //    hit, the oldest GBE_TF_SCAN_MAX rows are consumed now and the rest on
      //    a later call, so the outcome is late, never wrong.
      datetime times[GBE_TF_SCAN_MAX];
      const int scan = (n < GBE_TF_SCAN_MAX) ? n : GBE_TF_SCAN_MAX;
      int got = 0;
      for(int s = 0; s < scan; s++)
      {
         if(!f.Bar(s, q)) break;                    // unusable record: stop here
         times[s] = q.time;
         got++;
         if(q.time <= last) break;                  // reached the watermark: no need to read further
      }
      if(got == 0) continue;

      int first = -1;
      int fresh = 0;
      if(!GBE_SelectClosedRows(times, got, (datetime)PeriodSeconds(tfp), T, last, first, fresh))
         continue;

      // 2) apply oldest-first so the ATR sees a chronological series
      for(int j = first + fresh - 1; j >= first; j--)
      {
         if(!f.Bar(j, q)) continue;
         g_atr_tf[k].Update(q.high, q.low, q.close);
         g_atr_last[k] = q.time;
      }
   }
}

// كشف أحداث المعركة لشمعة M5 مغلقة. يُستدعى قبل تحديث ATR (ATR قبل الشمعة).
// مزامنة المستويات في Intelligence/LevelSync.mqh (مختبَرة في TestLevels).
int Detect(const MqlRates &r, CEventIdGenerator &ids)
{
   if(!g_detect || !g_atr.IsReady()) return 0;
   GBE_SyncLevels(g_book, g_data, r.time);
   const int nl = g_book.Collect(g_levels);
   if(InpAtrPerTimeframe)
   {
      // Refresh the tracker's table from the per-timeframe ATRs. A timeframe
      // whose ATR is not ready yet is left unset, so the tracker falls back to
      // the M5 ATR for its levels rather than inventing a value.
      for(int k = 0; k < GBE_NTF; k++)
         g_battles.SetAtr(k, g_atr_tf[k].IsReady() ? g_atr_tf[k].Value() : 0.0);
   }
   return g_battles.OnBar(r, g_atr.Value(), g_levels, nl, ids, g_out);
}

// Warm-up: يُمرّر التاريخ المحمّل على ATR وعلى الكواشف (لتتكوّن النوافذ والمعارك).
// الأحداث الناتجة لا تُسجّل ولا تستخدم مولّد المعرّفات الحقيقي؛ تُغذّى فقط لآلة
// حالة السوق كي تبدأ من حالة تاريخية متسقة. لا يُغذّى محلّل السيطرة هنا لأن أحداث
// warm-up ليست في EventStore، فتغذيتها تجعل نتيجة السيطرة غير قابلة لإعادة الإنتاج.
// عدّادات المتتبّع (created/expired/evicted) تشمل الـ warm-up، فتُؤخذ لقطة منها هنا
// لمقارنة أحداث النهاية المسجّلة بما حدث بعد الـ warm-up فقط.
void WarmUp(CMarketData *m5)
{
   MqlRates r;
   CEventIdGenerator scratch;
   const int n = m5.Count();
   for(int s = n - 1; s >= 0; s--)
   {
      if(!m5.Bar(s, r))
      {
         g_data_bad++;
         if(g_data_bad <= 5) PrintFormat("[DATA] INVALID_MARKET_DATA | warm-up bar unreadable (shift %d); execution will remain blocked", s);
         continue;
      }
      if(!GBE_ValidClosedRatesBar(r))
      {
         g_data_bad++;
         if(g_data_bad <= 5) PrintFormat("[DATA] INVALID_MARKET_DATA | warm-up OHLC invalid (shift %d); execution will remain blocked", s);
         continue;
      }
      const int ne = Detect(r, scratch);
      for(int j = 0; j < ne; j++) g_sm.Process(g_out[j]);
      g_sm.OnBarClose(r.time);
      g_atr.Update(r.high, r.low, r.close);
      if(InpAtrPerTimeframe) UpdateTfAtr(r.time);
   }
   if(g_detect)
   {
      g_w_created = g_battles.Created();
      g_w_expired = g_battles.Expired();
      g_w_evicted = g_battles.Evicted();
   }
   g_warm = true;
   PrintFormat("[WARMUP] bars=%d | ATR ready=%s | active battles=%d",
               n, g_atr.IsReady() ? "yes" : "no", g_detect ? g_battles.ActiveCount() : 0);
   if(InpAtrPerTimeframe)
   {
      // CB-05 is opt-in, so its degradation must be visible, never silent: a
      // timeframe whose ATR needs more history than InpM5Bars covers falls back
      // to the M5 ATR for its levels, which is exactly the behaviour the flag is
      // meant to replace. Name the timeframes that did not make it.
      string ready_tf = "", fallback_tf = "";
      for(int k = 0; k < GBE_NTF; k++)
      {
         const string nm = TfShort(k);   // g_book.Tf(k) is always GBE_NTF order
         if(g_atr_tf[k].IsReady()) { if(ready_tf    != "") ready_tf    += ","; ready_tf    += nm; }
         else                      { if(fallback_tf != "") fallback_tf += ","; fallback_tf += nm; }
      }
      PrintFormat("[WARMUP] per-tf ATR: ready=%s | fallback to M5 ATR=%s | note: raise InpM5Bars if a higher timeframe is missing",
                  (ready_tf == "" ? "none" : ready_tf), (fallback_tf == "" ? "none" : fallback_tf));
   }
}

// إغلاق شمعة في محلّل الـ Replay (نفس ما يفعله المسار الحي بعد تغذية الشمعة)
void ReplayCloseBar(CControlAnalyzer &rp, const datetime t, ENUM_GBE_CONTROL &prev, long &flips)
{
   rp.OnBar(t);
   const ENUM_GBE_CONTROL cs = rp.State();
   if(cs != prev) { flips++; prev = cs; }
}

// فحص إعادة الإنتاج: يعيد بناء نتيجة المحلّل من السجلات المخزّنة فقط ويقارنها بالمحلّل الحي.
// يعمل مرة واحدة عند الإيقاف. ليس فحصاً مستقلاً للمعادلة (يستعمل الصنف نفسه)،
// بل فحص أن السجل + الترتيب كافيان لإعادة الإنتاج.
// العقد: أحداث كل شمعة تُغذّى قبل OnBar لتلك الشمعة (NEW_BAR يسبق أحداث شمعته في السجل).
// أحداث النهاية (EXPIRED/EVICTED) في السجل تُتجاهل هنا كما تُتجاهل في المسار الحي.
void ReplayControlCheck()
{
   if(!g_ctrl_on) return;
   if(!InpLogEvents)
   {
      Print("[CONTROL] replay from store: skipped (InpLogEvents=false)");
      return;
   }
   if(g_store_fail > 0)
   {
      PrintFormat("[CONTROL] replay from store: skipped (store failures=%I64d, the log is incomplete)", g_store_fail);
      return;
   }
   g_store.Flush();

   CControlAnalyzer rp;
   if(!rp.Init(g_cp))
   {
      Print("[CONTROL] replay from store: skipped (cannot init replay analyzer)");
      return;
   }

   const ulong t0 = GetMicrosecondCount();
   const long  n  = g_store.Count();
   datetime pending = 0;
   long bars = 0, fed = 0, flips = 0, read_fail = 0;
   ENUM_GBE_CONTROL prev = GBE_CONTROL_CONTESTED;

   for(long i = g_store_start; i < n; i++)
   {
      MarketEvent e;
      e.Reset();
      if(!g_store.Read(i, e)) { read_fail++; continue; }
      if(e.type == GBE_EVT_NEW_BAR)
      {
         if(pending != 0) ReplayCloseBar(rp, pending, prev, flips);
         pending = e.time;
         bars++;
      }
      else if(IsControlEvent(e.type))
      {
         if(rp.OnEvent(e, (pending != 0) ? pending : e.time)) fed++;
      }
   }
   if(pending != 0) ReplayCloseBar(rp, pending, prev, flips);
   const ulong us = GetMicrosecondCount() - t0;

   const ControlResult a = g_control.Result();
   const ControlResult b = rp.Result();
   string diff = "";
   if(read_fail > 0)                         diff += " read_fail";
   if(a.score != b.score)                    diff += " score";
   if(a.control != b.control)                diff += " control";
   if(a.event_count != b.event_count)        diff += " event_count";
   if(a.window_start != b.window_start)      diff += " window_start";
   if(a.first_id != b.first_id)              diff += " first_id";
   if(a.last_id != b.last_id)                diff += " last_id";
   if(a.ids_count != b.ids_count)            diff += " ids_count";
   else
   {
      for(int k = 0; k < a.ids_count; k++)
         if(a.ids[k] != b.ids[k]) { diff += " ids"; break; }
   }
   for(int k = 0; k < GBE_CONTROL_NTF; k++)
      if(a.score_tf[k] != b.score_tf[k]) { diff += " score_tf"; break; }
   for(int k = 0; k < GBE_CONTROL_NTF; k++)
      if(a.count_tf[k] != b.count_tf[k]) { diff += " count_tf"; break; }
   if(g_control.State() != rp.State())       diff += " state";
   if(g_ctrl_fed != fed)                     diff += " fed";
   if(g_ctrl_flips != flips)                 diff += " flips";
   if(g_control.Skipped() != rp.Skipped())   diff += " skipped";
   if(g_control.Overflow() != rp.Overflow()) diff += " overflow";
   if(g_control.Bars() != rp.Bars())         diff += " ctrl_bars";
   if(g_control.Bars() != g_bars_done)       diff += " live_bars_vs_done";
   if(g_bars_done != bars)                   diff += " bars";

   if(diff == "")
      PrintFormat("[CONTROL] replay from store: MATCH | records=%I64d (from #%I64d) | bars=%I64d | fed=%I64d | flips=%I64d | score=%.4f | ids %I64u..%I64u | %.1f ms",
                  n - g_store_start, g_store_start, bars, fed, flips, b.score, b.first_id, b.last_id, us / 1000.0);
   else
      PrintFormat("[CONTROL] replay from store: MISMATCH |%s | live: score=%.10f %s in=%d ids=%I64u..%I64u fed=%I64d flips=%I64d bars=%I64d | replay: score=%.10f %s in=%d ids=%I64u..%I64u fed=%I64d flips=%I64d bars=%I64d | read_fail=%I64d",
                  diff,
                  a.score, CtrlName(a.control), a.event_count, a.first_id, a.last_id, g_ctrl_fed, g_ctrl_flips, g_bars_done,
                  b.score, CtrlName(b.control), b.event_count, b.first_id, b.last_id, fed, flips, bars, read_fail);
}

// فحص إعادة الإنتاج لمحرك القصة: يبني قصة جديدة من سجلات هذه الجلسة فقط ويقارنها بالحيّة.
// يستعمل الصنف نفسه (ليس فحصاً مستقلاً للمعادلة) لكنه فحص أن السجل + الترتيب كافيان.
// أحداث النهاية تُغذّى هنا (بخلاف المحلّل): القصة تحتاجها لتُؤرشف.
// عند الاختلاف تُطبع قيمتا كل حقل: الحيـّة ثم المُعاد إنتاجها، بلا أي هامش.
void ReplayStoryCheck()
{
   if(!g_story_on) return;
   if(!InpLogEvents)
   {
      Print("[STORY] replay from store: skipped (InpLogEvents=false)");
      return;
   }
   if(g_store_fail > 0)
   {
      PrintFormat("[STORY] replay from store: skipped (store failures=%I64d, the log is incomplete)", g_store_fail);
      return;
   }

   CStoryEngine rp;
   StoryParams sp;
   sp.Reset();
   sp.capacity = InpMaxBattles;
   if(!rp.Init(sp))
   {
      Print("[STORY] replay from store: skipped (cannot init replay story)");
      return;
   }

   g_store.Flush();
   const ulong t0 = GetMicrosecondCount();
   const long  n  = g_store.Count();
   long read_fail = 0, fed = 0;
   for(long i = g_store_start; i < n; i++)
   {
      MarketEvent e;
      e.Reset();
      if(!g_store.Read(i, e)) { read_fail++; continue; }
      if(rp.OnEvent(e)) fed++;
   }
   const ulong us = GetMicrosecondCount() - t0;

   const StoryResult a = g_story.Result();
   const StoryResult b = rp.Result();
   string diff = "";
   if(read_fail > 0)                            diff += " read_fail";
   if(a.fp != b.fp)                             diff += " fp";
   if(a.opened != b.opened)                     diff += " opened";
   if(a.ended != b.ended)                       diff += " ended";
   if(a.active != b.active)                     diff += " active";
   if(a.expired_unbroken != b.expired_unbroken) diff += " expired_unbroken";
   if(a.expired_broken != b.expired_broken)     diff += " expired_broken";
   if(a.evicted_unbroken != b.evicted_unbroken) diff += " evicted_unbroken";
   if(a.evicted_broken != b.evicted_broken)     diff += " evicted_broken";
   if(a.ambiguous_end != b.ambiguous_end)       diff += " ambiguous_end";
   if(a.orphan_end != b.orphan_end)             diff += " orphan_end";
   if(a.unmatched != b.unmatched)               diff += " unmatched";
   if(a.overflow != b.overflow)                 diff += " overflow";
   if(g_story_fed != fed)                       diff += " fed";

   if(diff == "")
      PrintFormat("[STORY] replay from store: MATCH | records=%I64d (from #%I64d) | fed=%I64d | opened=%I64d | ended=%I64d | active=%d | classes %I64d/%I64d/%I64d/%I64d | fp=%s | %.1f ms",
                  n - g_store_start, g_store_start, fed, b.opened, b.ended, b.active,
                  b.expired_unbroken, b.expired_broken, b.evicted_unbroken, b.evicted_broken,
                  GBE_Hex64(b.fp), us / 1000.0);
   else
      PrintFormat("[STORY] replay from store: MISMATCH |%s | live: opened=%I64d ended=%I64d active=%d classes %I64d/%I64d/%I64d/%I64d ambiguous=%I64d orphan=%I64d unmatched=%I64d overflow=%I64d fed=%I64d fp=%s | replay: opened=%I64d ended=%I64d active=%d classes %I64d/%I64d/%I64d/%I64d ambiguous=%I64d orphan=%I64d unmatched=%I64d overflow=%I64d fed=%I64d fp=%s | read_fail=%I64d",
                  diff,
                  a.opened, a.ended, a.active, a.expired_unbroken, a.expired_broken, a.evicted_unbroken, a.evicted_broken,
                  a.ambiguous_end, a.orphan_end, a.unmatched, a.overflow, g_story_fed, GBE_Hex64(a.fp),
                  b.opened, b.ended, b.active, b.expired_unbroken, b.expired_broken, b.evicted_unbroken, b.evicted_broken,
                  b.ambiguous_end, b.orphan_end, b.unmatched, b.overflow, fed, GBE_Hex64(b.fp),
                  read_fail);
}

// فحص إعادة الإنتاج لطبقة القرار: يعيد بناء المحلّل والقصة وطبقة القرار من سجلات هذه
// الجلسة فقط ثم يقارن كل عدّاد وبصمة الحالة. عند الاختلاف تُطبع القيمتان: الحيـّة ثم
// المُعاد إنتاجها، بلا أي هامش (كما في قرار L-15).
// يُشترط InpControl=true: لو كان المحلّل مطفأً لكان دخله الحي صفرياً والمُعاد إنتاجه حقيقياً،
// فالمقارنة تصبح بلا معنى — لذلك تُعلن تخطياً صريحاً بدل نتيجة زائفة.
void ReplayDecisionCheck()
{
   if(!g_dec_on)
   {
      Print("[DECISION] replay from store: skipped (InpDecEnabled=false)");
      return;
   }
   if(!InpLogEvents)
   {
      Print("[DECISION] replay from store: skipped (InpLogEvents=false)");
      return;
   }
   if(g_store_fail > 0)
   {
      PrintFormat("[DECISION] replay from store: skipped (store failures=%I64d, the log is incomplete)", g_store_fail);
      return;
   }
   if(!g_ctrl_on)
   {
      Print("[DECISION] replay from store: skipped (InpControl=false: the live input would differ)");
      return;
   }

   StoryParams sp;
   sp.Reset();
   sp.capacity = InpMaxBattles;
   CStoryEngine rs;
   if(!rs.Init(sp))
   {
      Print("[DECISION] replay from store: skipped (cannot init replay story)");
      return;
   }
   CControlAnalyzer rc;
   if(!rc.Init(g_cp))
   {
      Print("[DECISION] replay from store: skipped (cannot init replay control)");
      return;
   }
   DecisionParams dp;
   FillDecisionParams(dp);
   CDecisionEngine rd;
   if(!rd.Init(dp))
   {
      Print("[DECISION] replay from store: skipped (cannot init replay decision)");
      return;
   }

   g_store.Flush();
   const long n = g_store.Count();
   long read_fail = 0, bars = 0;
   datetime pending = 0;
   ControlResult cr;
   cr.Reset();
   const ulong t0 = GetMicrosecondCount();
   for(long i = g_store_start; i < n; i++)
   {
      MarketEvent e;
      e.Reset();
      if(!g_store.Read(i, e)) { read_fail++; continue; }
      if(e.type == GBE_EVT_NEW_BAR)
      {
         if(pending != 0)                     // الشمعة السابقة اكتملت: أغلقها بنفس ترتيب الحي
         {
            rc.OnBar(pending);
            cr = rc.Result();
            rd.OnBar(pending, rs, cr);
            bars++;
         }
         pending = e.time;
      }
      else
      {
         if(IsControlEvent(e.type)) rc.OnEvent(e, (pending != 0) ? pending : e.time);
         rs.OnEvent(e);
      }
   }
   if(pending != 0)
   {
      rc.OnBar(pending);
      cr = rc.Result();
      rd.OnBar(pending, rs, cr);
      bars++;
   }
   const ulong us = GetMicrosecondCount() - t0;

   string diff = "";
   if(read_fail > 0)                                 diff += " read_fail";
   if(g_decision.Bars() != bars)                     diff += " bars";
   if(g_bars_done != bars)                           diff += " live_bars_vs_done";
   if(g_decision.Setups() != rd.Setups())            diff += " setups";
   if(g_decision.Buys() != rd.Buys())                diff += " buy";
   if(g_decision.Sells() != rd.Sells())              diff += " sell";
   if(g_decision.Fp() != rd.Fp())                    diff += " fp";
   for(int k = 0; k < GBE_DEC_REASONS; k++)
      if(g_decision.ReasonCount(k) != rd.ReasonCount(k)) { diff += " reasons"; break; }

   const DecisionResult dr = rd.Result();
   if(diff == "")
      PrintFormat("[DECISION] replay from store: MATCH | records=%I64d (from #%I64d) | bars=%I64d | setups=%I64d | buy=%I64d | sell=%I64d | last reason=%s | fp=%s | %.1f ms",
                  n - g_store_start, g_store_start, bars, rd.Setups(), rd.Buys(), rd.Sells(),
                  DecReasonName(dr.reason), GBE_Hex64(rd.Fp()), us / 1000.0);
   else
      PrintFormat("[DECISION] replay from store: MISMATCH |%s | live: bars=%I64d setups=%I64d buy=%I64d sell=%I64d fp=%s | replay: bars=%I64d setups=%I64d buy=%I64d sell=%I64d fp=%s | read_fail=%I64d",
                  diff,
                  g_decision.Bars(), g_decision.Setups(), g_decision.Buys(), g_decision.Sells(), GBE_Hex64(g_decision.Fp()),
                  bars, rd.Setups(), rd.Buys(), rd.Sells(), GBE_Hex64(rd.Fp()),
                  read_fail);
}


//=========================== المخاطرة والتنفيذ ===========================
string RiskReasonName(const int r)
{
   switch(r)
   {
      case GBE_RISK_R_OK:               return "OK";
      case GBE_RISK_R_DISABLED:         return "DISABLED";
      case GBE_RISK_R_NO_REQUEST:       return "NO_REQUEST";
      case GBE_RISK_R_NOT_CONFIGURED:   return "NOT_CONFIGURED";
      case GBE_RISK_R_NO_STOP:          return "NO_STOP";
      case GBE_RISK_R_BAD_SPEC:         return "BAD_SPEC";
      case GBE_RISK_R_ACCOUNT_INVALID:  return "ACCOUNT_INVALID";
      case GBE_RISK_R_VOLUME_BELOW_MIN: return "VOLUME_BELOW_MIN";
      case GBE_RISK_R_VOLUME_ABOVE_MAX: return "VOLUME_ABOVE_MAX";
      case GBE_RISK_R_VOLUME_NOT_STEP:  return "VOLUME_NOT_STEP";
      case GBE_RISK_R_STOP_TOO_CLOSE:   return "STOP_TOO_CLOSE";
      case GBE_RISK_R_COOLDOWN:         return "COOLDOWN";
      case GBE_RISK_R_DUPLICATE_LEVEL:  return "DUPLICATE_LEVEL";
      case GBE_RISK_R_RISK_OVER_BUDGET: return "RISK_OVER_BUDGET";
      case GBE_RISK_R_MAX_POSITIONS:    return "MAX_POSITIONS";
      case GBE_RISK_R_MARGIN_UNKNOWN:   return "MARGIN_UNKNOWN";
      case GBE_RISK_R_MARGIN_OVER:      return "MARGIN_OVER";
      case GBE_RISK_R_EXPOSURE_OVER:    return "EXPOSURE_OVER";
      case GBE_RISK_R_EXPOSURE_UNKNOWN: return "EXPOSURE_UNKNOWN";
      case GBE_RISK_R_SPREAD_UNKNOWN:   return "SPREAD_UNKNOWN";
      case GBE_RISK_R_SPREAD_OVER:      return "SPREAD_OVER";
      case GBE_RISK_R_MIN_RR:           return "MIN_RR";
      case GBE_RISK_R_BAD_PRICE:        return "BAD_PRICE";
      case GBE_RISK_R_DAILY_LOSS_UNKNOWN: return "DAILY_LOSS_UNKNOWN";
      case GBE_RISK_R_DAILY_LOSS_LIMIT:   return "DAILY_LOSS_LIMIT";
   }
   return "?";
}

string ExecReasonName(const int r)
{
   switch(r)
   {
      case GBE_EXEC_R_OK:                      return "OK";
      case GBE_EXEC_R_DISABLED:                return "DISABLED";
      case GBE_EXEC_R_NO_APPROVAL:             return "NO_APPROVAL";
      case GBE_EXEC_R_NOT_CONFIGURED:          return "NOT_CONFIGURED";
      case GBE_EXEC_R_BAD_INTENT:              return "BAD_INTENT";
      case GBE_EXEC_R_GATEWAY_REFUSED:         return "GATEWAY_REFUSED";
      case GBE_EXEC_R_GATEWAY_NOT_IMPLEMENTED: return "GATEWAY_NOT_IMPLEMENTED";
      case GBE_EXEC_R_GATEWAY_MISMATCH:        return "GATEWAY_MISMATCH";
      case GBE_EXEC_R_MAX_OPEN:                return "MAX_OPEN";
      case GBE_EXEC_R_DUPLICATE_INTENT:        return "DUPLICATE_INTENT";
      case GBE_EXEC_R_ID_EXHAUSTED:            return "ID_EXHAUSTED";
      case GBE_EXEC_R_TIMEOUT:                 return "TIMEOUT";
      case GBE_EXEC_R_KILL_SWITCH:             return "KILL_SWITCH";
      case GBE_EXEC_R_REAL_SEND_LOCKED:        return "REAL_SEND_LOCKED";
      case GBE_EXEC_R_TRADE_NOT_ALLOWED:       return "TRADE_NOT_ALLOWED";
      case GBE_EXEC_R_NOT_DEMO:                return "NOT_DEMO";
      case GBE_EXEC_R_SYMBOL_TRADE_DISABLED:   return "SYMBOL_TRADE_DISABLED";
      case GBE_EXEC_R_UNKNOWN_OUTCOME:         return "UNKNOWN_OUTCOME";
      case GBE_EXEC_R_IDENTITY_REPLAY:         return "IDENTITY_REPLAY";
      case GBE_EXEC_R_PREFLIGHT_FAILED:        return "PREFLIGHT_FAILED";
      case GBE_EXEC_R_REGISTRY_FULL:           return "REGISTRY_FULL";
      case GBE_EXEC_R_RECOVERY_NOT_SUPPORTED:  return "RECOVERY_NOT_SUPPORTED";
      case GBE_EXEC_R_NEVER_SENT:              return "NEVER_SENT";
      case GBE_EXEC_R_ORPHAN_BLOCKED:          return "ORPHAN_BLOCKED";
   }
   return "?";
}

// أسماء نتيجة معالجة الصفقة (للسجل فقط؛ لا تُغيّر أي حالة).
string DealResultName(const ENUM_GBE_DEAL_RESULT r)
{
   switch(r)
   {
      case GBE_DEAL_NONE:      return "NONE(unmatched)";
      case GBE_DEAL_DUPLICATE: return "DUPLICATE(inert)";
      case GBE_DEAL_APPLIED:   return "APPLIED";
      case GBE_DEAL_REFUSED:   return "REFUSED";
   }
   return "?";
}

string TxnStateName(const ENUM_GBE_TXN_STATE st)
{
   switch(st)
   {
      case GBE_TXN_PENDING:  return "PENDING";
      case GBE_TXN_SENT:     return "SENT";
      case GBE_TXN_ACCEPTED: return "ACCEPTED";
      case GBE_TXN_FILLED:   return "FILLED";
      case GBE_TXN_REJECTED: return "REJECTED";
      case GBE_TXN_EXPIRED:  return "EXPIRED";
      case GBE_TXN_PARTIAL:  return "PARTIAL";
      case GBE_TXN_UNKNOWN:  return "UNKNOWN";
      default:               return "NONE";
   }
}

string GwName(const int kind)
{
   if(kind == GBE_GW_DRYRUN) return "dryrun";
   if(kind == GBE_GW_REAL)   return "real";
   if(kind == GBE_GW_LIVE)   return "live(not implemented)";
   return "none";
}

ulong SymbolHash()
{
   CFingerprint f;
   f.AddString("symbol", _Symbol);
   return f.Value();
}

// مدخلات المخاطرة في مكان واحد: التهيئة والإعادة تستعملان الشيء نفسه.
void FillRiskParams(RiskParams &p)
{
   p.Reset();
   p.enabled             = InpRiskEnabled;
   p.volume_lots         = InpRiskVolumeLots;
   p.sl_points           = InpRiskSlPoints;
   p.tp_points           = InpRiskTpPoints;
   p.max_risk_money      = InpRiskMaxRiskMoney;
   p.max_open_risk_money = InpRiskMaxOpenRisk;
   p.max_positions       = InpRiskMaxPositions;
   p.max_margin_pct      = InpRiskMaxMarginPct;
   p.max_spread_points    = InpRiskMaxSpreadPoints;
   p.min_rr               = InpRiskMinRR;
   p.max_daily_loss_money = InpRiskMaxDailyLossMoney;
   p.entry_slippage_buffer_points = InpRiskEntrySlippageBufferPoints;
   p.dup_window_bars     = InpRiskDupBars;
   p.cooldown_bars       = InpRiskCooldownBars;
}

// بصمة مستقلة للمخاطرة: إصدارها + كل مدخلاتها. لا تدخل في بصمة ملف الأحداث.
ulong RiskFingerprint()
{
   CFingerprint f;
   f.AddInt("risk_ver", GBE_RISK_LOGIC_VERSION);
   f.AddInt("enabled", InpRiskEnabled ? 1 : 0);
   f.AddDouble("volume", InpRiskVolumeLots);
   f.AddInt("sl", InpRiskSlPoints);
   f.AddInt("tp", InpRiskTpPoints);
   f.AddDouble("max_risk", InpRiskMaxRiskMoney);
   f.AddDouble("max_open_risk", InpRiskMaxOpenRisk);
   f.AddInt("max_pos", InpRiskMaxPositions);
   f.AddDouble("margin_pct", InpRiskMaxMarginPct);
   f.AddDouble("max_spread_points", InpRiskMaxSpreadPoints);
   f.AddDouble("min_rr", InpRiskMinRR);
   f.AddDouble("max_daily_loss_money", InpRiskMaxDailyLossMoney);
   f.AddInt("entry_slippage_buffer", InpRiskEntrySlippageBufferPoints);
   f.AddInt("dup", InpRiskDupBars);
   f.AddInt("cooldown", InpRiskCooldownBars);
   // v1.20.4: يحدّد أي لقطة يُقيَّم عليها (حيّة أم لقطة التهيئة) ⇒ يدخل البصمة.
   f.AddInt("live_acct", InpRiskLiveSnapshot ? 1 : 0);
   f.AddString("position_magic", StringFormat("%I64u", InpExecMagic));
   return f.Value();
}

void FillExecParams(ExecParams &p)
{
   p.Reset();
   p.enabled         = InpExecEnabled;
   p.gateway         = GBE_GW_DRYRUN;      // يُستبدل بعد اختيار البوابة
   p.max_open        = InpExecMaxOpen;
   p.timeout_bars    = InpExecTimeoutBars;
   p.close_confirm_bars = InpExecCloseConfirmBars;
   p.dedup_bars      = InpExecDedupBars;
   p.kill_switch     = InpExecKillSwitch;
   p.allow_real_send = InpExecAllowRealSend;
   p.release_lock    = InpExecReleaseLock;
   p.demo_only       = InpExecDemoOnly;
}

ulong ExecFingerprint(const ExecParams &p)
{
   CFingerprint f;
   f.AddInt("exec_ver", GBE_EXEC_LOGIC_VERSION);
   f.AddInt("enabled", p.enabled ? 1 : 0);
   f.AddInt("gateway", p.gateway);
   f.AddInt("max_open", p.max_open);
   f.AddInt("timeout", p.timeout_bars);
   f.AddInt("dedup", p.dedup_bars);
   f.AddInt("kill", p.kill_switch ? 1 : 0);
   f.AddInt("allow_real", p.allow_real_send ? 1 : 0);
   f.AddInt("release_lock", p.release_lock ? 1 : 0);
   f.AddInt("demo_only", p.demo_only ? 1 : 0);
   return f.Value();
}

// محوّل صريح: DecisionResult -> RiskRequest (لا تبعية عكسية بين الطبقتين).
void FillRiskRequest(const DecisionResult &d, RiskRequest &q)
{
   q.Reset();
   q.has_candidate    = d.has_setup;
   q.direction        = d.decision;
   q.tf               = d.tf;
   q.kind             = d.kind;
   q.price            = d.price;
   q.level_price      = d.price;
   q.bar_time         = d.bar_time;
   q.story_first_id   = d.story_first_id;
   q.story_last_id    = d.story_last_id;
   q.evidence_count   = d.evidence_count;
   for(int i = 0; i < d.evidence_count && i < GBE_RISK_MAX_EVIDENCE; i++) q.evidence[i] = d.evidence[i];
}


// شمعة واحدة في الإعادة: نفس ترتيب الحي تماماً.
// إشارة اختبار السباكة: اتجاه بالتناوب حسب تكافؤ وقت الشمعة (حتمي وقابل للإعادة).
// لا تُصطنع إن أصدر محرّك القرار قراراً حقيقياً، ولا تعمل إلا بمفتاحين صريحين.
bool ApplyTestSignal(DecisionResult &d, const datetime t, const double close)
{
   if(InpTestSignal == GBE_TESTSIG_OFF) return false;
   if(d.decision == GBE_BUY || d.decision == GBE_SELL) return false;
   const long k = (long)(t / 300);
   d.Reset();
   d.has_setup     = true;
   d.decision      = (((k % 2) == 0) ? GBE_BUY : GBE_SELL);
   // الخانق النهائي: في وضع BUY_ONLY لا يخرج SELL من هذا المسار أيضاً (يُسقط الدور، لا يُحوَّل).
   if(InpDecAllowedDirection != GBE_DEC_ALLOW_BOTH)
   {
      const bool buy_side = (d.decision == GBE_BUY);
      if(((InpDecAllowedDirection == GBE_DEC_ALLOW_BUY_ONLY)) != buy_side) { d.Reset(); return false; }
   }
   d.tf            = PERIOD_M5;
   d.kind          = GBE_LEVEL_RESISTANCE;
   d.price         = close;
   d.bar_time      = t;
   d.reason        = GBE_DEC_R_NONE;
   d.control       = GBE_CONTROL_CONTESTED;
   d.control_score = 0.0;
   return true;
}

void ReplayRiskExecBar(const datetime t, const double close, CStoryEngine &rs, CControlAnalyzer &rc,
                       CDecisionEngine &rd, CRiskManager &rk, CTradeExecutor &re, CDryRunGateway &gw)
{
   rc.OnBar(t);
   ControlResult cr = rc.Result();
   rd.OnBar(t, rs, cr);
   DecisionResult dr = rd.Result();
   ApplyTestSignal(dr, t, close);
   RiskRequest rq;
   FillRiskRequest(dr, rq);
   rk.Evaluate(rq, g_spec, g_acct);
   RiskResult rr = rk.Result();
   re.OnBar(rr, gw, g_sym_hash);
}

// فحص إعادة الإنتاج للمخاطرة والتنفيذ معاً في مرور واحد، بنفس ترتيب التغذية الحي.
// v1.20.4 (بدل التعليق القديم «لا تُقرأ حالة الحساب اليوم»):
// في التشغيل الحي تُقرأ اللقطة من المنصّة قبل كل تقييم مخاطرة، لأن InpRiskMaxPositions
// والحدّ التراكمي يجب أن يريا المراكز القائمة فعلاً. في التيستر تبقى اللقطة مجمّدة
// عمداً: فحص الإعادة يعيد بناء الجلسة من نفس لقطة التهيئة، ولو تحرّكت اللقطة هنا
// لصار كل فرق إعادة «MISMATCH» كاذباً. اللقطة لا تدخل أي بصمة.

bool SameSnapshot(const AccountSnapshot &a, const AccountSnapshot &b)
{
   return a.open_positions == b.open_positions &&
          a.open_risk_unknown == b.open_risk_unknown &&
          a.daily_loss_valid == b.daily_loss_valid &&
          MathAbs(a.daily_loss_money - b.daily_loss_money) < 0.005 &&
          MathAbs(a.equity - b.equity) < 0.005 &&
          MathAbs(a.balance - b.balance) < 0.005 &&
          MathAbs(a.margin_free - b.margin_free) < 0.005 &&
          MathAbs(a.open_risk_money - b.open_risk_money) < 0.005;
}

bool RefreshAccountSnapshot()
{
   if(!InpRiskLiveSnapshot) return true;
   if(MQLInfoInteger(MQL_TESTER)) return true;     // التيستر: لقطة التهيئة
   AccountSnapshot fresh;
   if(!g_risk_adapter.LoadAccountWithRisk(fresh, _Symbol, InpExecMagic, g_spec,
                                         g_rp.max_daily_loss_money > 0.0))
   {
      g_acct_fail++;
      if(g_acct_fail <= 5)
         PrintFormat("[RISK] account snapshot unreadable (err=%d) - new entries fail closed on this bar",
                     GetLastError());
      return false;
   }
   const datetime server_now = TimeTradeServer();
   if(!GBE_IsFreshTimestamp(fresh.server_time, server_now, 60))
   {
      g_acct_fail++;
      if(g_acct_fail <= 5)
         Print("[RISK] account snapshot stale or incomplete - new entries fail closed on this bar");
      return false;
   }
   if(SameSnapshot(fresh, g_acct))
   {
      g_acct.server_time = fresh.server_time;
      g_acct_same++;
      return true;
   }
   g_acct = fresh;
   g_acct_refresh++;
   PrintFormat("[RISK] account snapshot refreshed (live) | equity=%.2f balance=%.2f free_margin=%.2f positions=%d open_risk=%.2f unknown_stops=%d daily_loss=%.2f daily_valid=%s | refreshes=%I64d",
               g_acct.equity, g_acct.balance, g_acct.margin_free, g_acct.open_positions,
               g_acct.open_risk_money, g_acct.open_risk_unknown, g_acct.daily_loss_money,
               g_acct.daily_loss_valid ? "yes" : "no", g_acct_refresh);
   return true;
}
void ReplayRiskExecCheck()
{
   if(!g_risk_on) return;
   if(!InpLogEvents)
   {
      Print("[RISK] replay from store: skipped (InpLogEvents=false)");
      return;
   }
   if(g_store_fail > 0)
   {
      PrintFormat("[RISK] replay from store: skipped (store failures=%I64d, the log is incomplete)", g_store_fail);
      return;
   }
   if(!g_ctrl_on)
   {
      Print("[RISK] replay from store: skipped (InpControl=false: the live input would differ)");
      return;
   }
   if(g_exec_real)
   {
      Print("[EXEC] replay from store: skipped (real gateway selected: replay is always a mock run)");
      return;
   }

   StoryParams sp;
   sp.Reset();
   sp.capacity = InpMaxBattles;
   CStoryEngine rs;
   if(!rs.Init(sp)) { Print("[RISK] replay from store: skipped (cannot init replay story)"); return; }

   CControlAnalyzer rc;
   if(!rc.Init(g_cp)) { Print("[RISK] replay from store: skipped (cannot init replay control)"); return; }

   DecisionParams dp;
   FillDecisionParams(dp);
   CDecisionEngine rd;
   if(!rd.Init(dp)) { Print("[RISK] replay from store: skipped (cannot init replay decision)"); return; }

   CRiskManager rk;
   if(!rk.Init(g_rp)) { Print("[RISK] replay from store: skipped (cannot init replay risk)"); return; }

   CTradeExecutor re;
   if(!re.Init(g_xp)) { Print("[RISK] replay from store: skipped (cannot init replay executor)"); return; }
   CDryRunGateway gw;

   g_store.Flush();
   const long n = g_store.Count();
   long read_fail = 0, bars = 0;
   datetime pending = 0;
   double   pending_close = 0.0;
   const ulong t0 = GetMicrosecondCount();
   for(long i = g_store_start; i < n; i++)
   {
      MarketEvent e;
      e.Reset();
      if(!g_store.Read(i, e)) { read_fail++; continue; }
      if(e.type == GBE_EVT_NEW_BAR)
      {
         if(pending != 0)
         {
            ReplayRiskExecBar(pending, pending_close, rs, rc, rd, rk, re, gw);
            bars++;
         }
         pending = e.time;
         pending_close = e.price;
      }
      else
      {
         if(IsControlEvent(e.type)) rc.OnEvent(e, (pending != 0) ? pending : e.time);
         rs.OnEvent(e);
      }
   }
   if(pending != 0)
   {
      ReplayRiskExecBar(pending, pending_close, rs, rc, rd, rk, re, gw);
      bars++;
   }
   const ulong us = GetMicrosecondCount() - t0;

   string d1 = "";
   if(read_fail > 0)                       d1 += " read_fail";
   if(g_risk.Bars() != bars)               d1 += " bars";
   if(g_risk.Bars() != rk.Bars())          d1 += " replay_bars";
   if(g_risk.Approved() != rk.Approved())  d1 += " approved";
   if(g_risk.Rejected() != rk.Rejected())  d1 += " rejected";
   if(g_risk.Fp() != rk.Fp())              d1 += " fp";
   for(int k = 0; k < GBE_RISK_MAX_REASONS; k++)
      if(g_risk.ReasonCount(k) != rk.ReasonCount(k)) { d1 += " reasons"; break; }

   if(d1 == "")
      PrintFormat("[RISK] replay from store: MATCH | records=%I64d (from #%I64d) | bars=%I64d | approved=%I64d | rejected=%I64d | fp=%s | %.1f ms",
                  n - g_store_start, g_store_start, bars, rk.Approved(), rk.Rejected(),
                  GBE_Hex64(rk.Fp()), us / 1000.0);
   else
      PrintFormat("[RISK] replay from store: MISMATCH |%s | live: bars=%I64d approved=%I64d rejected=%I64d fp=%s | replay: bars=%I64d approved=%I64d rejected=%I64d fp=%s | read_fail=%I64d",
                  d1,
                  g_risk.Bars(), g_risk.Approved(), g_risk.Rejected(), GBE_Hex64(g_risk.Fp()),
                  rk.Bars(), rk.Approved(), rk.Rejected(), GBE_Hex64(rk.Fp()),
                  read_fail);

   if(!g_exec_on)
   {
      Print("[EXEC] replay from store: skipped (InpExecEnabled=false)");
      return;
   }

   string d2 = "";
   if(g_exec.Bars() != bars)                d2 += " bars";
   if(g_exec.Bars() != re.Bars())           d2 += " replay_bars";
   if(g_exec.Intents() != re.Intents())     d2 += " intents";
   if(g_exec.Filled() != re.Filled())       d2 += " filled";
   if(g_exec.Rejected() != re.Rejected())   d2 += " rejected";
   if(g_exec.Expired() != re.Expired())     d2 += " expired";
   if(g_exec.Fp() != re.Fp())               d2 += " fp";
   for(int k = 0; k < GBE_EXEC_MAX_REASONS; k++)
      if(g_exec.ReasonCount(k) != re.ReasonCount(k)) { d2 += " reasons"; break; }

   if(d2 == "")
      PrintFormat("[EXEC] replay from store: MATCH | records=%I64d (from #%I64d) | bars=%I64d | intents=%I64d | filled=%I64d | rejected=%I64d | fp=%s | %.1f ms",
                  n - g_store_start, g_store_start, bars, re.Intents(), re.Filled(), re.Rejected(),
                  GBE_Hex64(re.Fp()), us / 1000.0);
   else
      PrintFormat("[EXEC] replay from store: MISMATCH |%s | live: bars=%I64d intents=%I64d filled=%I64d rejected=%I64d fp=%s | replay: bars=%I64d intents=%I64d filled=%I64d rejected=%I64d fp=%s | read_fail=%I64d",
                  d2,
                  g_exec.Bars(), g_exec.Intents(), g_exec.Filled(), g_exec.Rejected(), GBE_Hex64(g_exec.Fp()),
                  re.Bars(), re.Intents(), re.Filled(), re.Rejected(), GBE_Hex64(re.Fp()),
                  read_fail);
}

int OnInit()
{
   if(StringFind(_Symbol, "XAUUSD") != 0)
   {
      Print("GoldBattleEngine: XAUUSD (optionally broker-suffixed) only. Current symbol: ", _Symbol);
      return INIT_FAILED;
   }

   // لا يوجد تجاوز لقيد "حساب تجريبي": إطفاء InpExecDemoOnly يمنع التهيئة نفسها.
   if(!InpExecDemoOnly)
   {
      Print("GoldBattleEngine: InpExecDemoOnly=false مرفوض: هذه النسخة لا ترسل إلا إلى حساب تجريبي، بلا تجاوز.");
      return INIT_PARAMETERS_INCORRECT;
   }
   // سطر أمان واحد يوصّف البيئة قبل أي شيء آخر: نوع الحساب، الأقفال، وما لا تدعمه هذه النسخة.
   {
      const long am = AccountInfoInteger(ACCOUNT_TRADE_MODE);
      string mode = "UNKNOWN";
      if(am == (long)ACCOUNT_TRADE_MODE_DEMO)         mode = "DEMO";
      else if(am == (long)ACCOUNT_TRADE_MODE_CONTEST) mode = "CONTEST";
      else if(am == (long)ACCOUNT_TRADE_MODE_REAL)    mode = "REAL";
      PrintFormat("[SAFETY] account mode=%s | terminal trade_allowed=%s | account trade_allowed=%s | expert_allowed=%s | demo_only=%s | REAL account: BLOCKED (no input can override) | execution release lock=%s | allow real send=%s | recovery after restart: RECOVERY_NOT_SUPPORTED (R6 is design only)",
                  mode,
                  (bool)MQLInfoInteger(MQL_TRADE_ALLOWED) ? "yes" : "no",
                  (bool)AccountInfoInteger(ACCOUNT_TRADE_ALLOWED) ? "yes" : "no",
                  (bool)AccountInfoInteger(ACCOUNT_TRADE_EXPERT) ? "yes" : "no",
                  InpExecDemoOnly ? "ON" : "off",
                  InpExecReleaseLock ? "ON" : "OFF",
                  InpExecAllowRealSend ? "on" : "off");
   }

   const bool real_demo_requested = InpExecEnabled && InpExecMode == GBE_EXEC_AUTO &&
                                    InpExecReleaseLock && InpExecAllowRealSend;
   if(real_demo_requested)
   {
      const long mode = AccountInfoInteger(ACCOUNT_TRADE_MODE);
      const long login = AccountInfoInteger(ACCOUNT_LOGIN);
      const string server = AccountInfoString(ACCOUNT_SERVER);
      if(mode != (long)ACCOUNT_TRADE_MODE_DEMO || login <= 0 ||
         server != GBE_REQUIRED_DEMO_SERVER || _Symbol != "XAUUSD")
      {
         PrintFormat("[SAFETY] execution blocked at init | reason=DEMO_IDENTITY_UNVERIFIED | mode=%I64d login=%I64d server=%s symbol=%s | required server=%s symbol=XAUUSD",
                     mode, login, server, _Symbol, GBE_REQUIRED_DEMO_SERVER);
         return INIT_FAILED;
      }
      if(!(bool)TerminalInfoInteger(TERMINAL_CONNECTED) ||
         !(bool)MQLInfoInteger(MQL_TRADE_ALLOWED) ||
         !(bool)AccountInfoInteger(ACCOUNT_TRADE_ALLOWED) ||
         !(bool)AccountInfoInteger(ACCOUNT_TRADE_EXPERT))
      {
         Print("[SAFETY] execution blocked at init | reason=TRADING_PERMISSION_UNAVAILABLE");
         return INIT_FAILED;
      }
      // ExecState persists only an idempotency floor, not live order/deal state.
      // Until broker reconciliation is durable, every requested real session fails closed.
      Print("[SAFETY] execution blocked at init | reason=RECOVERY_NOT_SUPPORTED | live orders/deals cannot be restored authoritatively after restart");
      return INIT_FAILED;
   }

   // وضع التنفيذ يجب أن يسمح بالتنفيذ أصلاً.
   if(InpExecEnabled && InpExecMode == GBE_EXEC_DISABLED)
   {
      Print("GoldBattleEngine: InpExecEnabled=true مع InpExecMode=DISABLED تناقض. اختر SIGNALS_ONLY أو AUTO.");
      return INIT_PARAMETERS_INCORRECT;
   }

   if(InpTestSignal != GBE_TESTSIG_OFF && !InpTestSignalAck)
   {
      Print("GoldBattleEngine: إشارة اختبار السباكة مطلوبة بلا تأكيد. ضع InpTestSignalAck=true إن كنت متأكداً.");
      return INIT_PARAMETERS_INCORRECT;
   }
   if(InpTestSignal != GBE_TESTSIG_OFF && (!InpDecEnabled || !InpRiskEnabled))
   {
      Print("GoldBattleEngine: إشارة اختبار السباكة تحتاج InpDecEnabled=true و InpRiskEnabled=true (وإلا لا معنى لها).");
      return INIT_PARAMETERS_INCORRECT;
   }
   if(InpTestSignal != GBE_TESTSIG_OFF)
      Print("[TEST] signal mode is ON | candidates are synthetic (alternating direction) | this is a wiring self-test, NOT a strategy");

   // لا يُعاد كتابة الوضع المطلوب: السجل يقول ما طلبه المالك، والحقول gateway=/send= تقول
   // ما سيحدث فعلاً. وضع AUTO بلا المفتاحين = تنفيذ وهمي، لا إرسال.
   g_mode = InpExecMode;
   if(g_mode == GBE_EXEC_AUTO)
   {
      if(InpExecReleaseLock && InpExecAllowRealSend)
         Print("GoldBattleEngine: AUTO مطلوب ومُفرج عنه | الإرسال الحقيقي ممكن، ومحصور بحساب تجريبي (أي حساب آخر يُرفض برمز NOT_DEMO)");
      else
         PrintFormat("GoldBattleEngine: AUTO مطلوب، لكن الإرسال الحقيقي مقفول (release lock=%s | allow real send=%s) | الوضع الفعلي: تنفيذ وهمي على gateway=mock | send=NO",
                     InpExecReleaseLock ? "ON" : "OFF", InpExecAllowRealSend ? "on" : "off");
   }

   g_warm = false; g_detect = false; g_ctrl_on = false; g_story_on = false; g_dec_on = false;
   g_risk_on = false; g_exec_on = false; g_exec_real = false;
   g_bars_done = 0; g_store_fail = 0; g_store_exec_block_noted = false; g_store_start = 0;
   g_n_attack = 0; g_n_defense = 0; g_n_break = 0; g_n_reject = 0;
   g_n_expired = 0; g_n_evicted = 0;
   g_w_created = 0; g_w_expired = 0; g_w_evicted = 0;
   g_ctrl_fed = 0; g_ctrl_flips = 0; g_ctrl_prev = GBE_CONTROL_CONTESTED;
   g_fp_story = 0; g_story_fed = 0; g_fp_dec = 0; g_fp_risk = 0; g_fp_exec = 0; g_sym_hash = 0; g_txn_seen = 0; g_txn_applied = 0;
   g_deal_foreign = 0;
   g_data_bad = 0; g_data_wait = 0; g_data_exec_block_noted = false;
   g_acct_refresh = 0; g_acct_fail = 0; g_acct_same = 0;

   if(!g_events.Init(512))                            return INIT_FAILED;
   if(!g_data.Init(_Symbol, InpM5Bars, InpHtfBars))   return INIT_FAILED;
   if(!g_atr.Init(InpAtrPeriod))                      return INIT_PARAMETERS_INCORRECT;
   if(InpAtrPerTimeframe)
   {
      for(int k = 0; k < GBE_NTF; k++)
         if(!g_atr_tf[k].Init(InpAtrPeriod)) return INIT_PARAMETERS_INCORRECT;
   }
   if(!g_sm.Init(32, 24) || !g_sm.LoadDefaultRules()) return INIT_FAILED;

   if(InpDetect)
   {
      BattleParams p;
      p.attack_k = InpAttackK; p.tail_ratio = InpTailRatio;
      p.break_closes = InpBreakCloses; p.expire_bars = InpExpireBars;
      if(!p.Valid())
      {
         Print("GoldBattleEngine: عتبات الكواشف غير صالحة. المطلوب: AttackK>=0 و 0<TailRatio<=1 و BreakCloses>=1 و ExpireBars>=1");
         return INIT_PARAMETERS_INCORRECT;
      }
      if(InpMaxBattles > GBE_OUT_CAP - GBE_OUT_RESERVE)
      {
         PrintFormat("GoldBattleEngine: InpMaxBattles=%d يتجاوز الحد المسموح (%d) المحدّد بسعة مصفوفة الأحداث", 
                     InpMaxBattles, GBE_OUT_CAP - GBE_OUT_RESERVE);
         return INIT_PARAMETERS_INCORRECT;
      }
      int w[GBE_NTF];
      w[0] = InpWinD1; w[1] = InpWinH4; w[2] = InpWinH1; w[3] = InpWinM15; w[4] = InpWinM5;
      if(!g_book.Init(w))
      {
         Print("GoldBattleEngine: نوافذ المستويات غير صالحة (فعّل إطاراً واحداً على الأقل بقيمة > 0)");
         return INIT_PARAMETERS_INCORRECT;
      }
      // No separate "per-tf ATR without any level window" check: g_book.Init(w)
      // above already rejects an all-zero window set, so that state cannot be
      // reached here. With at least one window enabled the flag is meaningful
      // (timeframes whose ATR is not ready fall back to the M5 ATR).
      if(!g_battles.Init(p, InpMaxBattles, InpAtrPerTimeframe)) return INIT_PARAMETERS_INCORRECT;
      g_detect = true;
   }

   if(InpControl)
   {
      if(!g_detect)
      {
         Print("GoldBattleEngine: محلّل السيطرة يحتاج InpDetect=true (مصدره أحداث المعركة)");
         return INIT_PARAMETERS_INCORRECT;
      }
      g_cp.Reset();
      g_cp.window_bars = InpCtrlWindowBars;
      g_cp.w_attack    = InpCtrlWAttack;
      g_cp.w_defense   = InpCtrlWDefense;
      g_cp.w_break     = InpCtrlWBreak;
      g_cp.w_rejection = InpCtrlWRejection;
      g_cp.w_d1        = InpCtrlWD1;
      g_cp.w_h4        = InpCtrlWH4;
      g_cp.w_h1        = InpCtrlWH1;
      g_cp.w_m15       = InpCtrlWM15;
      g_cp.w_m5        = InpCtrlWM5;
      g_cp.contested_threshold = InpCtrlThreshold;
      g_cp.hysteresis          = InpCtrlHysteresis;
      if(!g_control.Init(g_cp))
      {
         Print("GoldBattleEngine: مدخلات المحلّل غير صالحة. المطلوب: WindowBars>=1 وكل الأوزان والعتبات >= 0");
         return INIT_PARAMETERS_INCORRECT;
      }
      g_fp_ctrl = ControlFingerprint();
      g_ctrl_on = true;
   }

   // محرك القصة: طبقة مستقلة، تقرأ أحداث المعركة وحدها. لا تغيّر أي حدث ولا تغذّي المحلّل.
   if(InpStory)
   {
      if(!g_detect)
      {
         Print("GoldBattleEngine: محرك القصة يحتاج InpDetect=true (مصدره أحداث المعركة)");
         return INIT_PARAMETERS_INCORRECT;
      }
      StoryParams sp;
      sp.Reset();
      sp.capacity = InpMaxBattles;
      if(!g_story.Init(sp))
      {
         PrintFormat("GoldBattleEngine: سعة محرك القصة غير صالحة (1..%d)", GBE_STORY_MAX_ACTIVE);
         return INIT_PARAMETERS_INCORRECT;
      }
      g_fp_story = StoryFingerprint();
      g_story_on = true;
   }

   // طبقة القرار: تقرأ Story + Control فقط. لا تغيّر أي حدث ولا تكتب في السجل.
   g_fp_dec = DecisionFingerprint();          // بصمة الإعداد حتى لو كانت الطبقة مطفأة
   if(InpDecEnabled)
   {
      if(!g_story_on)
      {
         Print("GoldBattleEngine: طبقة القرار تحتاج InpStory=true (مصدرها القصة)");
         return INIT_PARAMETERS_INCORRECT;
      }
      if(!g_ctrl_on)
      {
         Print("GoldBattleEngine: طبقة القرار تحتاج InpControl=true؛ تمرير نتيجة Control فارغة ممنوع");
         return INIT_PARAMETERS_INCORRECT;
      }
      DecisionParams dp;
      FillDecisionParams(dp);
      if(!g_decision.Init(dp))
      {
         Print("GoldBattleEngine: معاملات طبقة القرار غير صالحة. المطلوب: MinStoryEvents>=1 و MaxCandidates>=0 و CooldownBars>=0");
         return INIT_PARAMETERS_INCORRECT;
      }
      g_dec_on = true;
   }

   // ---- المخاطرة: تحتاج قراراً مفعّلاً. اللقطة تُجمَّد الآن وتُستعمل حياً وفي الإعادة ----
   if(InpRiskEnabled)
   {
      if(!g_dec_on)
      {
         Print("GoldBattleEngine: طبقة المخاطرة تحتاج InpDecEnabled=true (مصدرها القرار)");
         return INIT_PARAMETERS_INCORRECT;
      }
      FillRiskParams(g_rp);
      if(!g_risk.Init(g_rp))
      {
         Print("GoldBattleEngine: معاملات المخاطرة غير صالحة (قيمة سالبة أو نسبة هامش > 1)");
         return INIT_PARAMETERS_INCORRECT;
      }
      if(!g_risk_adapter.LoadSpec(_Symbol, g_spec))
      {
         Print("GoldBattleEngine: مواصفات الرمز غير قابلة للاستخدام (point/tick/step أو tick_value معدوم). لا مخاطرة بلا مواصفات.");
         return INIT_PARAMETERS_INCORRECT;
      }
      if(!g_risk_adapter.LoadAccountWithRisk(g_acct, _Symbol, InpExecMagic, g_spec,
                                             g_rp.max_daily_loss_money > 0.0))
      {
         Print("GoldBattleEngine: لقطة الحساب غير صالحة عند التهيئة");
         return INIT_PARAMETERS_INCORRECT;
      }
      if(g_rp.max_daily_loss_money > 0.0 && !g_acct.daily_loss_valid)
      {
         Print("GoldBattleEngine: لا يمكن إثبات صافي خسارة اليوم من سجل الوسيط؛ سقف الخسارة اليومية fail-closed");
         return INIT_FAILED;
      }
      g_sym_hash = SymbolHash();
      g_fp_risk  = RiskFingerprint();
      g_risk_on  = true;
   }

   // ---- التنفيذ: يحتاج مخاطرة مفعّلة. البوابة الحقيقية لا تُختار إلا بقفل وإذن معاً ----
   if(InpExecEnabled)
   {
      if(!g_risk_on)
      {
         Print("GoldBattleEngine: طبقة التنفيذ تحتاج InpRiskEnabled=true");
         return INIT_PARAMETERS_INCORRECT;
      }
      // الإرسال الحقيقي يحتاج ثلاثة أشياء معاً: وضع AUTO + قفل الإفراج + إذن الإرسال.
      // غياب أي واحد منها يعني بوابة جافة، ويُطبع ذلك صريحاً.
      g_exec_real = (InpExecMode == GBE_EXEC_AUTO) && InpExecReleaseLock && InpExecAllowRealSend;
      if(g_exec_real)
      {
         if(!InpLogEvents || InpExecMaxOpen <= 0 || InpExecTimeoutBars <= 0 ||
            InpRiskVolumeLots <= 0.0 || InpRiskSlPoints <= 0 || InpRiskTpPoints <= 0 ||
            InpRiskMaxRiskMoney <= 0.0 || InpRiskMaxOpenRisk <= 0.0 || InpRiskMaxPositions <= 0 ||
            InpRiskMaxMarginPct <= 0.0 || InpRiskMaxSpreadPoints <= 0.0 ||
            InpRiskMinRR <= 0.0 || InpRiskMaxDailyLossMoney <= 0.0 ||
            InpExecDeviationPts <= 0 ||
            (long)InpRiskEntrySlippageBufferPoints < 2 * (long)InpExecDeviationPts ||
            InpRiskDupBars <= 0 || InpExecDedupBars <= 0 ||
            InpRiskMaxPositions != 1 || InpExecMaxOpen != 1 ||
            !InpRiskLiveSnapshot || !InpDecLogEveryBar || !InpRiskLogEveryBar ||
            !InpExecLogEveryBar || InpExecMagic == 0)
         {
            Print("[SAFETY] execution blocked at init | reason=DEMO_EXEC_CONFIG_INCOMPLETE | require event log, max-open, timeout, volume, SL, TP, per-trade and cumulative open-risk budgets, position cap, explicit margin cap, spread cap, minimum RR, daily loss cap, adverse-slippage buffer >= twice the preflight/server deviation allowance, duplicate windows, max-one position policy, live account refresh, per-bar decision/risk/execution logs and nonzero magic");
            return INIT_PARAMETERS_INCORRECT;
         }
      }
      g_gw_real.Config(InpExecReleaseLock, InpExecAllowRealSend, InpExecDemoOnly, _Symbol, InpExecMagic);
      g_gw_real.SetOrderOptions(InpExecDeviationPts, InpExecFilling);
      if(InpExecReleaseLock || InpExecAllowRealSend)
      {
         string pf_detail = "";
         const int pf = g_gw_real.Preflight(pf_detail);
         if(pf == GBE_EXEC_R_OK)
            PrintFormat("[EXEC] real gateway preflight: OK | account=%s | demo_only=%s | magic=%I64u | deviation=%d pts | filling=%d | a send would be allowed",
                        AccountInfoString(ACCOUNT_COMPANY), InpExecDemoOnly ? "ON" : "off",
                        InpExecMagic, InpExecDeviationPts, InpExecFilling);
         else
         {
            PrintFormat("[EXEC] real gateway preflight: refused=%s | %s", ExecReasonName(pf), pf_detail);
            if(g_exec_real)
            {
               PrintFormat("[SAFETY] execution blocked at init | reason=REAL_GATEWAY_PREFLIGHT_FAILED | %s", pf_detail);
               return INIT_FAILED;
            }
         }
      }
      FillExecParams(g_xp);
      g_xp.gateway = g_exec_real ? GBE_GW_REAL : GBE_GW_DRYRUN;
      // SIGNALS_ONLY: الطبقة تعمل وتُحصي، لكن كل نية تُرفض بنيوياً بـ DISABLED.
      // لا تعبئة وهمية ولا حقيقية في هذا الوضع.
      if(InpExecMode == GBE_EXEC_SIGNALS_ONLY)
         g_xp.enabled = false;
      if(!g_exec.Init(g_xp))
      {
         Print("GoldBattleEngine: معاملات التنفيذ غير صالحة (max_open/timeout/dedup لا تقبل السالب)");
         return INIT_PARAMETERS_INCORRECT;
      }
      if(g_exec_real && !InpExecPersistState)
      {
         Print("GoldBattleEngine: الإرسال الحقيقي يحتاج InpExecPersistState=true. بلا أرضية استئناف محفوظة لا يمكن ضمان منع التكرار بعد إعادة التشغيل ⇒ رفض.");
         return INIT_PARAMETERS_INCORRECT;
      }
      PrintFormat("[REGISTRY] capacity=%d slots | journal cap=%d is diagnostic only | overflow policy: refuse BEFORE the gateway | automatic eviction: NO | unresolved entries are never released",
                  g_exec.RegistryCapacity(), GBE_EXEC_JOURNAL_CAP);
      g_fp_exec = ExecFingerprint(g_xp);
      g_exec_state.SetName(InpExecStateFile);
      bool restart_state_valid = false;
      if(InpExecPersistState)
      {
         long  lb = -1;
         ulong id = 0;
         ulong fp = 0;
         ExecStateSlot restored[];
         if(g_exec_state.Load(lb, id, fp, restored))
         {
            if(CExecStateStore::MatchesConfig(lb, fp, g_fp_exec))
            {
               g_exec.SeedRestart(lb, id);
               restart_state_valid = true;
               PrintFormat("[EXEC] restart state loaded | floor bar=%I64d | identity=%s | exec config=%s",
                           lb, GBE_Hex64(id), GBE_Hex64(fp));

               // 4b-2: broker-truth reconciliation.
               //
               // The decision logic is PURE and lives in ExecRecovery.mqh, so it is
               // testable without a terminal. This block only builds the snapshot
               // and acts on the verdicts.
               BrokerPosition bsnap[];
               ArrayResize(bsnap, 0);
               if(g_exec_real)
               {
                  const int total = PositionsTotal();
                  for(int pi = 0; pi < total; pi++)
                  {
                     const ulong ptk = PositionGetTicket(pi);
                     if(ptk == 0) continue;
                     if(!PositionSelectByTicket(ptk)) continue;
                     BrokerPosition bp;
                     bp.Reset();
                     bp.ticket    = ptk;
                     bp.direction = (PositionGetInteger(POSITION_TYPE) == (long)POSITION_TYPE_BUY) ? (int)GBE_BUY : (int)GBE_SELL;
                     bp.sl        = PositionGetDouble(POSITION_SL);
                     bp.tp        = PositionGetDouble(POSITION_TP);
                     bp.volume    = PositionGetDouble(POSITION_VOLUME);
                     bp.magic     = (ulong)PositionGetInteger(POSITION_MAGIC);
                     bp.symbol    = PositionGetString(POSITION_SYMBOL);
                     // B1: the broker reports POSITION_TIME, not a bar index. The
                     // timeout is measured in bars, so without this every
                     // recovered position was un-ageable and could never expire.
                     const datetime pos_time = (datetime)PositionGetInteger(POSITION_TIME);
                     const datetime now_ts   = TimeCurrent();
                     int shift = -1;
                     if(pos_time > 0 && pos_time <= now_ts)
                        shift = iBarShift(_Symbol, PERIOD_M5, pos_time, false);
                     bp.open_bar      = GBE_ComputeOpenBar(pos_time, now_ts, shift, g_bars_done);
                     bp.anchor_source = (int)GBE_AnchorSourceOf(pos_time, now_ts, shift);
                     const int bn = ArraySize(bsnap);
                     ArrayResize(bsnap, bn + 1);
                     bsnap[bn] = bp;
                  }
               }
               else
               {
                  // Dryrun has no broker: the persisted file is the truth, so the
                  // snapshot is built from it. This keeps ONE reconciliation path.
                  for(int i = 0; i < ArraySize(restored); i++)
                  {
                     if(restored[i].ticket == 0) continue;
                     BrokerPosition bp;
                     bp.Reset();
                     bp.ticket    = restored[i].ticket;
                     bp.direction = restored[i].direction;
                     bp.sl        = restored[i].sl;
                     bp.tp        = restored[i].tp;
                     bp.volume    = 0.0;
                     bp.magic     = (ulong)GBE_EXEC_MAGIC_SIM;   // macro types as long; field is ulong
                     bp.symbol    = _Symbol;
                     bp.open_bar  = restored[i].open_bar;
                     const int bn = ArraySize(bsnap);
                     ArrayResize(bsnap, bn + 1);
                     bsnap[bn] = bp;
                  }
               }

               // Set F: the tickets the state file believes are open.
               // B2 (Option A): there is no in-flight set. It is not persisted, so
               // it would always be empty here, and the two "stale in flight"
               // verdicts could never fire. A position that survives a restart is
               // already covered by KEEP/ADOPT (broker has it) or GHOST (it does not).
               ulong fset[];
               ArrayResize(fset, ArraySize(restored));
               for(int i = 0; i < ArraySize(restored); i++) fset[i] = restored[i].ticket;

               const ReconResult rec = GBE_Reconcile(
                  g_exec_real ? (ulong)InpExecMagic : (ulong)GBE_EXEC_MAGIC_SIM,
                  _Symbol, bsnap, fset, ArraySize(fset), lb);

               for(int i = 0; i < ArraySize(rec.items); i++)
               {
                  switch(rec.items[i].verdict)
                  {
                     case GBE_RECON_ORPHAN:
                        PrintFormat("[DEAL] orphan_no_protection | ticket=%I64u | a broker position on our magic/symbol has no SL/TP: not adopted, all new intents refused until it is closed by a human",
                                    rec.items[i].ticket);
                        break;
                     case GBE_RECON_GHOST:
                        PrintFormat("[DEAL] ghost_dropped | ticket=%I64u | the state file listed it but the broker does not hold it: removed from the books, no close line",
                                    rec.items[i].ticket);
                        break;
                     case GBE_RECON_FOREIGN:
                        PrintFormat("[DEAL] foreign_magic_warning | ticket=%I64u | not our magic/symbol: never adopted, never touched",
                                    rec.items[i].ticket);
                        break;
                     case GBE_RECON_ADOPT:
                        // B1: the anchor and its provenance are logged, so a
                        // reader can tell a measured bar from a fallback and see
                        // how many bars of age the position already carries.
                        PrintFormat("[DEAL] orphan_adopt | ticket=%I64u | open_bar=%I64d | source=%s | age_bars=%I64d | direction=%s sl=%.5f tp=%.5f | adopted with protection taken FROM THE BROKER",
                                    rec.items[i].ticket, rec.items[i].open_bar,
                                    GBE_AnchorSourceName((ENUM_GBE_ANCHOR_SOURCE)rec.items[i].anchor_source),
                                    g_bars_done - rec.items[i].open_bar,
                                    DecName((ENUM_GBE_DECISION)rec.items[i].direction),
                                    rec.items[i].sl, rec.items[i].tp);
                        // The anchor from the reconciliation, not from the file:
                        // the broker-derived bar is the one the timeout must use.
                        if(!g_exec_real)
                           g_gw_mock.RestoreOpen(rec.items[i].ticket, rec.items[i].direction,
                                                 rec.items[i].sl, rec.items[i].tp, 0.0,
                                                 rec.items[i].open_bar);
                        break;
                  }
               }

               g_exec.SetOrphanBlocking(rec.orphan_blocking);
               PrintFormat("[EXEC] restart reconcile | kept=%d adopted=%d orphan_no_protection=%d ghost_dropped=%d foreign=%d | open=%d | orphan_blocking=%s | floor_bar=%I64d",
                           rec.kept, rec.adopted, rec.orphans, rec.ghosts, rec.foreign,
                           GBE_ReconOpenCount(rec),
                           rec.orphan_blocking ? "ON (new intents refused)" : "off",
                           rec.floor_bar);
            }
            else
            {
               PrintFormat("[EXEC] restart state ignored: invalid floor or different configuration (file=%s, now=%s)",
                           GBE_Hex64(fp), GBE_Hex64(g_fp_exec));
            }
         }
         else
            Print("[EXEC] restart state: none (fresh session; the floor is unseeded)");
      }
      else
         Print("[EXEC] restart state: persistence off (InpExecPersistState=false; the floor is unseeded)");
      if(g_exec_real && !restart_state_valid)
      {
         Print("[SAFETY] execution blocked at init | reason=RESTART_STATE_UNAVAILABLE | real-send requires a valid matching restart floor");
         return INIT_FAILED;
      }

      // مصالحة بداية الجلسة: قراءة فقط لما يملكه هذا الإكسبيرت (magic + رمز).
      const int mine = g_exec_real ? g_gw_real.OpenCount() : g_gw_mock.OpenCount();
      PrintFormat("[EXEC] reconcile | gateway=%s | fills=%s | positions(magic+symbol)=%d | max_open=%d | journal=0 | kill_switch=%s",
                  GwName(g_xp.gateway), g_exec_real ? "demo-broker" : "mock(in-memory)",
                  mine, g_xp.max_open, InpExecKillSwitch ? "ON" : "off");
      if(InpExecMode == GBE_EXEC_SIGNALS_ONLY)
         Print("[EXEC] mode=SIGNALS_ONLY: التنفيذ معطّل بنيوياً (كل نية ⇒ DISABLED)؛ لا تعبئة وهمية ولا حقيقية.");
      g_exec_on = true;
   }

   // بصمة التكوين. عند إطفاء الكواشف تُمرَّر نوافذ وعتبات صفرية (لا يطابقها أي تكوين صالح).
   // مدخلات المحلّل ليست جزءاً منها عمداً: هي لا تغيّر الأحداث المسجّلة.
   {
      int    fw[GBE_NTF];
      ArrayInitialize(fw, 0);
      double fk = 0.0, ft = 0.0;
      int    fb = 0, fe = 0, fm = 0;
      if(g_detect)
      {
         fw[0] = InpWinD1; fw[1] = InpWinH4; fw[2] = InpWinH1; fw[3] = InpWinM15; fw[4] = InpWinM5;
         fk = InpAttackK; ft = InpTailRatio;
         fb = InpBreakCloses; fe = InpExpireBars; fm = InpMaxBattles;
      }
      g_fp = GBE_ConfigFingerprint(_Symbol, InpM5Bars, InpHtfBars, InpAtrPeriod,
                                   fw, fk, ft, fb, fe, fm,
                                   (g_detect && InpAtrPerTimeframe));
   }

   if(InpLogEvents)
   {
      const string fname = "GBE_events_" + _Symbol + ".bin";
      // في الـ Tester يبقى الملف بين التشغيلات (والزمن يبدأ من جديد) فنبدأ نظيفاً
      if(MQLInfoInteger(MQL_TESTER)) FileDelete(fname);
      if(!g_store.OpenWithFingerprint(fname, g_fp))
      {
         Print("GoldBattleEngine: cannot open event store (", fname,
               "). الملف تالف أو ليس ملف أحداث لهذا المحرك، أو خطأ I/O. err=", GetLastError());
         return INIT_FAILED;
      }
      if(g_store.ArchivedName() != "")
      {
         const string old_tag = (g_store.PrevVersion() == GBE_STORE_VERSION_2)
                                ? GBE_Hex64(g_store.PrevFingerprint()) : "v1 (legacy, no fingerprint)";
         PrintFormat("[STORE] config changed (old=%s) -> old file archived as %s | new file started",
                     old_tag, g_store.ArchivedName());
      }
      PrintFormat("[STORE] %s | config=%s | records=%I64d", fname, GBE_Hex64(g_fp), g_store.Count());
      // استكمال المعرّفات بعد إعادة التشغيل (لا تكرار داخل الملف نفسه)
      if(g_store.Count() > 0)
      {
         MarketEvent last;
         if(g_store.Read(g_store.Count() - 1, last)) g_ids.Reset(last.id + 1);
      }
      g_store_start = g_store.Count();   // بداية سجلات هذه الجلسة (لفحص Replay)
   }

   g_probe_tick.Init("OnTick",     InpProfile);
   g_probe_data.Init("DataUpdate", InpProfile);
   g_probe_bar.Init("NewBarPipeline", InpProfile);

   PrintFormat("GoldBattleEngine v1.20 (phase 7) | mode=%d | %s | log=%s | profile=%s | detect=%s | config=%s",
               (int)g_mode, _Symbol, InpLogEvents ? "on" : "off", InpProfile ? "on" : "off",
               g_detect ? "on" : "off", GBE_Hex64(g_fp));
   if(g_ctrl_on)
      PrintFormat("[CONTROL] enabled | window=%d bars | ctrl config=%s | threshold=%.4f hysteresis=%.4f (placeholder, not calibrated)",
                  InpCtrlWindowBars, GBE_Hex64(g_fp_ctrl), InpCtrlThreshold, InpCtrlHysteresis);
   if(g_story_on)
      PrintFormat("[STORY] enabled | story v=%d | capacity=%d | story config=%s | end classes are counts only (no interpretation)",
                  GBE_STORY_LOGIC_VERSION, InpMaxBattles, GBE_Hex64(g_fp_story));
   // DESIGN_STAGE_C §8: هذا السطر يظهر دائماً، وبقيمة enabled صريحة.
   PrintFormat("[DECISION] enabled | decision v=%d | enabled=%s | broken_policy=%s | unbroken_policy=%s | control=%s | min_events=%d | max_candidates=%d | cooldown=%d bars | dec config=%s",
               GBE_DECISION_LOGIC_VERSION, g_dec_on ? "YES" : "NO",
               DecPolicyName(InpDecBrokenPolicy), DecPolicyName(InpDecUnbrokenPolicy),
               (InpDecRequireControl == GBE_CTRL_AGREE) ? "veto(AGREE)" : "ignored", InpDecMinStoryEvents, InpDecMaxCandidates,
               InpDecCooldownBars, GBE_Hex64(g_fp_dec));
   // سطر جديد (v1.20.4): قيدا v2 صريحان، وحدودهما الهندسية.
   PrintFormat("[DECISION] constraints | allowed_dir=%s | coherence=%s | geometry: RES+broken=BULLISH, SUP+hold=BULLISH, SUP+broken=BEARISH, RES+hold=BEARISH | version=%d",
               AllowedDirName(InpDecAllowedDirection), InpDecRequireCoherence ? "ON" : "off",
               GBE_DECISION_LOGIC_VERSION);
   if(g_risk_on)
      PrintFormat("[RISK] enabled | risk v=%d | volume=%.2f | sl=%d pts | tp=%d pts | max_risk=%.2f | max_open_risk=%s | max_positions=%d | position_owner=%s+%I64u | margin_pct=%.4f | max_spread=%.1f pts | min_rr=%.2f | max_daily_loss=%.2f | entry_slippage_buffer=%d pts | dup=%d bars | cooldown=%d bars | point=%.5f tick=%.5f tick_value_max=%.5f stops_level=%d | equity=%.2f open=%d open_risk=%.2f unknown=%d daily_loss=%.2f valid=%s | risk config=%s",
                  GBE_RISK_LOGIC_VERSION, g_rp.volume_lots, g_rp.sl_points, g_rp.tp_points, g_rp.max_risk_money,
                  (g_rp.max_open_risk_money > 0.0) ? "on" : "off", g_rp.max_positions, _Symbol, InpExecMagic,
                  g_rp.max_margin_pct, g_rp.max_spread_points, g_rp.min_rr, g_rp.max_daily_loss_money,
                  g_rp.entry_slippage_buffer_points, g_rp.dup_window_bars, g_rp.cooldown_bars,
                  g_spec.point, g_spec.tick_size, g_spec.tick_value, g_spec.stops_level,
                  g_acct.equity, g_acct.open_positions, g_acct.open_risk_money, g_acct.open_risk_unknown,
                  g_acct.daily_loss_money, g_acct.daily_loss_valid ? "yes" : "no",
                  GBE_Hex64(g_fp_risk));
   if(g_exec_on)
      PrintFormat("[EXEC] enabled | exec v=%d | requested_mode=%s | gateway=%s | send=%s | fills=%s | release_lock=%s | allow_real_send=%s | demo_only=%s | kill_switch=%s | max_open=%d | timeout=%d bars | dedup=%d bars | exec config=%s",
                  GBE_EXEC_LOGIC_VERSION, EnumToString(g_mode), GwName(g_xp.gateway),
                  g_exec_real ? "YES" : "NO (no gateway can send)",
                  g_exec_real ? "demo-broker" : "mock(in-memory)",
                  InpExecReleaseLock ? "ON" : "OFF", InpExecAllowRealSend ? "on" : "off",
                  InpExecDemoOnly ? "yes" : "no", InpExecKillSwitch ? "ON" : "off",
                  g_xp.max_open, g_xp.timeout_bars, g_xp.dedup_bars, GBE_Hex64(g_fp_exec));

   // P1/C3: the timeout has exactly ONE source. This line states the value and
   // where it came from, so a log can never again leave the effective timeout
   // ambiguous between the input default, the .set file and the code.
   PrintFormat("[EXEC] timeout_bars=%d (source=InpExecTimeoutBars, production default=%d) | applies to: unfilled orders (Cancel/EXPIRED) and filled positions (CLOSED_BY_TIMEOUT)",
               g_xp.timeout_bars, 12);
   // A2: the close-confirm window, with its source named, so the number in a log
   // can never again be an unmeasured constant.
   PrintFormat("[EXEC] close_confirm_bars=%d (source=%s, resolved=%d)",
               InpExecCloseConfirmBars,
               (InpExecCloseConfirmBars > 0) ? "InpExecCloseConfirmBars" : "InpExecTimeoutBars (x1)",
               g_xp.CloseConfirmBars());

   // سطران جديدان: مجموعتا [INIT] و[SAFETY] (مفردات أسباب الرفض المسماة).
   PrintFormat("[INIT] v1.20 phase 7 | symbol=%s digits=%d point=%.5f | timeframes=D1,H4,H1,M15,M5 (top-down) | ATR(%d) seeded=%s | layers: detect=%s control=%s story=%s decision=%s risk=%s exec=%s(%s) | caps: journal=%d registry=%d deals=%d | config=%s",
               _Symbol,
               (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS),
               SymbolInfoDouble(_Symbol, SYMBOL_POINT),
               InpAtrPeriod, g_atr.IsReady() ? "yes" : "no",
               g_detect ? "on" : "off", g_ctrl_on ? "on" : "off", g_story_on ? "on" : "off",
               g_dec_on ? "on" : "off", g_risk_on ? "on" : "off",
               g_exec_on ? "on" : "off", g_exec_on ? GwName(g_xp.gateway) : "none",
               GBE_EXEC_JOURNAL_CAP, g_exec.RegistryCapacity(), GBE_EXEC_DEAL_CAP,
               GBE_Hex64(g_fp));
   // Only tokens the engine can actually print are listed here. The situation
   // vocabulary (INVALID_MARKET_DATA, INSUFFICIENT_HISTORY, UNMATCHED_DEAL) is
   // emitted by [DATA]/[DEAL] lines; every order-level refusal is a named
   // GBE_EXEC_R_* value printed by ExecReasonName. Mixing the two vocabularies
   // made earlier banners promise reasons that never appear (audit CB-10).
   PrintFormat("[SAFETY] refusal vocabulary | order-level (GBE_EXEC_R_* named in [EXEC] lines): DISABLED, NO_APPROVAL, NOT_CONFIGURED, BAD_INTENT, GATEWAY_REFUSED, GATEWAY_NOT_IMPLEMENTED, GATEWAY_MISMATCH, MAX_OPEN, DUPLICATE_INTENT, ID_EXHAUSTED, TIMEOUT, KILL_SWITCH, REAL_SEND_LOCKED, TRADE_NOT_ALLOWED, NOT_DEMO, SYMBOL_TRADE_DISABLED, UNKNOWN_OUTCOME, IDENTITY_REPLAY, PREFLIGHT_FAILED, REGISTRY_FULL, RECOVERY_NOT_SUPPORTED | situation-level ([DATA]/[DEAL]/[RISK] lines): INVALID_MARKET_DATA, INSUFFICIENT_HISTORY, UNMATCHED_DEAL, DAILY_LOSS_UNKNOWN | REAL account: BLOCKED (no input can authorize a real send) | account demo=%s | release lock=%s",
               ((AccountInfoInteger(ACCOUNT_TRADE_MODE) == (long)ACCOUNT_TRADE_MODE_DEMO) ? "yes" : "no"),
               InpExecReleaseLock ? "ON" : "OFF");
   g_init_complete = true;      // only now may OnDeinit overwrite the state file
   return INIT_SUCCEEDED;
}

void OnTick()
{
   g_probe_tick.Begin();

   g_probe_data.Begin();
   const int nb = g_data.Update();      // 0 في معظم الـ ticks
   g_probe_data.End();

   if(!g_warm)
   {
      CMarketData *w = g_data.Frame(PERIOD_M5);
      if(w == NULL || !w.IsReady())
      {
         g_data_wait++;
         if(g_data_wait == 1)
            PrintFormat("[DATA] INSUFFICIENT_HISTORY | M5 bars=%d | the pipeline stays idle until the configured warm-up window is available (no trade, no guess)",
                        (w != NULL) ? w.Count() : 0);
      }
      if(w != NULL && w.IsReady() && g_data.AllReady())
      {
         WarmUp(w);
         // سطر جديد: مجموعة [DATA] مرة واحدة بعد أول تحميل ناجح (لا يتكرر).
         CMarketData *fd1  = g_data.Frame(PERIOD_D1);
         CMarketData *fh4  = g_data.Frame(PERIOD_H4);
         CMarketData *fh1  = g_data.Frame(PERIOD_H1);
         CMarketData *fm15 = g_data.Frame(PERIOD_M15);
         PrintFormat("[DATA] %s | bars: D1=%d H4=%d H1=%d M15=%d M5=%d | last closed M5=%s | all ready=%s | ATR(%d) ready=%s | source=closed bars only (shift 1), no future leakage",
                     _Symbol,
                     (fd1  != NULL) ? fd1.Count()  : 0,
                     (fh4  != NULL) ? fh4.Count()  : 0,
                     (fh1  != NULL) ? fh1.Count()  : 0,
                     (fm15 != NULL) ? fm15.Count() : 0,
                     w.Count(),
                     TimeToString(w.LastClosedTime(), TIME_DATE|TIME_MINUTES),
                     g_data.AllReady() ? "yes" : "no",
                     InpAtrPeriod, g_atr.IsReady() ? "yes" : "no");
      }
   }

   if(nb > 0 && g_warm && g_data.AllReady())
   {
      g_probe_bar.Begin();
      CMarketData *m5 = g_data.Frame(PERIOD_M5);
      for(int s = nb - 1; s >= 0; s--)  // الأقدم أولاً (يغطي الشموع الفائتة)
      {
         MqlRates r;
         if(m5 == NULL || !m5.Bar(s, r))
         {
            g_data_bad++;
            if(g_data_bad <= 5) PrintFormat("[DATA] INVALID_MARKET_DATA | bar unreadable (shift %d) - skipped, nothing is traded on it", s);
            continue;
         }
         if(!GBE_ValidClosedRatesBar(r))
         {
            g_data_bad++;
            if(g_data_bad <= 5)
               PrintFormat("[DATA] INVALID_MARKET_DATA | bar t=%s H=%.5f L=%.5f C=%.5f is not usable (zero/inverted price) - skipped, nothing is traded on it",
                           TimeToString(r.time, TIME_DATE|TIME_MINUTES), r.high, r.low, r.close);
            continue;
         }

         ControlResult cr_dec;
         MarketEvent e;
         e.Reset();
         e.id = g_ids.Next(); e.time = r.time; e.tf = PERIOD_M5;
         e.price = r.close;   e.type = GBE_EVT_NEW_BAR; e.source = GBE_SRC_MARKET_DATA;
         Record(e);

         // Detect Events → Battle Tracker (ATR قبل الشمعة)
         const int ne = Detect(r, g_ids);
         for(int j = 0; j < ne; j++)
         {
            Record(g_out[j]);
            if(g_sm.Process(g_out[j]))
               PrintFormat("[MARKET_STATE] transition | event_id=%I64u event=%s from=%s to=%s since=%s",
                           g_out[j].id, EnumToString(g_out[j].type),
                           MarketStateName(g_sm.Previous()), MarketStateName(g_sm.State()),
                           TimeToString(g_sm.Since(), TIME_DATE|TIME_MINUTES));
            // Story Engine: الأنواع الستة (أفعال + حدثا النهاية). لا يغذّي المحلّل ولا يقرأ منه.
            if(g_story_on && IsStoryEvent(g_out[j].type) && g_story.OnEvent(g_out[j])) g_story_fed++;
            // Control Analyzer: Attack/Defense/Break/Rejection فقط (NEW_BAR وأحداث النهاية لا تدخل).
            // العقد: أحداث الشمعة تُغذّى قبل OnBar لنفس الشمعة.
            if(g_ctrl_on && IsControlEvent(g_out[j].type) && g_control.OnEvent(g_out[j], r.time)) g_ctrl_fed++;
         }
         g_sm.OnBarClose(r.time);
         if(g_ctrl_on)
         {
            g_control.OnBar(r.time);     // عدّ الشمعة + إخلاء النافذة + حساب الدرجة والتصنيف
            const ENUM_GBE_CONTROL cs = g_control.State();
            if(cs != g_ctrl_prev) { g_ctrl_flips++; g_ctrl_prev = cs; }
         }

         // Decision: بعد أحداث الشمعة وبعد OnBar للمحلّل، مرة واحدة لكل شمعة.
         // يقرأ نتيجتي Story وControl فقط، ولا يكتب في السجل ولا يسحب معرّفات.
         DecisionResult dr_dec;
         dr_dec.Reset();
         if(g_dec_on)
         {
            cr_dec = g_control.Result();
            g_decision.OnBar(r.time, g_story, cr_dec);
            dr_dec = g_decision.Result();
            if(ApplyTestSignal(dr_dec, r.time, r.close) && InpRiskLogEveryBar)
               PrintFormat("[TEST] bar=%s synthetic candidate dir=%s price=%.3f (wiring self-test, not a strategy)",
                           TimeToString(r.time, TIME_DATE|TIME_MINUTES), DecName(dr_dec.decision), dr_dec.price);
            if(InpDecLogEveryBar)
            {
               PrintFormat("[DECISION] bar=%s dir=%s reason=%s setups=%I64d",
                           TimeToString(dr_dec.bar_time, TIME_DATE|TIME_MINUTES), DecName(dr_dec.decision),
                           DecReasonName(dr_dec.reason), g_decision.Setups());
            }
            // سطر جديد (v1.20.4): يُطبع عند وجود إعداد فعلي فقط، لا لكل شمعة.
            if(dr_dec.has_setup)
               PrintFormat("[DECISION] setup | bar=%s story=%I64u..%I64u kind=%s state=%s structural=%s policy=%s control=%s events=%d (breaks=%d rejections=%d defenses=%d) evidence=%d reason=%s -> %s",
                           TimeToString(dr_dec.bar_time, TIME_DATE|TIME_MINUTES), dr_dec.story_first_id,
                           dr_dec.story_last_id, KindName(dr_dec.kind),
                           dr_dec.story_broken ? "BROKEN" : "UNBROKEN", StructDirName(dr_dec.structural_dir),
                           DecPolicyName(dr_dec.story_broken ? InpDecBrokenPolicy : InpDecUnbrokenPolicy),
                           CtrlName(dr_dec.control), dr_dec.story_events, dr_dec.story_breaks,
                           dr_dec.story_rejections, dr_dec.story_defenses, dr_dec.evidence_count,
                           DecReasonName(dr_dec.reason), DecName(dr_dec.decision));
         }

         // Risk: بعد قرار الشمعة، مرة واحدة، بنفس اللقطة المجمّدة (لا قراءة منصّة على هذا المسار).
         RiskResult rr_dec;
         rr_dec.Reset();
         if(g_risk_on)
         {
            const bool snapshot_ok = RefreshAccountSnapshot();
            RiskRequest rq;
            FillRiskRequest(dr_dec, rq);
            AccountSnapshot eval_acct;
            if(snapshot_ok) eval_acct = g_acct;
            else             eval_acct.Reset();       // stale account values are never reused
            SymbolSpec eval_spec = g_spec;
            if(rq.has_candidate && (g_rp.max_spread_points > 0.0 || g_rp.max_margin_pct > 0.0))
            {
               double bid = 0.0, ask = 0.0, spread = -1.0;
               if(g_risk_adapter.CurrentQuote(_Symbol, g_spec, bid, ask, spread))
               {
                  eval_spec.spread_points = spread;
                  // Price from the executable quote side; preserve the story level for dedup.
                  double executable_price = 0.0;
                  if(GBE_ExecutableQuotePrice(rq.direction == GBE_BUY, bid, ask, executable_price))
                     rq.price = executable_price;
                  else
                     eval_spec.spread_points = -1.0;
                  if(g_rp.max_margin_pct > 0.0)
                  {
                     double required = 0.0;
                     const bool margin_ok = g_risk_adapter.MarginRequired(rq.direction == GBE_BUY,
                                                   _Symbol, g_rp.volume_lots,
                                                   (rq.direction == GBE_BUY) ? ask : bid, required);
                     eval_acct.margin_required = margin_ok ? required : 0.0;
                  }
               }
               else
               {
                  eval_spec.spread_points = -1.0;
                  eval_acct.margin_required = 0.0;
               }
            }
            g_risk.Evaluate(rq, eval_spec, eval_acct);
            rr_dec = g_risk.Result();
            if(InpRiskLogEveryBar)
               PrintFormat("[RISK] bar=%s approved=%s reason=%s dir=%s volume=%.2f sl:%.3f risk=%.2f | approved_total=%I64d",
                           TimeToString(rr_dec.bar_time, TIME_DATE|TIME_MINUTES),
                           rr_dec.approved ? "YES" : "no", RiskReasonName(rr_dec.reason),
                           DecName(rr_dec.direction), rr_dec.volume, rr_dec.sl_price, rr_dec.risk_money,
                           g_risk.Approved());
         }

         // Executor: يستهلك RiskResult فقط، ولا يعيد تقييم المخاطرة أبداً.
         if(g_exec_on)
         {
            if(g_exec_real && s > 0)
            {
               rr_dec.Reset();
               if(s == nb - 1)
                  PrintFormat("[SAFETY] execution skipped for recovered historical bars | queued M5 bars=%d | only the latest closed bar may create a DEMO intent", nb);
            }
            if(g_data_bad > 0)
            {
               rr_dec.Reset();
               if(!g_data_exec_block_noted)
               {
                  Print("[SAFETY] execution blocked | reason=INVALID_MARKET_DATA | one or more M5 bars were invalid/unreadable; entries remain blocked for this session");
                  g_data_exec_block_noted = true;
               }
            }
            if(InpLogEvents && g_store_fail > 0)
            {
               rr_dec.Reset();
               if(!g_store_exec_block_noted)
               {
                  Print("[SAFETY] execution blocked | reason=EVENT_STORE_INCOMPLETE | event history failed; new intents refused for the rest of this session");
                  g_store_exec_block_noted = true;
               }
            }
            // Phase 3: the close loop needs the bar's executable quote. A BUY is
            // judged on the bid and a SELL on the ask (see GBE_LevelHit), so both
            // are passed and neither is derived from close[].
            // Phase 3: the close loop needs an executable quote. The risk block
            // above has its own bid/ask, but they are scoped to that block and
            // are only fetched when a spread/margin gate is configured -- so they
            // are NOT reused here. This is the terminal's current quote at the
            // moment the new bar opens, which is the price the previous bar's
            // positions would actually be closed at.
            //
            // An unusable quote becomes 0/0 on purpose: GBE_LevelHit then closes
            // nothing rather than guessing, and only the bar-based timeout can
            // still act. Never derive a close price from close[] instead.
            double exec_bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
            double exec_ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
            if(!(exec_bid > 0.0) || !(exec_ask > 0.0) || exec_ask < exec_bid)
            {
               exec_bid = 0.0;
               exec_ask = 0.0;
            }
            if(g_exec_real) g_exec.OnBar(rr_dec, g_gw_real, g_sym_hash, exec_bid, exec_ask);
            else            g_exec.OnBar(rr_dec, g_gw_mock, g_sym_hash, exec_bid, exec_ask);
            if(InpExecLogEveryBar)
               PrintFormat("[EXEC] bar=%s reason=%s intents=%I64d filled=%I64d rejected=%I64d open=%d",
                           TimeToString(r.time, TIME_DATE|TIME_MINUTES), ExecReasonName(g_exec.LastReason()),
                           g_exec.Intents(), g_exec.Filled(), g_exec.Rejected(),
                           g_exec_real ? g_gw_real.OpenCount() : g_gw_mock.OpenCount());
         }

         g_atr.Update(r.high, r.low, r.close);
         if(InpAtrPerTimeframe) UpdateTfAtr(r.time);
         g_bars_done++;
         // المراحل التالية: Risk → Execute
      }
      g_probe_bar.End();
   }

   g_probe_tick.End();
}

// توجيه إشعارات الوسيط إلى المحرّك: تحويل الحالة فقط، بلا إعادة إرسال.
void OnTradeTransaction(const MqlTradeTransaction &trans, const MqlTradeRequest &request, const MqlTradeResult &result)
{
   if(!g_exec_on) return;
   if(trans.symbol != "" && trans.symbol != _Symbol) return;   // رموز أخرى لا تخصّنا

   // إشعار الصفقة: الحقيقة فيه هي الصفقة، لا retcode (وغالباً retcode = 0).
   // تذكرة الأمر تختار المعاملة، وتذكرة الصفقة تثبت أن الإشعار جديد.
   // applied لا يزيد إلا إذا تغيّرت معاملة فعلاً (صفقة غريبة أو مكرّرة لا تُحتسب).
   if(trans.type == TRADE_TRANSACTION_DEAL_ADD)
   {
      g_txn_seen++;
      const ENUM_GBE_DEAL_RESULT dr = g_exec.OnDealFill(trans.order, trans.deal, trans.price, trans.volume);
      if(dr == GBE_DEAL_APPLIED) g_txn_applied++;
      // سطر جديد: مجموعة [DEAL]. الصفقة الغريبة تُطبع أول 5 مرات فقط ثم تُعدّ بصمت.
      if(dr != GBE_DEAL_NONE)
         PrintFormat("[DEAL] order=%I64u | deal=%I64u | price=%.5f | volume=%.2f | result=%s | broker deal is the fill fact (retcode %u is not used for deals)",
                     trans.order, trans.deal, trans.price, trans.volume, DealResultName(dr), result.retcode);
      else if(g_deal_foreign < 5)
      {
         g_deal_foreign++;
         PrintFormat("[DEAL] UNMATCHED_DEAL | order=%I64u | deal=%I64u | no reservation holds this order ticket (foreign, already released, or order=0) - ignored by design, counted",
                     trans.order, trans.deal);
      }
      return;
   }
   // إشعار أمر بلا retcode ليس إجابة: لا يغيّر أي حالة.
   if(trans.type == TRADE_TRANSACTION_ORDER_ADD ||
      trans.type == TRADE_TRANSACTION_ORDER_UPDATE ||
      trans.type == TRADE_TRANSACTION_ORDER_DELETE)
   {
      g_txn_seen++;
      if(result.retcode == 0) return;
      if(g_exec.OnTradeResult(trans.order, (uint)result.retcode, result.price)) g_txn_applied++;
   }
}

void OnDeinit(const int reason)
{
   g_probe_tick.Report();
   g_probe_data.Report();
   g_probe_bar.Report();
   // سطر جديد: مجموعة [PERFORMANCE] — نفس أرقام [PROBE] بصيغة معدّل الشموع.
   PrintFormat("[PERFORMANCE] new-bar path: calls=%I64u | avg=%.3f us | max=%I64u us | %.0f bars/s | tick path: calls=%I64u avg=%.3f us | data path: calls=%I64u avg=%.3f us",
               g_probe_bar.Calls(), g_probe_bar.AvgUs(), g_probe_bar.Max(),
               (g_probe_bar.AvgUs() > 0.0) ? (1000000.0 / g_probe_bar.AvgUs()) : 0.0,
               g_probe_tick.Calls(), g_probe_tick.AvgUs(),
               g_probe_data.Calls(), g_probe_data.AvgUs());
   PrintFormat("[STATE] ATR(M5,%d)=%.2f | market state=%d | bars=%I64d | events logged=%I64d | store failures=%I64d",
               InpAtrPeriod, g_atr.Value(), (int)g_sm.State(), g_bars_done, g_store.Count(), g_store_fail);
   // سطران جديدان: مجموعتا [MARKET_STATE] و[LEVEL] (تشخيص فقط).
   PrintFormat("[MARKET_STATE] state=%s | previous=%s | since=%s | dwell=%d bars | rules=%d | note=diagnostic branch only; rules are placeholders, not a decision signal",
               MarketStateName(g_sm.State()), MarketStateName(g_sm.Previous()),
               (g_sm.Since() > 0) ? TimeToString(g_sm.Since(), TIME_DATE|TIME_MINUTES) : "n/a",
               g_sm.DwellBars(), g_sm.RuleCount());
   {
      string lv = "";
      for(int k = 0; k < GBE_NTF; k++)
      {
         if(!g_book.Enabled(k)) continue;
         lv += StringFormat("%s%s=%s", (lv == "" ? "" : " "), TfShort(k),
                            (g_book.LastTime(k) > 0) ? TimeToString(g_book.LastTime(k), TIME_DATE|TIME_MINUTES) : "n/a");
      }
      PrintFormat("[LEVEL] windows consumed (last bar per tf): %s | note=window high/low only, no projection",
                  (lv == "") ? "none" : lv);
   }
   if(g_detect)
   {
      PrintFormat("[BATTLE] attacks=%I64d | defenses=%I64d | breaks=%I64d | rejections=%I64d | active=%d | evicted=%I64d | event overflow=%I64d",
                  g_n_attack, g_n_defense, g_n_break, g_n_reject, g_battles.ActiveCount(),
                  g_battles.Evicted(), g_battles.Overflow());

      // دورة الحياة. عدّادات المتتبّع تشمل الـ warm-up؛ أحداث النهاية المسجّلة بعده فقط.
      const long cr = g_battles.Created();
      const long ex = g_battles.Expired();
      const long ev = g_battles.Evicted();
      const int  ac = g_battles.ActiveCount();
      const long dx = ex - g_w_expired;
      const long dv = ev - g_w_evicted;
      string cmp = "";
      if(g_battles.Overflow() > 0)
         cmp = "log not compared (overflow>0)";
      else
         cmp = (g_n_expired == dx && g_n_evicted == dv) ? "log MATCH" : "log MISMATCH";
      PrintFormat("[BATTLE] lifecycle: created=%I64d | expired=%I64d | evicted=%I64d | active=%d | created==expired+evicted+active: %s | after warm-up: tracker expired=%I64d evicted=%I64d | END events logged: expired=%I64d evicted=%I64d | %s",
                  cr, ex, ev, ac, (cr == ex + ev + ac) ? "OK" : "FAIL",
                  dx, dv, g_n_expired, g_n_evicted, cmp);
   }
   if(g_ctrl_on)
   {
      const ControlResult cr = g_control.Result();
      PrintFormat("[CONTROL] score=%.4f | control=%s | in window=%d | ids carried=%d (first..last %I64u..%I64u) | fed=%I64d | flips=%I64d | skipped=%d | overflow=%d",
                  cr.score, CtrlName(cr.control), cr.event_count, cr.ids_count, cr.first_id, cr.last_id,
                  g_ctrl_fed, g_ctrl_flips, g_control.Skipped(), g_control.Overflow());
      string tfs = "";
      for(int k = 0; k < GBE_CONTROL_NTF; k++)
         tfs += StringFormat("%s%s=%.4f(n=%d)", (k > 0 ? " " : ""), TfShort(k), cr.score_tf[k], cr.count_tf[k]);
      PrintFormat("[CONTROL] per-tf (diagnostic only): %s", tfs);
      ReplayControlCheck();
   }
   if(g_story_on)
   {
      const StoryResult sr = g_story.Result();
      // الأصناف الأربعة أعداد محضة: لا تفسير ولا استنتاج من أي قيمة فيها.
      PrintFormat("[STORY] opened=%I64d | ended=%I64d | active=%d | expired_unbroken=%I64d | expired_broken=%I64d | evicted_unbroken=%I64d | evicted_broken=%I64d | ambiguous_end=%I64d | orphan_end=%I64d | unmatched=%I64d | overflow=%I64d | fed=%I64d | opened==ended+active: %s | fp=%s",
                  sr.opened, sr.ended, sr.active, sr.expired_unbroken, sr.expired_broken,
                  sr.evicted_unbroken, sr.evicted_broken, sr.ambiguous_end, sr.orphan_end,
                  sr.unmatched, sr.overflow, g_story_fed,
                  (sr.opened == (long)sr.ended + (long)sr.active) ? "OK" : "FAIL",
                  GBE_Hex64(sr.fp));
      ReplayStoryCheck();
   }
   if(g_dec_on)
   {
      const DecisionResult dr = g_decision.Result();
      // المرشّح قيمة في الذاكرة وسطر في السجل فقط: لا أمر، لا حجم، لا وقف، لا هدف.
      PrintFormat("[DECISION] bars=%I64d | setups=%I64d | buy=%I64d | sell=%I64d | last=bar:%s tf:%s kind:%s price:%.3f dir:%s reason:%s | evidence=%s | fp=%s",
                  g_decision.Bars(), g_decision.Setups(), g_decision.Buys(), g_decision.Sells(),
                  (dr.bar_time != 0) ? TimeToString(dr.bar_time, TIME_DATE|TIME_MINUTES) : "-",
                  EnumToString(dr.tf), KindName(dr.kind), dr.price, DecName(dr.decision),
                  DecReasonName(dr.reason), EvidenceStr(dr), GBE_Hex64(g_decision.Fp()));
      for(int reason = 0; reason < GBE_DEC_REASONS; reason++)
         PrintFormat("[DECISION] reason_count | reason=%s count=%I64d",
                     DecReasonName(reason), g_decision.ReasonCount(reason));
      ReplayDecisionCheck();
   }
   if(g_risk_on)
   {
      const RiskResult rr = g_risk.Result();
      PrintFormat("[RISK] bars=%I64d | approved=%I64d | rejected=%I64d | last=bar:%s tf:%s kind:%s dir:%s volume=%.2f sl:%.3f tp:%.3f risk=%.2f (%.4f%%) | reason=%s | fp=%s",
                  g_risk.Bars(), g_risk.Approved(), g_risk.Rejected(),
                  (rr.bar_time != 0) ? TimeToString(rr.bar_time, TIME_DATE|TIME_MINUTES) : "-",
                  EnumToString(rr.tf), KindName(rr.kind), DecName(rr.direction),
                  rr.volume, rr.sl_price, rr.tp_price, rr.risk_money, rr.risk_pct * 100.0,
                  RiskReasonName(rr.reason), GBE_Hex64(g_risk.Fp()));
      for(int reason = 0; reason < GBE_RISK_MAX_REASONS; reason++)
         PrintFormat("[RISK] reason_count | reason=%s count=%I64d",
                     RiskReasonName(reason), g_risk.ReasonCount(reason));

      // F-01 / G4: the four buckets, with the invariant stated as a verdict on
      // the same line so a reader cannot mistake a mismatch for a rounding
      // difference. bars = approved + the four buckets, or sum_matches=NO.
      const long bucket_sum = g_risk.RefusalsGenuine() + g_risk.UpstreamSilence()
                            + g_risk.RequestInvalid()  + g_risk.EnvUnknown();
      PrintFormat("[RISK] buckets | refusals_genuine=%I64d | upstream_silence=%I64d | request_invalid=%I64d | env_unknown=%I64d | total_bars=%I64d | approved=%I64d | sum_matches=%s | double_count=%I64d",
                  g_risk.RefusalsGenuine(), g_risk.UpstreamSilence(),
                  g_risk.RequestInvalid(), g_risk.EnvUnknown(),
                  g_risk.Bars(), g_risk.Approved(),
                  (bucket_sum + g_risk.Approved() == g_risk.Bars() &&
                   g_risk.DoubleCount() == 0) ? "YES" : "NO",
                  g_risk.DoubleCount());
   }
   if(g_exec_on)
   {
      // Phase 3 / G1 / G2: the close-path verdict on one line.
      {
         const int still_open = g_exec_real ? g_gw_real.OpenCount() : g_gw_mock.OpenCount();
         PrintFormat("[EXEC] closes | opened_filled=%I64d | closed=%I64d (sl=%I64d tp=%I64d timeout=%I64d) | close_failed=%I64d | still_open=%d | no_dangling=%s | timeout_bars=%d",
                     g_exec.Filled(), g_exec.Closed(),
                     g_exec.ClosedBySl(), g_exec.ClosedByTp(), g_exec.ClosedByTimeout(),
                     g_exec.CloseFailed(), still_open,
                     (still_open == 0) ? "YES" : "NO",
                     g_xp.timeout_bars);
      }
      Transaction tx;
      tx.Reset();
      const bool has = g_exec.JournalAt(0, tx);
      PrintFormat("[EXEC] bars=%I64d | intents=%I64d | filled=%I64d (mock=%I64d demo=%I64d) | partial=%I64d | rejected=%I64d | expired=%I64d | unknown=%I64d | open=%d | last=ticket:%I64u state:%s retcode:%u reason:%s | txn: seen=%I64d applied=%I64d | fp=%s",
                  g_exec.Bars(), g_exec.Intents(), g_exec.Filled(), g_exec.FilledMock(), g_exec.FilledDemo(),
                  g_exec.Partial(), g_exec.Rejected(),
                  g_exec.Expired(), g_exec.Unknown(),
                  g_exec_real ? g_gw_real.OpenCount() : g_gw_mock.OpenCount(),
                  has ? tx.ticket : (ulong)0,
                  has ? TxnStateName(tx.state) : "NONE",
                  has ? tx.retcode : (uint)0,
                  ExecReasonName(g_exec.LastReason()), g_txn_seen, g_txn_applied, GBE_Hex64(g_exec.Fp()));
      // سطر جديد (لا يغيّر السطر السابق): محاسبة الصفقات، لتمييز الغريب والمكرّر والزائد.
      PrintFormat("[EXEC] deals: applied=%I64d | duplicate=%I64d | refused=%I64d | unmatched=%I64d | no_order=%I64d | no_ticket=%I64d | no_volume=%I64d | overfilled=%I64d | excess=%.2f",
                  g_exec.DealApplied(), g_exec.DealDuplicate(), g_exec.DealRefused(),
                  g_exec.DealUnmatched(), g_exec.DealNoOrder(), g_exec.DealNoTicket(),
                  g_exec.DealNoVolume(), g_exec.Overfilled(), g_exec.OverfillVolume());
      PrintFormat("[REGISTRY] capacity=%d | open=%d | reserved=%I64d | released=%I64d | full_refusals=%I64d | duplicate_identities=%I64d | peak=%I64d",
                  g_exec.RegistryCapacity(), g_exec.RegistryOpen(), g_exec.RegistryReserved(),
                  g_exec.RegistryReleased(), g_exec.RegistryFullRefusals(),
                  g_exec.RegistryDuplicates(), g_exec.RegistryPeak());
      for(int reason = 0; reason < GBE_EXEC_MAX_REASONS; reason++)
         PrintFormat("[EXEC] reason_count | reason=%s count=%I64d",
                     ExecReasonName(reason), g_exec.ReasonCount(reason));
   }
   if(g_exec_on && InpExecPersistState && g_init_complete)
   {
      Transaction tx;
      tx.Reset();
      const bool has = g_exec.JournalAt(0, tx);
      const long lb = g_exec.BarAbs();          // absolute bar, not Bars()-1 (session-local)
      const ulong id = has ? tx.identity : (ulong)0;

      // 4a: persist every position that is still OPEN. Closed ones are dropped
      // rather than stored with a marker, so a stale file cannot resurrect a
      // finished trade.
      ExecStateSlot slots[];
      ArrayResize(slots, 0);
      int slot_n = 0;
      if(g_exec_on)
      {
         CGBE_Gateway *gw = g_exec_real ? (CGBE_Gateway*)&g_gw_real : (CGBE_Gateway*)&g_gw_mock;
         ulong live[];
         const int ln = gw.OpenTickets(live, GBE_EXEC_STATE_SLOT_CAP);
         for(int i = 0; i < ln; i++)
         {
            int d = 0; double sl = 0.0, tp = 0.0, px = 0.0; long ob = -1;
            if(!gw.OpenPositionOf(live[i], d, sl, tp, px, ob)) continue;
            ArrayResize(slots, slot_n + 1);
            slots[slot_n].Reset();
            slots[slot_n].ticket    = live[i];
            slots[slot_n].gw_kind   = g_exec_real ? GBE_GW_REAL : GBE_GW_DRYRUN;
            slots[slot_n].direction = d;
            slots[slot_n].sl        = sl;
            slots[slot_n].tp        = tp;
            slots[slot_n].open_bar  = ob;
            slots[slot_n].state     = (int)GBE_SIM_OPEN;
            slot_n++;
         }
      }
      if(g_exec_state.Save(lb, id, g_fp_exec, slots, slot_n))
         PrintFormat("[EXEC] restart state saved | floor bar=%I64d | identity=%s | open_positions=%d | file=%s", lb, GBE_Hex64(id), slot_n, InpExecStateFile);
      else
         PrintFormat("[EXEC] restart state NOT saved (file=%s, err=%d)", InpExecStateFile, GetLastError());
   }
   ReplayRiskExecCheck();
   // سطر جديد: مجموعة [RECON] — تشغيل الاستئناف بعد إعادة التشغيل غير مدعوم (R6 تصميم فقط).
   {
      Transaction lt;
      lt.Reset();
      const bool has_j = g_exec.JournalAt(0, lt);
      PrintFormat("[RECON] store: start=%I64d now=%I64d (+%I64d this session) | exec journal=%d (cap %d) | exec bars=%I64d | last txn identity=%s | restart guard=ledger floor bar %I64d | recovery after restart: RECOVERY_NOT_SUPPORTED (R6 design only, no order or deal ids are persisted)",
                  g_store_start, g_store.Count(), g_store.Count() - g_store_start,
                  g_exec.JournalCount(), GBE_EXEC_JOURNAL_CAP, g_exec.Bars(),
                  has_j ? GBE_Hex64(lt.identity) : "none", g_exec.LedgerFloorBar());
   }
   g_store.Close();
}