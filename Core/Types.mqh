#ifndef GBE_TYPES_MQH
#define GBE_TYPES_MQH

enum ENUM_GBE_EXEC_MODE
{
   GBE_EXEC_DISABLED     = 0,   // تحليل فقط، لا إشارات
   GBE_EXEC_SIGNALS_ONLY = 1,   // إشارات BUY/SELL/WATCH بدون تنفيذ
   GBE_EXEC_AUTO         = 2    // تنفيذ آلي (غير متاح قبل المرحلة 5)
};

enum ENUM_GBE_DECISION { GBE_WATCH = 0, GBE_BUY = 1, GBE_SELL = -1 };

enum ENUM_GBE_SIDE { GBE_SIDE_NONE = 0, GBE_SIDE_BUY = 1, GBE_SIDE_SELL = -1 };

// القيم العددية مكتوبة في ملف الأحداث: أضف الجديد في النهاية فقط ولا تُعد ترتيب الموجود.
enum ENUM_GBE_EVENT_TYPE
{
   GBE_EVT_NONE = 0,
   GBE_EVT_NEW_BAR,
   GBE_EVT_ATTACK,
   GBE_EVT_DEFENSE,
   GBE_EVT_BREAK,
   GBE_EVT_REJECTION,
   GBE_EVT_STATE_CHANGE,
   GBE_EVT_BATTLE_EXPIRED,   // 7: انتهت المعركة بخمول (side=NONE, strength=0)
   GBE_EVT_BATTLE_EVICTED    // 8: طُردت معركة نشطة لامتلاء السعة (side=NONE, strength=0)
};

enum ENUM_GBE_SOURCE
{
   GBE_SRC_UNKNOWN = 0,
   GBE_SRC_MARKET_DATA,
   GBE_SRC_STRUCTURE,
   GBE_SRC_LIQUIDITY,
   GBE_SRC_VOLUME,
   GBE_SRC_BATTLE,
   GBE_SRC_TEST
};

enum MARKET_STATE
{
   STATE_BALANCE = 0,
   STATE_TESTING,
   STATE_REJECTION,
   STATE_BULLISH_IMBALANCE,
   STATE_BEARISH_IMBALANCE,
   STATE_RETRACEMENT
};

// Shared strict validation for a closed OHLC bar. A rejected bar must not
// silently leave downstream state machines running on a partial sequence.
bool GBE_ValidClosedRatesBar(const MqlRates &r)
{
   return r.time > 0 && r.open > 0.0 && r.close > 0.0 && r.low > 0.0 &&
          r.high >= r.low && r.high >= r.open && r.high >= r.close &&
          r.low <= r.open && r.low <= r.close;
}

// POD فقط (بدون string أو مصفوفات ديناميكية)،
// حتى يمكن كتابته مباشرة بـ FileWriteStruct في سجل الأحداث (Hybrid).
struct MarketEvent
{
   ulong                id;        // معرّف فريد
   datetime             time;      // وقت الحدث
   ENUM_TIMEFRAMES      tf;
   double               price;
   double               strength;
   ENUM_GBE_EVENT_TYPE  type;
   ENUM_GBE_SIDE        side;
   ENUM_GBE_SOURCE      source;    // مصدر الحدث

   void Reset()
   {
      id=0; time=0; tf=PERIOD_CURRENT; price=0.0; strength=0.0;
      type=GBE_EVT_NONE; side=GBE_SIDE_NONE; source=GBE_SRC_UNKNOWN;
   }
};

// مولّد معرّفات متسلسلة (قابل لإعادة الإنتاج في الاختبارات)
class CEventIdGenerator
{
private:
   ulong m_next;
public:
   CEventIdGenerator() : m_next(1) {}
   void  Reset(const ulong start=1) { m_next=start; }
   ulong Next() { return m_next++; }
};

#endif