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
   CBattleTracker() : m_cap(0), m_next(1), m_evicted(0), m_expired(0), m_overflow(0) { m_p.Reset(); }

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

   void Reset()
   {
      for(int i = 0; i < m_cap; i++) m_b[i].Reset();
      m_next = 1; m_evicted = 0; m_expired = 0; m_overflow = 0;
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
   int OnBar(const MqlRates &c, const double atr, const BattleLevel &lv[], const int nlv,
             CEventIdGenerator &ids, MarketEvent &out[])
   {
      return OnBar(c, atr, NULL, lv, nlv, ids, out);
   }

   // Timeframe-aware overload. atrs supplies the ATR of the timeframe a level
   // belongs to; pass NULL (or an all-disabled set) to keep the single-ATR
   // behaviour of the previous overload exactly (audit CB-05).
   //
   // The detectors use the ATR TWICE: as the threshold (attack_k * ATR) and as
   // the divisor that turns a range into a strength. Substituting a level's own
   // ATR therefore changes WHICH events fire, not only how they are scored: a
   // higher-timeframe ATR raises that level's threshold and can suppress an
   // event, a lower one can create one. That is the intended correction (a D1
   // level must be judged against D1 volatility, not M5), and it is also why
   // enabling it must change the config fingerprint.
   //
   // The coarse gate below still requires a usable M5 ATR, so a completely dead
   // feed produces nothing either way; per-level, a level whose own ATR is
   // unknown (slot disabled) falls back to the M5 ATR rather than dividing by
   // zero or inventing a value.
   int OnBar(const MqlRates &c, const double atr, const BattleAtrSet *atrs,
             const BattleLevel &lv[], const int nlv,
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
         // Normalise this level by its OWN timeframe's ATR when one was supplied.
         const int lvi = BattleAtrSet::Index(lv[i].tf);
         const double atr_lv = (atrs != NULL && lvi >= 0 && atrs.enabled[lvi]) ? atrs.atr[lvi] : atr;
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