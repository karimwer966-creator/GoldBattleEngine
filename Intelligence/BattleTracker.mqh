#ifndef GBE_BATTLETRACKER_MQH
#define GBE_BATTLETRACKER_MQH

#include "BattleCommon.mqh"
#include "BattleDetectors.mqh"

struct Battle
{
   ulong           id;
   ENUM_TIMEFRAMES tf;
   int             kind;
   double          price;          // مجمّد عند الإنشاء
   datetime        start;
   datetime        last_time;
   int             attacks;
   int             defenses;
   int             closes_beyond;  // إغلاقات متتالية خلف المستوى
   int             failed_breaks;
   int             idle;
   bool            broken;
   bool            touched;
   bool            active;

   void Reset()
   {
      id = 0; tf = PERIOD_CURRENT; kind = 0; price = 0.0; start = 0; last_time = 0;
      attacks = 0; defenses = 0; closes_beyond = 0; failed_breaks = 0; idle = 0;
      broken = false; touched = false; active = false;
   }
};

// الأحداث الصادرة (source = GBE_SRC_BATTLE، time = شمعة M5، tf/price = المستوى):
//   ATTACK    side = المهاجم        (مقاومة: BUY | دعم: SELL)
//   DEFENSE   side = المدافع        (مقاومة: SELL | دعم: BUY)
//   BREAK     side = الكاسر         (مقاومة: BUY | دعم: SELL)
//   REJECTION side = المدافع        (مقاومة: SELL | دعم: BUY)  أول إغلاق داخلي بعد كسر. القوة = |close-price|/ATR
//   BATTLE_EXPIRED  side = NONE, strength = 0 : انتهت المعركة بعد expire_bars شمعة خمول
//                   (تصدر في نهاية معالجة الشمعة، بعد أحداث المستويات)
//   BATTLE_EVICTED  side = NONE, strength = 0 : طُردت معركة نشطة لامتلاء السعة
//                   (تصدر داخل Acquire، قبل حدث المعركة الجديدة)
//   حدثا النهاية لا يحملان kind (دعم/مقاومة): يُشتق من أحداث المعركة السابقة بالمفتاح (tf, price).
//
// ثابت الاتساق: Created() == Expired() + Evicted() + ActiveCount().
// العدّادات تُحسب عند تغيّر الحالة بغض النظر عن امتلاء out[]؛
// فإن كان Overflow() > 0 فقد يقلّ عدد أحداث النهاية الصادرة عن Expired()+Evicted().
class CBattleTracker
{
private:
   BattleParams     m_p;
   CAttackDetector  m_att;
   CDefenseDetector m_def;
   Battle           m_b[];
   int              m_cap;
   ulong            m_next;
   long             m_evicted;
   long             m_expired;
   long             m_overflow;
   bool             m_exact_tf_atr;   // CB-05: normalise each level by its OWN timeframe's ATR
   double           m_atr_tf[GBE_NTF]; // CB-05: ATR per timeframe, pushed by the caller
   bool             m_atr_on[GBE_NTF]; // CB-05: true when m_atr_tf[k] is usable

   int Find(const BattleLevel &lv) const
   {
      for(int i = 0; i < m_cap; i++)
         if(m_b[i].active && m_b[i].tf == lv.tf && m_b[i].kind == lv.kind
            && MathAbs(m_b[i].price - lv.price) < GBE_EPS)
            return i;
      return -1;
   }

   bool EmitRaw(MarketEvent &out[], int &n, CEventIdGenerator &ids, const datetime time,
                const ENUM_TIMEFRAMES tf, const double price,
                const ENUM_GBE_EVENT_TYPE type, const ENUM_GBE_SIDE side, const double strength)
   {
      if(n >= ArraySize(out)) { m_overflow++; return false; }
      out[n].Reset();
      out[n].id       = ids.Next();
      out[n].time     = time;
      out[n].tf       = tf;
      out[n].price    = price;
      out[n].strength = strength;
      out[n].type     = type;
      out[n].side     = side;
      out[n].source   = GBE_SRC_BATTLE;
      n++;
      return true;
   }

   bool Emit(MarketEvent &out[], int &n, CEventIdGenerator &ids, const MqlRates &c,
             const BattleLevel &lv, const ENUM_GBE_EVENT_TYPE type,
             const ENUM_GBE_SIDE side, const double strength)
   {
      return EmitRaw(out, n, ids, c.time, lv.tf, lv.price, type, side, strength);
   }

   // يحجز خانة لمعركة جديدة. عند الامتلاء تُطرد الأكثر خمولاً ويصدر حدث EVICTED (قبل التصفير).
   int Acquire(const BattleLevel &lv, const MqlRates &c,
               MarketEvent &out[], int &n, CEventIdGenerator &ids)
   {
      int slot = 0, worst = -1;
      for(int i = 0; i < m_cap; i++)
      {
         if(!m_b[i].active) { slot = i; worst = -2; break; }
         if(m_b[i].idle > worst) { worst = m_b[i].idle; slot = i; }
      }
      if(worst != -2)                              // طُردت معركة نشطة
      {
         m_evicted++;
         EmitRaw(out, n, ids, c.time, m_b[slot].tf, m_b[slot].price,
                 GBE_EVT_BATTLE_EVICTED, GBE_SIDE_NONE, 0.0);
      }
      m_b[slot].Reset();
      m_b[slot].id = m_next++;
      m_b[slot].tf = lv.tf; m_b[slot].kind = lv.kind; m_b[slot].price = lv.price;
      m_b[slot].start = c.time; m_b[slot].last_time = c.time;
      m_b[slot].active = true;
      return slot;
   }

public:
   CBattleTracker() : m_cap(0), m_next(1), m_evicted(0), m_expired(0), m_overflow(0), m_exact_tf_atr(false)
   { m_p.Reset(); ClearAtr(); }

   bool Init(const BattleParams &p, const int capacity)
   {
      if(!p.Valid() || capacity <= 0) return false;
      if(!m_att.Init(p.attack_k) || !m_def.Init(p.tail_ratio)) return false;
      m_p = p;
      m_cap = capacity;
      if(ArrayResize(m_b, capacity) != capacity) { m_cap = 0; return false; }
      Reset();
      return true;
   }

   // CB-05: exact_tf_atr=false is the v1.20 behaviour (one M5 ATR for every
   // level). The two-argument overload above keeps every existing caller
   // byte-identical and leaves the flag at its default.
   //
   // Declared AFTER the overload it calls on purpose: the body below resolves
   // Init(p, capacity), so that overload must already be declared when this one
   // is parsed. (This codebase already relies on forward member use elsewhere,
   // e.g. CControlAnalyzer::Init -> Reset, but not on forward overload
   // resolution, which is a different question.)
   bool Init(const BattleParams &p, const int capacity, const bool exact_tf_atr)
   {
      const bool ok = Init(p, capacity);
      // Configuration follows a SUCCESSFUL init only: a rejected configuration
      // must not leave a half-configured tracker behind, and a re-init must not
      // inherit ATRs from the previous one.
      m_exact_tf_atr = ok ? exact_tf_atr : false;
      ClearAtr();
      return ok;
   }

   void Reset()
   {
      for(int i = 0; i < m_cap; i++) m_b[i].Reset();
      m_next = 1; m_evicted = 0; m_expired = 0; m_overflow = 0;
      // m_exact_tf_atr is configuration, not state: Reset() must not undo Init().
   }

   int  Capacity() const { return m_cap; }
   long Evicted()  const { return m_evicted; }
   long Expired()  const { return m_expired; }
   long Created()  const { return (long)(m_next - 1); }
   long Overflow() const { return m_overflow; }

   int ActiveCount() const
   {
      int c = 0;
      for(int i = 0; i < m_cap; i++) if(m_b[i].active) c++;
      return c;
   }

   bool At(const int slot, Battle &b) const
   {
      if(slot < 0 || slot >= m_cap || !m_b[slot].active) return false;
      b = m_b[slot];
      return true;
   }

   // شمعة M5 مغلقة. levels مرتّبة من الأكبر للأصغر. يعيد عدد الأحداث في out.
   // لا تخصيص ذاكرة هنا: كل المصفوفات ثابتة السعة.
   // سعة out القصوى المطلوبة: 3 أحداث لكل مستوى (Attack/Defense + EVICTED + Break/Rejection) + السعة (EXPIRED).
   // Timeframe-aware overload. When Init(..., exact_tf_atr=true) was used, each
   // level is normalised by the ATR of ITS OWN timeframe; otherwise every level
   // uses the single M5 ATR, exactly as in v1.20.
   //
   // The table is a MEMBER filled by SetAtr(k, v), never a pointer argument:
   // MQL5 does not accept a pointer to a struct, and this class is the owner of
   // the data anyway (the EA pushes its per-timeframe ATRs in, the same way it
   // already pushes g_levels).
   //
   // The detectors use the ATR TWICE: as the threshold (attack_k * ATR) and as
   // the divisor that turns a range into a strength. Substituting a level's own
   // ATR therefore changes WHICH events fire, not only how they are scored: a
   // higher-timeframe ATR raises that level's threshold and can suppress an
   // event, a lower one can create one. That is the intended correction (a D1
   // level must be judged against D1 volatility, not M5), and it is also why
   // enabling it must change the config fingerprint.
   //
   // A coarse gate still requires a usable M5 ATR, so a completely dead feed
   // produces nothing either way; per level, a timeframe whose ATR is unknown or
   // not ready falls back to the M5 ATR rather than dividing by zero.
   void SetAtr(const int k, const double v)
   {
      if(k < 0 || k >= GBE_NTF) return;
      m_atr_tf[k]   = v;
      m_atr_on[k]   = (v > 0.0);
   }
   void ClearAtr() { for(int k = 0; k < GBE_NTF; k++) { m_atr_tf[k] = 0.0; m_atr_on[k] = false; } }
   bool AtrReady(const int k) const { return k >= 0 && k < GBE_NTF && m_atr_on[k]; }

   int OnBar(const MqlRates &c, const double atr, const BattleLevel &lv[], const int nlv,
             CEventIdGenerator &ids, MarketEvent &out[])
   {
      int n = 0;
      if(m_cap == 0 || atr <= 0.0) return 0;
      for(int i = 0; i < m_cap; i++) m_b[i].touched = false;

      for(int i = 0; i < nlv; i++)
      {
         double st = 0.0;
         ENUM_GBE_SIDE sd = GBE_SIDE_NONE;
         int bi = Find(lv[i]);
         // Normalise this level by its OWN timeframe's ATR when the tracker was
         // told to (and that timeframe's ATR is known); otherwise use the M5 ATR.
         const int lvi = m_exact_tf_atr ? GBE_TfIndex(lv[i].tf) : -1;
         const double atr_lv = (lvi >= 0 && m_atr_on[lvi]) ? m_atr_tf[lvi] : atr;
         const bool beyond = (lv[i].kind > 0) ? (c.close > lv[i].price) : (c.close < lv[i].price);
         const bool continuation = (bi >= 0 && m_b[bi].broken && beyond);   // بعد الكسر: ليس Attack جديداً

         if(!continuation && m_att.Detect(c, atr_lv, lv[i], st, sd))
         {
            if(bi < 0) bi = Acquire(lv[i], c, out, n, ids);
            m_b[bi].attacks++;
            m_b[bi].touched = true;
            m_b[bi].last_time = c.time;
            Emit(out, n, ids, c, lv[i], GBE_EVT_ATTACK, sd, st);
         }
         else if(m_def.Detect(c, atr_lv, lv[i], st, sd))
         {
            if(bi < 0) bi = Acquire(lv[i], c, out, n, ids);
            m_b[bi].defenses++;
            m_b[bi].touched = true;
            m_b[bi].last_time = c.time;
            Emit(out, n, ids, c, lv[i], GBE_EVT_DEFENSE, sd, st);
         }

         if(bi < 0) continue;

         if(beyond)
         {
            m_b[bi].closes_beyond++;
            m_b[bi].touched = true;
            m_b[bi].last_time = c.time;
         }
         else
         {
            if(m_b[bi].broken)
            {
               // كسر فاشل: أول إغلاق داخلي بعد الكسر
               m_b[bi].broken = false;
               m_b[bi].failed_breaks++;
               Emit(out, n, ids, c, lv[i], GBE_EVT_REJECTION,
                    (lv[i].kind > 0) ? GBE_SIDE_SELL : GBE_SIDE_BUY,
                    MathAbs(c.close - lv[i].price) / atr_lv);
            }
            m_b[bi].closes_beyond = 0;
         }

         if(!m_b[bi].broken && m_b[bi].closes_beyond >= m_p.break_closes)
         {
            m_b[bi].broken = true;
            Emit(out, n, ids, c, lv[i], GBE_EVT_BREAK,
                 (lv[i].kind > 0) ? GBE_SIDE_BUY : GBE_SIDE_SELL,
                 MathAbs(c.close - lv[i].price) / atr_lv);
         }
      }

      // الشيخوخة: المعارك التي لم تُلمس في هذه الشمعة. الانتهاء يصدر حدثاً.
      for(int i = 0; i < m_cap; i++)
      {
         if(!m_b[i].active) continue;
         if(m_b[i].touched) { m_b[i].idle = 0; continue; }
         m_b[i].idle++;
         if(m_b[i].idle >= m_p.expire_bars)
         {
            m_b[i].active = false;
            m_expired++;
            EmitRaw(out, n, ids, c.time, m_b[i].tf, m_b[i].price,
                    GBE_EVT_BATTLE_EXPIRED, GBE_SIDE_NONE, 0.0);
         }
      }
      return n;
   }
};

#endif