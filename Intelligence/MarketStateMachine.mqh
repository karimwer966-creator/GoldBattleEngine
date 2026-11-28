#ifndef GBE_STATEMACHINE_MQH
#define GBE_STATEMACHINE_MQH

#include "../Core/Types.mqh"

struct StateRule
{
   MARKET_STATE         from;
   ENUM_GBE_EVENT_TYPE  evt;
   ENUM_GBE_SIDE        side;          // GBE_SIDE_NONE = أي جهة
   double               min_strength;
   MARKET_STATE         to;
};

// Process: O(R) حيث R عدد القواعد (ثابت وصغير، ≤ 32)، بلا تخصيص.
class CMarketStateMachine
{
private:
   StateRule    m_rules[];
   int          m_cap;
   int          m_n;
   MARKET_STATE m_state;
   MARKET_STATE m_prev;
   datetime     m_since;
   int          m_dwell;
   int          m_timeout;

   void Enter(const MARKET_STATE s, const datetime t)
   {
      m_prev = m_state; m_state = s; m_since = t; m_dwell = 0;
   }

public:
   CMarketStateMachine() : m_cap(0), m_n(0), m_state(STATE_BALANCE), m_prev(STATE_BALANCE),
                           m_since(0), m_dwell(0), m_timeout(0) {}

   bool Init(const int max_rules = 32, const int timeout_bars = 24)
   {
      if(max_rules <= 0 || timeout_bars <= 0) return false;
      if(ArrayResize(m_rules, max_rules) != max_rules) return false;
      m_cap = max_rules; m_n = 0; m_timeout = timeout_bars;
      Reset();
      return true;
   }

   void Reset() { m_state = STATE_BALANCE; m_prev = STATE_BALANCE; m_since = 0; m_dwell = 0; }

   bool AddRule(const MARKET_STATE from, const ENUM_GBE_EVENT_TYPE evt, const ENUM_GBE_SIDE side,
                const double min_strength, const MARKET_STATE to)
   {
      if(m_n >= m_cap) return false;
      m_rules[m_n].from = from; m_rules[m_n].evt = evt; m_rules[m_n].side = side;
      m_rules[m_n].min_strength = min_strength; m_rules[m_n].to = to;
      m_n++;
      return true;
   }

   // قواعد مبدئية (placeholder)
   bool LoadDefaultRules()
   {
      bool ok = true;
      ok &= AddRule(STATE_BALANCE,   GBE_EVT_ATTACK,    GBE_SIDE_NONE, 0.3, STATE_TESTING);
      ok &= AddRule(STATE_TESTING,   GBE_EVT_DEFENSE,   GBE_SIDE_NONE, 0.3, STATE_REJECTION);
      ok &= AddRule(STATE_TESTING,   GBE_EVT_BREAK,     GBE_SIDE_BUY,  0.5, STATE_BULLISH_IMBALANCE);
      ok &= AddRule(STATE_TESTING,   GBE_EVT_BREAK,     GBE_SIDE_SELL, 0.5, STATE_BEARISH_IMBALANCE);
      ok &= AddRule(STATE_TESTING,   GBE_EVT_ATTACK,    GBE_SIDE_NONE, 0.0, STATE_TESTING);          // تجديد
      ok &= AddRule(STATE_REJECTION, GBE_EVT_ATTACK,    GBE_SIDE_NONE, 0.3, STATE_TESTING);
      ok &= AddRule(STATE_REJECTION, GBE_EVT_BREAK,     GBE_SIDE_BUY,  0.5, STATE_BULLISH_IMBALANCE);
      ok &= AddRule(STATE_REJECTION, GBE_EVT_BREAK,     GBE_SIDE_SELL, 0.5, STATE_BEARISH_IMBALANCE);
      ok &= AddRule(STATE_BULLISH_IMBALANCE, GBE_EVT_ATTACK, GBE_SIDE_SELL, 0.3, STATE_RETRACEMENT);
      ok &= AddRule(STATE_BULLISH_IMBALANCE, GBE_EVT_ATTACK, GBE_SIDE_BUY,  0.0, STATE_BULLISH_IMBALANCE); // تجديد
      ok &= AddRule(STATE_BULLISH_IMBALANCE, GBE_EVT_BREAK,  GBE_SIDE_SELL, 0.5, STATE_BEARISH_IMBALANCE);
      ok &= AddRule(STATE_BEARISH_IMBALANCE, GBE_EVT_ATTACK, GBE_SIDE_BUY,  0.3, STATE_RETRACEMENT);
      ok &= AddRule(STATE_BEARISH_IMBALANCE, GBE_EVT_ATTACK, GBE_SIDE_SELL, 0.0, STATE_BEARISH_IMBALANCE); // تجديد
      ok &= AddRule(STATE_BEARISH_IMBALANCE, GBE_EVT_BREAK,  GBE_SIDE_BUY,  0.5, STATE_BULLISH_IMBALANCE);
      ok &= AddRule(STATE_RETRACEMENT, GBE_EVT_BREAK,     GBE_SIDE_BUY,  0.5, STATE_BULLISH_IMBALANCE);
      ok &= AddRule(STATE_RETRACEMENT, GBE_EVT_BREAK,     GBE_SIDE_SELL, 0.5, STATE_BEARISH_IMBALANCE);
      ok &= AddRule(STATE_RETRACEMENT, GBE_EVT_REJECTION, GBE_SIDE_NONE, 0.3, STATE_REJECTION);
      return ok;
   }

   // true فقط إذا تغيرت الحالة فعلاً. قاعدة تحافظ على نفس الحالة تجدّد عدّاد المهلة فقط.
   bool Process(const MarketEvent &e)
   {
      for(int i = 0; i < m_n; i++)
      {
         if(m_rules[i].from != m_state || m_rules[i].evt != e.type) continue;
         if(m_rules[i].side != GBE_SIDE_NONE && m_rules[i].side != e.side) continue;
         if(e.strength < m_rules[i].min_strength) continue;

         if(m_rules[i].to == m_state) { m_dwell = 0; return false; }
         Enter(m_rules[i].to, e.time);
         return true;
      }
      return false;
   }

   // استدعِها عند إغلاق كل شمعة. true إذا انتهت المهلة وعادت الحالة إلى BALANCE.
   bool OnBarClose(const datetime t = 0)
   {
      if(m_state == STATE_BALANCE) return false;
      m_dwell++;
      if(m_dwell >= m_timeout) { Enter(STATE_BALANCE, t); return true; }
      return false;
   }

   MARKET_STATE State()     const { return m_state; }
   MARKET_STATE Previous()  const { return m_prev; }
   datetime     Since()     const { return m_since; }
   int          DwellBars() const { return m_dwell; }
   int          RuleCount() const { return m_n; }
};

#endif