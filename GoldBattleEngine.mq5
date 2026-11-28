#property copyright "GoldBattleEngine"
#property version   "1.19"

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

// سعة مصفوفة أحداث الشمعة الواحدة. الحد الأقصى النظري من المتتبّع:
// 3 أحداث لكل مستوى (Attack/Defense + EVICTED + Break/Rejection) × (GBE_NTF*2) مستوى
// + حتى InpMaxBattles حدث EXPIRED. لذلك يُرفض InpMaxBattles الأكبر من (GBE_OUT_CAP - 30).
#define GBE_OUT_CAP     256
#define GBE_OUT_RESERVE (3 * GBE_NTF * 2)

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
input bool               InpDecRequireControl = false;                  // فيتو: لا مرشّح إلا بموافقة تصنيف السيطرة
input int                InpDecMinStoryEvents = 1;                      // أقل عدد أحداث في القصة (الحد الرياضي = 1)
input int                InpDecMaxCandidates  = 1;                      // 0 = كتم؛ نُبلّغ مرشّحاً واحداً لكل شمعة على الأكثر
input int                InpDecCooldownBars   = 0;                      // 0 = بلا تهدئة (لا مسافة مخترعة)
input bool               InpDecLogEveryBar    = false;                  // سطر تشخيصي لكل شمعة (سجل كبير)

CDataManager              g_data;
CRingBuffer<MarketEvent>  g_events;      // الذاكرة القصيرة (Hybrid)
CEventStore               g_store;       // السجل التاريخي (Hybrid)
CEventIdGenerator         g_ids;
CIncrementalATR           g_atr;
CMarketStateMachine       g_sm;
CLevelBook                g_book;
CBattleTracker            g_battles;
CControlAnalyzer          g_control;
CStoryEngine              g_story;
CDecisionEngine           g_decision;
ControlParams             g_cp;          // مدخلات المحلّل (تُستعمل أيضاً في فحص Replay)
CPerfProbe                g_probe_tick, g_probe_data, g_probe_bar;

BattleLevel               g_levels[GBE_NTF * 2];
MarketEvent               g_out[GBE_OUT_CAP];
ENUM_GBE_EXEC_MODE        g_mode = GBE_EXEC_DISABLED;

bool   g_warm       = false;   // تم تمرير التاريخ المحمّل على الوحدات التراكمية
bool   g_detect     = false;
bool   g_ctrl_on    = false;
bool   g_story_on   = false;
bool   g_dec_on     = false;
ulong  g_fp         = 0;       // بصمة التكوين (تحدد أي ملف أحداث نكمل)
ulong  g_fp_ctrl    = 0;       // بصمة مدخلات المحلّل (لا تدخل في ملف الأحداث)
ulong  g_fp_story   = 0;       // بصمة محرك القصة (لا تدخل في ملف الأحداث)
ulong  g_fp_dec     = 0;       // بصمة طبقة القرار (لا تدخل في ملف الأحداث)
long   g_bars_done  = 0;       // شموع M5 المعالجة بعد الـ warm-up
long   g_store_fail = 0;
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
      default:                         return "NONE";
   }
}

string KindName(const int k)
{
   if(k > 0) return "RES";
   if(k < 0) return "SUP";
   return "-";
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
   p.require_control = InpDecRequireControl;
   p.min_story_events = InpDecMinStoryEvents;
   p.max_candidates = InpDecMaxCandidates;
   p.cooldown_bars = InpDecCooldownBars;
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
   f.AddInt("require_control", InpDecRequireControl ? 1 : 0);
   f.AddInt("min_events", InpDecMinStoryEvents);
   f.AddInt("max_candidates", InpDecMaxCandidates);
   f.AddInt("cooldown", InpDecCooldownBars);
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

// كشف أحداث المعركة لشمعة M5 مغلقة. يُستدعى قبل تحديث ATR (ATR قبل الشمعة).
// مزامنة المستويات في Intelligence/LevelSync.mqh (مختبَرة في TestLevels).
int Detect(const MqlRates &r, CEventIdGenerator &ids)
{
   if(!g_detect || !g_atr.IsReady()) return 0;
   GBE_SyncLevels(g_book, g_data, r.time);
   const int nl = g_book.Collect(g_levels);
   return g_battles.OnBar(r, g_atr.Value(), g_levels, nl, ids, g_out);
}

// Warm-up: يُمرّر التاريخ المحمّل على ATR وعلى الكواشف (لتتكوّن النوافذ والمعارك).
// الأحداث الناتجة تُهمل: لا تسجيل ولا معرّفات من المولّد الحقيقي.
// المحلّل لا يُغذّى هنا عمداً: أحداث الـ warm-up ليست في EventStore،
// فتغذيتها تجعل نتيجة السيطرة غير قابلة لإعادة الإنتاج من السجل.
// عدّادات المتتبّع (created/expired/evicted) تشمل الـ warm-up، فتُؤخذ لقطة منها هنا
// لمقارنة أحداث النهاية المسجّلة بما حدث بعد الـ warm-up فقط.
void WarmUp(CMarketData *m5)
{
   MqlRates r;
   CEventIdGenerator scratch;
   const int n = m5.Count();
   for(int s = n - 1; s >= 0; s--)
   {
      if(!m5.Bar(s, r)) continue;
      Detect(r, scratch);
      g_atr.Update(r.high, r.low, r.close);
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
   if(!g_dec_on) return;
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

int OnInit()
{
   if(StringFind(_Symbol, "XAU") != 0)
   {
      Print("GoldBattleEngine: XAUUSD only. Current symbol: ", _Symbol);
      return INIT_FAILED;
   }

   g_mode = InpExecMode;
   if(g_mode == GBE_EXEC_AUTO)
   {
      Print("AUTO غير متاح بعد (TradeExecutor لم يُبنَ). تم التحويل إلى SIGNALS_ONLY.");
      g_mode = GBE_EXEC_SIGNALS_ONLY;
   }

   g_warm = false; g_detect = false; g_ctrl_on = false; g_story_on = false; g_dec_on = false;
   g_bars_done = 0; g_store_fail = 0; g_store_start = 0;
   g_n_attack = 0; g_n_defense = 0; g_n_break = 0; g_n_reject = 0;
   g_n_expired = 0; g_n_evicted = 0;
   g_w_created = 0; g_w_expired = 0; g_w_evicted = 0;
   g_ctrl_fed = 0; g_ctrl_flips = 0; g_ctrl_prev = GBE_CONTROL_CONTESTED;
   g_fp_story = 0; g_story_fed = 0; g_fp_dec = 0;

   if(!g_events.Init(512))                            return INIT_FAILED;
   if(!g_data.Init(_Symbol, InpM5Bars, InpHtfBars))   return INIT_FAILED;
   if(!g_atr.Init(InpAtrPeriod))                      return INIT_PARAMETERS_INCORRECT;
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
      if(!g_battles.Init(p, InpMaxBattles)) return INIT_PARAMETERS_INCORRECT;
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
   if(InpDecEnabled)
   {
      if(!g_story_on)
      {
         Print("GoldBattleEngine: طبقة القرار تحتاج InpStory=true (مصدرها القصة)");
         return INIT_PARAMETERS_INCORRECT;
      }
      DecisionParams dp;
      FillDecisionParams(dp);
      if(!g_decision.Init(dp))
      {
         Print("GoldBattleEngine: معاملات طبقة القرار غير صالحة. المطلوب: MinStoryEvents>=1 و MaxCandidates>=0 و CooldownBars>=0");
         return INIT_PARAMETERS_INCORRECT;
      }
      g_fp_dec = DecisionFingerprint();
      g_dec_on = true;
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
                                   fw, fk, ft, fb, fe, fm);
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

   PrintFormat("GoldBattleEngine v1.19 (phase 5) | mode=%d | %s | log=%s | profile=%s | detect=%s | config=%s",
               (int)g_mode, _Symbol, InpLogEvents ? "on" : "off", InpProfile ? "on" : "off",
               g_detect ? "on" : "off", GBE_Hex64(g_fp));
   if(g_ctrl_on)
      PrintFormat("[CONTROL] enabled | window=%d bars | ctrl config=%s | threshold=%.4f hysteresis=%.4f (placeholder, not calibrated)",
                  InpCtrlWindowBars, GBE_Hex64(g_fp_ctrl), InpCtrlThreshold, InpCtrlHysteresis);
   if(g_story_on)
      PrintFormat("[STORY] enabled | story v=%d | capacity=%d | story config=%s | end classes are counts only (no interpretation)",
                  GBE_STORY_LOGIC_VERSION, InpMaxBattles, GBE_Hex64(g_fp_story));
   if(g_dec_on)
      PrintFormat("[DECISION] enabled | decision v=%d | broken_policy=%s | unbroken_policy=%s | control=%s | min_events=%d | max_candidates=%d | cooldown=%d bars | dec config=%s",
                  GBE_DECISION_LOGIC_VERSION, DecPolicyName(InpDecBrokenPolicy), DecPolicyName(InpDecUnbrokenPolicy),
                  InpDecRequireControl ? "veto(AGREE)" : "ignored", InpDecMinStoryEvents, InpDecMaxCandidates,
                  InpDecCooldownBars, GBE_Hex64(g_fp_dec));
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
      if(w != NULL && w.IsReady()) WarmUp(w);
   }

   if(nb > 0 && g_warm)
   {
      g_probe_bar.Begin();
      CMarketData *m5 = g_data.Frame(PERIOD_M5);
      for(int s = nb - 1; s >= 0; s--)  // الأقدم أولاً (يغطي الشموع الفائتة)
      {
         MqlRates r;
         if(m5 == NULL || !m5.Bar(s, r)) continue;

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
            // Story Engine: الأنواع الستة (أفعال + حدثا النهاية). لا يغذّي المحلّل ولا يقرأ منه.
            if(g_story_on && IsStoryEvent(g_out[j].type) && g_story.OnEvent(g_out[j])) g_story_fed++;
            // Control Analyzer: Attack/Defense/Break/Rejection فقط (NEW_BAR وأحداث النهاية لا تدخل).
            // العقد: أحداث الشمعة تُغذّى قبل OnBar لنفس الشمعة.
            if(g_ctrl_on && IsControlEvent(g_out[j].type) && g_control.OnEvent(g_out[j], r.time)) g_ctrl_fed++;
         }
         if(g_ctrl_on)
         {
            g_control.OnBar(r.time);     // عدّ الشمعة + إخلاء النافذة + حساب الدرجة والتصنيف
            const ENUM_GBE_CONTROL cs = g_control.State();
            if(cs != g_ctrl_prev) { g_ctrl_flips++; g_ctrl_prev = cs; }
         }

         // Decision: بعد أحداث الشمعة وبعد OnBar للمحلّل، مرة واحدة لكل شمعة.
         // يقرأ نتيجتي Story وControl فقط، ولا يكتب في السجل ولا يسحب معرّفات.
         if(g_dec_on)
         {
            cr_dec = g_control.Result();
            g_decision.OnBar(r.time, g_story, cr_dec);
            if(InpDecLogEveryBar)
            {
               const DecisionResult dr = g_decision.Result();
               PrintFormat("[DECISION] bar=%s dir=%s reason=%s setups=%I64d",
                           TimeToString(dr.bar_time, TIME_DATE|TIME_MINUTES), DecName(dr.decision),
                           DecReasonName(dr.reason), g_decision.Setups());
            }
         }

         g_atr.Update(r.high, r.low, r.close);
         g_sm.Process(e);               // لا تُغذّى بأحداث المعركة قبل معايرة القواعد
         g_sm.OnBarClose(r.time);
         g_bars_done++;
         // المراحل التالية: Risk → Execute
      }
      g_probe_bar.End();
   }

   g_probe_tick.End();
}

void OnDeinit(const int reason)
{
   g_probe_tick.Report();
   g_probe_data.Report();
   g_probe_bar.Report();
   PrintFormat("[STATE] ATR(M5,%d)=%.2f | market state=%d | bars=%I64d | events logged=%I64d | store failures=%I64d",
               InpAtrPeriod, g_atr.Value(), (int)g_sm.State(), g_bars_done, g_store.Count(), g_store_fail);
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
      ReplayDecisionCheck();
   }
   g_store.Close();
}