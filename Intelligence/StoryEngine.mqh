//+------------------------------------------------------------------+
//| StoryEngine.mqh                                                  |
//| GoldBattleEngine - Story Engine (Stage B, phase 4)               |
//|                                                                  |
//| Reads ONLY recorded battle events (Attack/Defense/Break/         |
//| Rejection/BattleExpired/BattleEvicted). No candles, no levels,   |
//| no tracker state, no indicators: everything is recomputable from |
//| EventStore, exactly like ControlAnalyzer.                        |
//|                                                                  |
//| Story key: (timeframe, kind, price) with GBE_EPS on the price.   |
//| kind is +1 resistance / -1 support, derived from (type, side)    |
//| because MarketEvent carries no kind field:                       |
//|   Attack  and Break:     BUY -> resistance, SELL -> support      |
//|   Defense and Rejection: SELL -> resistance, BUY -> support      |
//| (same convention as the BattleTracker comment block).            |
//| The price is FROZEN at the story's first event: later events     |
//| must fall within GBE_EPS of it, and the stored price is never    |
//| updated. There is no averaging, no tolerance growth, no re-keying.|
//|                                                                  |
//| Lifecycle (logic version 1):                                     |
//|   Attack / Defense  opens a story, or increments its counters    |
//|   Break             sets broken = true (the story continues)     |
//|   Rejection         clears broken = false, does NOT end it       |
//|   BATTLE_EXPIRED    archives the story, end class by `broken`    |
//|   BATTLE_EVICTED    archives the story, end class by `broken`    |
//|                                                                  |
//| End events carry no kind (they are emitted with side = NONE,     |
//| see BattleTracker): an end is matched by (tf, price) only.       |
//|   1 match   -> archive that story                                |
//|   0 matches -> orphan_end   (its open event was never seen)      |
//|   2+ matches-> ambiguous_end (both kinds open at that price);    |
//|                NOTHING is archived and no kind is guessed        |
//| Attack/Defense are the only openers. A Break or Rejection whose  |
//| story is unknown is counted in `unmatched` and changes nothing;  |
//| that can only happen if the opening event was dropped by the     |
//| tracker's event-array overflow (see BattleTracker.EmitRaw).      |
//|                                                                  |
//| End classes (four, mutually exclusive, sum == ended):            |
//|   expired_unbroken, expired_broken, evicted_unbroken,            |
//|   evicted_broken. They are NEUTRAL COUNTS ONLY: this engine      |
//|   makes no claim about, and does not measure, why a level stopped |
//|   being touched, and it does not explain the Breaks-minus-        |
//|   Rejections difference. No interpretation is attached to them.  |
//|                                                                  |
//| Storage: a fixed array of `capacity` active stories (capacity is |
//| an input, hard ceiling GBE_STORY_MAX_ACTIVE) plus a fixed ring of |
//| the last GBE_STORY_ENDED_RING ended stories. Every loop is       |
//| bounded by those constants: no dynamic allocation on the path.   |
//|                                                                  |
//| This engine never feeds ControlAnalyzer and never decides        |
//| anything: it produces counters and a state fingerprint.          |
//+------------------------------------------------------------------+
#ifndef GBE_STORY_ENGINE_MQH
#define GBE_STORY_ENGINE_MQH
#include "../Core/Types.mqh"
#include "BattleCommon.mqh"

// Must be raised whenever the Story logic changes its results.
// 1 = open on Attack/Defense, Break/Rejection on `broken`, EXPIRED/EVICTED
//     archive with the four neutral end classes.
#define GBE_STORY_LOGIC_VERSION 1
#define GBE_STORY_MAX_ACTIVE    256   // hard ceiling for the runtime capacity
#define GBE_STORY_ENDED_RING     64   // last ended stories kept (diagnostic)

struct StoryParams
{
   int capacity;   // active stories; the EA passes the battle capacity

   void Reset() { capacity = 0; }
   bool Valid() const { return capacity >= 1 && capacity <= GBE_STORY_MAX_ACTIVE; }
};

struct StoryBattle
{
   ENUM_TIMEFRAMES tf;
   int             kind;        // GBE_LEVEL_RESISTANCE / GBE_LEVEL_SUPPORT
   double          price;       // frozen at the first event
   datetime        first_time;
   datetime        last_time;
   ulong           first_id;    // id of the opening event (evidence for later layers)
   ulong           last_id;     // id of the most recent event of this story
   int             events;
   int             attacks;
   int             defenses;
   int             breaks;
   int             rejections;
   bool            broken;
   bool            active;

   void Reset()
   {
      tf = PERIOD_CURRENT; kind = 0; price = 0.0;
      first_time = 0; last_time = 0;
      first_id = 0; last_id = 0;
      events = 0; attacks = 0; defenses = 0; breaks = 0; rejections = 0;
      broken = false; active = false;
   }
};

struct StoryEnd
{
   ENUM_TIMEFRAMES tf;
   int             kind;
   double          price;
   datetime        time;
   ulong           first_id;
   ulong           last_id;
   bool            broken;
   bool            evicted;

   void Reset()
   {
      tf = PERIOD_CURRENT; kind = 0; price = 0.0; time = 0;
      first_id = 0; last_id = 0;
      broken = false; evicted = false;
   }
};

struct StoryResult
{
   long  opened;
   long  ended;
   int   active;
   long  expired_unbroken;
   long  expired_broken;
   long  evicted_unbroken;
   long  evicted_broken;
   long  ambiguous_end;
   long  orphan_end;
   long  unmatched;
   long  overflow;      // opens rejected because the active array was full
   ulong fp;            // rolling state fingerprint of the decisions

   void Reset()
   {
      opened = 0; ended = 0; active = 0;
      expired_unbroken = 0; expired_broken = 0;
      evicted_unbroken = 0; evicted_broken = 0;
      ambiguous_end = 0; orphan_end = 0; unmatched = 0; overflow = 0;
      fp = 0;
   }
};

class CStoryEngine
{
private:
   StoryParams m_p;
   StoryBattle m_a[GBE_STORY_MAX_ACTIVE];
   StoryEnd    m_ring[GBE_STORY_ENDED_RING];
   int         m_ring_head;
   int         m_ring_count;
   int         m_active;
   long        m_opened;
   long        m_ended;
   long        m_eu;
   long        m_eb;
   long        m_vu;
   long        m_vb;
   long        m_ambiguous;
   long        m_orphan;
   long        m_unmatched;
   long        m_overflow;
   ulong       m_fp;

   int TfIndex(const ENUM_TIMEFRAMES tf) const
   {
      switch(tf)
      {
         case PERIOD_D1:  return 0;
         case PERIOD_H4:  return 1;
         case PERIOD_H1:  return 2;
         case PERIOD_M15: return 3;
         case PERIOD_M5:  return 4;
         default:         return -1;
      }
   }

   // kind from (type, side); 0 when it cannot be derived (should not happen)
   int DeriveKind(const ENUM_GBE_EVENT_TYPE type, const ENUM_GBE_SIDE side) const
   {
      if(side != GBE_SIDE_BUY && side != GBE_SIDE_SELL) return 0;
      const bool up = (side == GBE_SIDE_BUY);
      const bool actor_buys = (type == GBE_EVT_ATTACK || type == GBE_EVT_BREAK);
      if(actor_buys) return up ? GBE_LEVEL_RESISTANCE : GBE_LEVEL_SUPPORT;
      return up ? GBE_LEVEL_SUPPORT : GBE_LEVEL_RESISTANCE;
   }

   int FindKind(const ENUM_TIMEFRAMES tf, const int kind, const double price) const
   {
      for(int i = 0; i < m_p.capacity; i++)
      {
         if(!m_a[i].active) continue;
         if(m_a[i].tf != tf || m_a[i].kind != kind) continue;
         if(MathAbs(m_a[i].price - price) < GBE_EPS) return i;
      }
      return -1;
   }

   int FreeSlot() const
   {
      for(int i = 0; i < m_p.capacity; i++)
         if(!m_a[i].active) return i;
      return -1;
   }

   // FNV-1a 64 mixing, same prime as CFingerprint (no dependency on it)
   void MixU(const ulong v)
   {
      m_fp ^= v;
      m_fp *= (ulong)1099511628211;
   }

   void MixEvent(const int type_code, const int tfi, const int kind)
   {
      MixU((ulong)(uint)type_code);
      MixU((ulong)(uint)tfi);
      MixU((ulong)(uint)(kind + 2));
      MixU((ulong)m_opened);
      MixU((ulong)m_ended);
      MixU((ulong)(uint)m_active);
      MixU((ulong)m_ambiguous);
      MixU((ulong)m_orphan);
      MixU((ulong)m_unmatched);
   }

   void ResetHash()
   {
      // FNV-1a 64 offset basis
      m_fp = (((ulong)0xCBF29CE4) << 32) | (ulong)0x84222325;
      MixU((ulong)(uint)GBE_STORY_LOGIC_VERSION);
      MixU((ulong)(uint)m_p.capacity);
   }

   void PushRing(const StoryBattle &b, const datetime t, const bool evicted)
   {
      if(m_ring_count < GBE_STORY_ENDED_RING)
      {
         const int idx = (m_ring_head + m_ring_count) % GBE_STORY_ENDED_RING;
         m_ring[idx].tf = b.tf;
         m_ring[idx].kind = b.kind;
         m_ring[idx].price = b.price;
         m_ring[idx].time = t;
         m_ring[idx].first_id = b.first_id;
         m_ring[idx].last_id = b.last_id;
         m_ring[idx].broken = b.broken;
         m_ring[idx].evicted = evicted;
         m_ring_count++;
      }
      else
      {
         m_ring[m_ring_head].tf = b.tf;
         m_ring[m_ring_head].kind = b.kind;
         m_ring[m_ring_head].price = b.price;
         m_ring[m_ring_head].time = t;
         m_ring[m_ring_head].first_id = b.first_id;
         m_ring[m_ring_head].last_id = b.last_id;
         m_ring[m_ring_head].broken = b.broken;
         m_ring[m_ring_head].evicted = evicted;
         m_ring_head = (m_ring_head + 1) % GBE_STORY_ENDED_RING;
      }
   }

   void Archive(const int slot, const int tfi, const datetime t, const bool evicted)
   {
      StoryBattle b;
      b = m_a[slot];                     // copy before the slot is cleared
      m_a[slot].Reset();
      m_active--;
      m_ended++;
      if(evicted) { if(b.broken) m_vb++; else m_vu++; }
      else        { if(b.broken) m_eb++; else m_eu++; }
      PushRing(b, t, evicted);
      MixEvent((int)(evicted ? GBE_EVT_BATTLE_EVICTED : GBE_EVT_BATTLE_EXPIRED), tfi, b.kind);
      MixU(b.broken ? (ulong)1 : (ulong)0);   // no bool -> integer cast
   }

   void HandleEnd(const MarketEvent &e, const int tfi)
   {
      const bool evicted = (e.type == GBE_EVT_BATTLE_EVICTED);
      int first = -1;
      int matches = 0;
      for(int i = 0; i < m_p.capacity; i++)
      {
         if(!m_a[i].active) continue;
         if(m_a[i].tf != e.tf) continue;
         if(MathAbs(m_a[i].price - e.price) >= GBE_EPS) continue;
         matches++;
         if(first < 0) first = i;
      }
      if(matches == 0)
      {
         m_orphan++;
         MixEvent((int)e.type, tfi, 0);
         return;
      }
      if(matches > 1)
      {
         // Both kinds are open at this price. The event cannot be attributed,
         // so nothing is archived and no kind is guessed.
         m_ambiguous++;
         MixEvent((int)e.type, tfi, 1);   // marker: ambiguous
         return;
      }
      Archive(first, tfi, e.time, evicted);
   }

public:
   CStoryEngine() { m_p.Reset(); Reset(); }

   bool Init(const StoryParams &p)
   {
      if(!p.Valid()) return false;
      m_p = p;
      Reset();
      return true;
   }

   void Reset()
   {
      for(int i = 0; i < GBE_STORY_MAX_ACTIVE; i++) m_a[i].Reset();
      for(int i = 0; i < GBE_STORY_ENDED_RING; i++) m_ring[i].Reset();
      m_ring_head = 0;
      m_ring_count = 0;
      m_active = 0;
      m_opened = 0; m_ended = 0;
      m_eu = 0; m_eb = 0; m_vu = 0; m_vb = 0;
      m_ambiguous = 0; m_orphan = 0; m_unmatched = 0; m_overflow = 0;
      ResetHash();
   }

   int Capacity() const { return m_p.capacity; }

   // Feed one event. Returns true when the event is a Story event and was
   // handled (including ends that were counted as orphan/ambiguous).
   // NEW_BAR, STATE_CHANGE and anything else return false and change nothing.
   bool OnEvent(const MarketEvent &e)
   {
      if(m_p.capacity < 1) return false;
      const bool is_end = (e.type == GBE_EVT_BATTLE_EXPIRED || e.type == GBE_EVT_BATTLE_EVICTED);
      const bool is_act = (e.type == GBE_EVT_ATTACK || e.type == GBE_EVT_DEFENSE ||
                           e.type == GBE_EVT_BREAK  || e.type == GBE_EVT_REJECTION);
      if(!is_end && !is_act) return false;

      const int tfi = TfIndex(e.tf);
      if(tfi < 0) return false;

      if(is_end)
      {
         HandleEnd(e, tfi);
         return true;
      }

      const int kind = DeriveKind(e.type, e.side);
      if(kind == 0) return false;

      int slot = FindKind(e.tf, kind, e.price);
      if(slot < 0)
      {
         if(e.type == GBE_EVT_BREAK || e.type == GBE_EVT_REJECTION)
         {
            m_unmatched++;
            MixEvent((int)e.type, tfi, 0);
            return true;
         }
         slot = FreeSlot();
         if(slot < 0)
         {
            m_overflow++;
            MixEvent((int)e.type, tfi, 0);
            return true;
         }
         m_a[slot].Reset();
         m_a[slot].tf = e.tf;
         m_a[slot].kind = kind;
         m_a[slot].price = e.price;      // frozen here, never updated
         m_a[slot].first_time = e.time;
         m_a[slot].last_time = e.time;
         m_a[slot].first_id = e.id;
         m_a[slot].last_id = e.id;
         m_a[slot].active = true;
         m_active++;
         m_opened++;
      }

      m_a[slot].events++;
      m_a[slot].last_time = e.time;
      m_a[slot].last_id = e.id;
      switch(e.type)
      {
         case GBE_EVT_ATTACK:
            m_a[slot].attacks++;
            break;
         case GBE_EVT_DEFENSE:
            m_a[slot].defenses++;
            break;
         case GBE_EVT_BREAK:
            m_a[slot].breaks++;
            m_a[slot].broken = true;
            break;
         case GBE_EVT_REJECTION:
            m_a[slot].rejections++;
            m_a[slot].broken = false;     // clears the break, the story goes on
            break;
         default:
            break;
      }
      MixEvent((int)e.type, tfi, kind);
      return true;
   }

   StoryResult Result() const
   {
      StoryResult r;
      r.Reset();
      r.opened = m_opened;
      r.ended = m_ended;
      r.active = m_active;
      r.expired_unbroken = m_eu;
      r.expired_broken = m_eb;
      r.evicted_unbroken = m_vu;
      r.evicted_broken = m_vb;
      r.ambiguous_end = m_ambiguous;
      r.orphan_end = m_orphan;
      r.unmatched = m_unmatched;
      r.overflow = m_overflow;
      r.fp = m_fp;
      return r;
   }

   ulong Fp() const { return m_fp; }
   long  Opened() const { return m_opened; }
   long  Ended() const { return m_ended; }
   int   ActiveCount() const { return m_active; }
   int   RingCount() const { return m_ring_count; }

   // Active story by slot (tests / diagnostics). Order is slot order.
   bool At(const int slot, StoryBattle &b) const
   {
      if(slot < 0 || slot >= m_p.capacity || !m_a[slot].active) return false;
      b = m_a[slot];
      return true;
   }

   // The i-th ended story in the ring, oldest first (0 .. RingCount()-1).
   bool EndAt(const int i, StoryEnd &r) const
   {
      if(i < 0 || i >= m_ring_count) return false;
      r = m_ring[(m_ring_head + i) % GBE_STORY_ENDED_RING];
      return true;
   }
};

#endif
