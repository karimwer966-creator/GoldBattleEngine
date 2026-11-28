#property script_show_inputs
#include "../Core/Types.mqh"
#include "../Intelligence/BattleCommon.mqh"
#include "../Intelligence/StoryEngine.mqh"
#include "TestFramework.mqh"

// Numbers below are test data. They verify the Story logic only and are not
// trading thresholds of any kind.

const datetime TS0 = D'2025.01.06 00:00';
ulong g_ev_id = 1;

MarketEvent MkStoryEvent(const ENUM_GBE_EVENT_TYPE type, const ENUM_TIMEFRAMES tf,
                         const ENUM_GBE_SIDE side, const double price, const datetime t)
{
   MarketEvent e;
   e.Reset();
   e.id = g_ev_id++;
   e.time = t;
   e.tf = tf;
   e.price = price;
   e.type = type;
   e.side = side;
   e.strength = (side == GBE_SIDE_NONE) ? 0.0 : 1.0;
   e.source = GBE_SRC_BATTLE;
   return e;
}

// Battle events as the tracker emits them for a resistance level.
MarketEvent AtkRes(const datetime t, const ENUM_TIMEFRAMES tf = PERIOD_H1, const double price = 100.0)
{ return MkStoryEvent(GBE_EVT_ATTACK,  tf, GBE_SIDE_BUY,  price, t); }
MarketEvent DefRes(const datetime t, const ENUM_TIMEFRAMES tf = PERIOD_H1, const double price = 100.0)
{ return MkStoryEvent(GBE_EVT_DEFENSE, tf, GBE_SIDE_SELL, price, t); }
MarketEvent BrkRes(const datetime t, const ENUM_TIMEFRAMES tf = PERIOD_H1, const double price = 100.0)
{ return MkStoryEvent(GBE_EVT_BREAK,   tf, GBE_SIDE_BUY,  price, t); }
MarketEvent RejRes(const datetime t, const ENUM_TIMEFRAMES tf = PERIOD_H1, const double price = 100.0)
{ return MkStoryEvent(GBE_EVT_REJECTION, tf, GBE_SIDE_SELL, price, t); }
MarketEvent ExpRes(const datetime t, const ENUM_TIMEFRAMES tf = PERIOD_H1, const double price = 100.0)
{ return MkStoryEvent(GBE_EVT_BATTLE_EXPIRED, tf, GBE_SIDE_NONE, price, t); }
MarketEvent EviRes(const datetime t, const ENUM_TIMEFRAMES tf = PERIOD_H1, const double price = 100.0)
{ return MkStoryEvent(GBE_EVT_BATTLE_EVICTED, tf, GBE_SIDE_NONE, price, t); }

// Classes cannot be returned by value: init the engine the caller owns.
bool MkStory(CStoryEngine &s, const int cap)
{
   StoryParams p;
   p.capacity = cap;
   return s.Init(p);
}

// ---------------- 1. params, open, increment ----------------
void TestStoryParamsAndOpen()
{
   Print("-- Story: params, open on Attack/Defense, increment");

   CStoryEngine s;
   StoryParams p;
   p.Reset();
   CHECK(!s.Init(p));                                   // capacity 0
   p.capacity = -1;
   CHECK(!s.Init(p));
   p.capacity = GBE_STORY_MAX_ACTIVE + 1;
   CHECK(!s.Init(p));                                   // above the hard ceiling
   p.capacity = GBE_STORY_MAX_ACTIVE;
   CHECK(s.Init(p));
   p.capacity = 8;
   CHECK(s.Init(p));
   CHECK(s.Capacity() == 8);

   StoryResult r = s.Result();
   CHECK(r.opened == 0 && r.ended == 0 && r.active == 0);

   MarketEvent e = AtkRes(TS0 + 300);
   CHECK(s.OnEvent(e));
   r = s.Result();
   CHECK(r.opened == 1);
   CHECK(r.active == 1);
   CHECK(r.ended == 0);
   CHECK(s.RingCount() == 0);

   StoryBattle b;
   b.Reset();
   CHECK(s.At(0, b));
   CHECK(b.tf == PERIOD_H1);
   CHECK(b.kind == GBE_LEVEL_RESISTANCE);
   CHECK_NEAR(b.price, 100.0, 1e-12);
   CHECK(b.first_time == TS0 + 300);
   CHECK(b.last_time == TS0 + 300);
   CHECK(b.events == 1 && b.attacks == 1 && b.defenses == 0);
   CHECK(b.breaks == 0 && b.rejections == 0);
   CHECK(b.first_id > 0 && b.first_id == b.last_id);     // one event: both point at it
   CHECK(!b.broken && b.active);

   // same key: increments, no new story
   e = AtkRes(TS0 + 600);
   CHECK(s.OnEvent(e));
   e = DefRes(TS0 + 900);
   CHECK(s.OnEvent(e));
   r = s.Result();
   CHECK(r.opened == 1 && r.active == 1 && r.ended == 0);
   b.Reset();
   CHECK(s.At(0, b));
   CHECK(b.events == 3 && b.attacks == 2 && b.defenses == 1);
   CHECK(b.first_time == TS0 + 300);                    // frozen
   CHECK(b.last_time == TS0 + 900);
   CHECK(b.first_id > 0 && b.last_id > b.first_id);      // ids advance with the story

   // different timeframe, same price and kind: its own story
   e = AtkRes(TS0 + 1200, PERIOD_M15);
   CHECK(s.OnEvent(e));
   r = s.Result();
   CHECK(r.opened == 2 && r.active == 2);

   // events that are not Story events change nothing
   e = MkStoryEvent(GBE_EVT_NEW_BAR, PERIOD_M5, GBE_SIDE_NONE, 100.0, TS0 + 1500);
   CHECK(!s.OnEvent(e));
   e = MkStoryEvent(GBE_EVT_STATE_CHANGE, PERIOD_M5, GBE_SIDE_NONE, 100.0, TS0 + 1500);
   CHECK(!s.OnEvent(e));
   e = MkStoryEvent(GBE_EVT_NONE, PERIOD_M5, GBE_SIDE_BUY, 100.0, TS0 + 1500);
   CHECK(!s.OnEvent(e));
   r = s.Result();
   CHECK(r.opened == 2 && r.active == 2 && r.ended == 0);
   CHECK(r.orphan_end == 0 && r.ambiguous_end == 0 && r.unmatched == 0 && r.overflow == 0);
}

// ---------------- 2. break sets, rejection clears, neither ends ----------------
void TestStoryBreakRejection()
{
   Print("-- Story: Break sets broken, Rejection clears it without ending");

   CStoryEngine s;
   CHECK(MkStory(s, 4));
   MarketEvent e;
   StoryBattle b;
   StoryResult r;

   e = AtkRes(TS0 + 300);
   CHECK(s.OnEvent(e));
   b.Reset();
   CHECK(s.At(0, b) && !b.broken);

   e = BrkRes(TS0 + 600);
   CHECK(s.OnEvent(e));
   b.Reset();
   CHECK(s.At(0, b));
   CHECK(b.broken);
   CHECK(b.breaks == 1);
   r = s.Result();
   CHECK(r.opened == 1 && r.ended == 0 && r.active == 1);
   CHECK(r.expired_broken == 0 && r.evicted_broken == 0);   // a break is not an end

   e = RejRes(TS0 + 900);
   CHECK(s.OnEvent(e));
   b.Reset();
   CHECK(s.At(0, b));
   CHECK(!b.broken);                                     // cleared
   CHECK(b.rejections == 1);
   CHECK(b.events == 3);
   r = s.Result();
   CHECK(r.opened == 1 && r.ended == 0 && r.active == 1);  // rejection does not end it

   e = BrkRes(TS0 + 1200);                               // broken again
   CHECK(s.OnEvent(e));
   b.Reset();
   CHECK(s.At(0, b) && b.broken && b.breaks == 2);

   e = ExpRes(TS0 + 1500);
   CHECK(s.OnEvent(e));
   r = s.Result();
   CHECK(r.ended == 1 && r.active == 0);
   CHECK(r.expired_broken == 1);                         // broken makes the class
   CHECK(r.expired_unbroken == 0 && r.evicted_broken == 0 && r.evicted_unbroken == 0);
   CHECK(s.RingCount() == 1);

   StoryEnd end;
   end.Reset();
   CHECK(s.EndAt(0, end));
   CHECK(end.tf == PERIOD_H1 && end.kind == GBE_LEVEL_RESISTANCE);
   CHECK_NEAR(end.price, 100.0, 1e-12);
   CHECK(end.time == TS0 + 1500);
   CHECK(end.first_id > 0 && end.last_id >= end.first_id);   // archive keeps the evidence ids
   CHECK(end.broken && !end.evicted);
}

// ---------------- 3. the four end classes ----------------
void TestStoryEndClasses()
{
   Print("-- Story: four neutral end classes");

   // expired_unbroken
   {
      CStoryEngine s;
      CHECK(MkStory(s, 4));
      CHECK(s.OnEvent(AtkRes(TS0 + 300)));
      CHECK(s.OnEvent(ExpRes(TS0 + 600)));
      StoryResult r = s.Result();
      CHECK(r.opened == 1 && r.ended == 1 && r.active == 0);
      CHECK(r.expired_unbroken == 1);
      CHECK(r.expired_broken == 0 && r.evicted_unbroken == 0 && r.evicted_broken == 0);
      StoryEnd e;
      e.Reset();
      CHECK(s.EndAt(0, e));
      CHECK(!e.broken && !e.evicted);
   }
   // expired_broken
   {
      CStoryEngine s;
      CHECK(MkStory(s, 4));
      CHECK(s.OnEvent(AtkRes(TS0 + 300)));
      CHECK(s.OnEvent(BrkRes(TS0 + 600)));
      CHECK(s.OnEvent(ExpRes(TS0 + 900)));
      StoryResult r = s.Result();
      CHECK(r.expired_broken == 1);
      CHECK(r.expired_unbroken == 0 && r.evicted_unbroken == 0 && r.evicted_broken == 0);
      StoryEnd e;
      e.Reset();
      CHECK(s.EndAt(0, e));
      CHECK(e.broken && !e.evicted);
   }
   // evicted_unbroken
   {
      CStoryEngine s;
      CHECK(MkStory(s, 4));
      CHECK(s.OnEvent(AtkRes(TS0 + 300)));
      CHECK(s.OnEvent(EviRes(TS0 + 300)));               // eviction happens on the same bar
      StoryResult r = s.Result();
      CHECK(r.ended == 1 && r.active == 0);
      CHECK(r.evicted_unbroken == 1);
      CHECK(r.expired_unbroken == 0 && r.expired_broken == 0 && r.evicted_broken == 0);
      StoryEnd e;
      e.Reset();
      CHECK(s.EndAt(0, e));
      CHECK(!e.broken && e.evicted);
      CHECK(e.time == TS0 + 300);
   }
   // evicted_broken
   {
      CStoryEngine s;
      CHECK(MkStory(s, 4));
      CHECK(s.OnEvent(AtkRes(TS0 + 300)));
      CHECK(s.OnEvent(BrkRes(TS0 + 600)));
      CHECK(s.OnEvent(EviRes(TS0 + 900)));
      StoryResult r = s.Result();
      CHECK(r.evicted_broken == 1);
      CHECK(r.expired_unbroken == 0 && r.expired_broken == 0 && r.evicted_unbroken == 0);
      StoryEnd e;
      e.Reset();
      CHECK(s.EndAt(0, e));
      CHECK(e.broken && e.evicted);
   }
   // classes are a partition of ended
   {
      CStoryEngine s;
      CHECK(MkStory(s, 4));
      CHECK(s.OnEvent(AtkRes(TS0 + 300)));                              // H1 resistance 100
      CHECK(s.OnEvent(AtkRes(TS0 + 300, PERIOD_M15, 101.0)));           // M15 resistance 101
      CHECK(s.OnEvent(BrkRes(TS0 + 600, PERIOD_M15, 101.0)));
      CHECK(s.OnEvent(AtkRes(TS0 + 600, PERIOD_H4, 102.0)));            // H4 resistance 102
      CHECK(s.OnEvent(ExpRes(TS0 + 900)));                              // expired_unbroken
      CHECK(s.OnEvent(ExpRes(TS0 + 900, PERIOD_M15, 101.0)));           // expired_broken
      CHECK(s.OnEvent(EviRes(TS0 + 900, PERIOD_H4, 102.0)));            // evicted_unbroken
      StoryResult r = s.Result();
      CHECK(r.opened == 3 && r.ended == 3 && r.active == 0);
      CHECK(r.expired_unbroken + r.expired_broken + r.evicted_unbroken + r.evicted_broken == r.ended);
      CHECK(r.expired_unbroken == 1 && r.expired_broken == 1 && r.evicted_unbroken == 1 && r.evicted_broken == 0);
      CHECK(s.RingCount() == 3);
      StoryEnd e0, e1, e2;
      e0.Reset(); e1.Reset(); e2.Reset();
      CHECK(s.EndAt(0, e0) && e0.tf == PERIOD_H1);
      CHECK(s.EndAt(1, e1) && e1.tf == PERIOD_M15 && e1.broken);
      CHECK(s.EndAt(2, e2) && e2.tf == PERIOD_H4 && !e2.broken);
      StoryEnd none;
      none.Reset();
      CHECK(!s.EndAt(3, none));
   }
}

// ---------------- 4. ambiguous end, orphan end, unmatched action ----------------
void TestStoryAmbiguousOrphan()
{
   Print("-- Story: ambiguous_end, orphan_end, unmatched Break/Rejection");

   // Both kinds open at the same (tf, price): an end cannot be attributed.
   {
      CStoryEngine s;
      CHECK(MkStory(s, 8));
      CHECK(s.OnEvent(AtkRes(TS0 + 300)));                          // resistance 100
      CHECK(s.OnEvent(MkStoryEvent(GBE_EVT_ATTACK, PERIOD_H1, GBE_SIDE_SELL, 100.0, TS0 + 300)));
      StoryResult r = s.Result();
      CHECK(r.opened == 2 && r.active == 2);

      CHECK(s.OnEvent(ExpRes(TS0 + 600)));
      r = s.Result();
      CHECK(r.ambiguous_end == 1);
      CHECK(r.ended == 0);                                          // nothing archived
      CHECK(r.active == 2);                                         // and nothing guessed
      CHECK(r.orphan_end == 0);
      CHECK(s.RingCount() == 0);
      CHECK(r.expired_unbroken == 0 && r.expired_broken == 0);
      CHECK(r.evicted_unbroken == 0 && r.evicted_broken == 0);

      CHECK(s.OnEvent(EviRes(TS0 + 900)));
      r = s.Result();
      CHECK(r.ambiguous_end == 2);
      CHECK(r.ended == 0 && r.active == 2);
   }
   // End with no story at all.
   {
      CStoryEngine s;
      CHECK(MkStory(s, 8));
      CHECK(s.OnEvent(ExpRes(TS0 + 300)));
      StoryResult r = s.Result();
      CHECK(r.orphan_end == 1);
      CHECK(r.ended == 0 && r.active == 0 && r.opened == 0);
      CHECK(r.ambiguous_end == 0);
      CHECK(s.RingCount() == 0);
      CHECK(s.OnEvent(EviRes(TS0 + 600)));
      r = s.Result();
      CHECK(r.orphan_end == 2);
   }
   // Break / Rejection never open a story.
   {
      CStoryEngine s;
      CHECK(MkStory(s, 8));
      CHECK(s.OnEvent(BrkRes(TS0 + 300)));
      CHECK(s.OnEvent(RejRes(TS0 + 300)));
      StoryResult r = s.Result();
      CHECK(r.opened == 0 && r.active == 0);
      CHECK(r.unmatched == 2);
      CHECK(r.orphan_end == 0 && r.ambiguous_end == 0);
      CHECK(s.RingCount() == 0);
   }
   // An Attack without a side cannot be keyed: ignored, no counters.
   {
      CStoryEngine s;
      CHECK(MkStory(s, 8));
      CHECK(!s.OnEvent(MkStoryEvent(GBE_EVT_ATTACK, PERIOD_H1, GBE_SIDE_NONE, 100.0, TS0 + 300)));
      StoryResult r = s.Result();
      CHECK(r.opened == 0 && r.active == 0);
      CHECK(r.unmatched == 0 && r.orphan_end == 0 && r.ambiguous_end == 0);
   }
}

// ---------------- 5. key derivation, price freeze, unknown timeframe ----------------
void TestStoryKeyDerivation()
{
   Print("-- Story: kind from (type, side), price frozen, unknown timeframe");

   // Attack: BUY -> resistance, SELL -> support
   {
      CStoryEngine s;
      CHECK(MkStory(s, 8));
      CHECK(s.OnEvent(MkStoryEvent(GBE_EVT_ATTACK, PERIOD_H1, GBE_SIDE_BUY, 100.0, TS0 + 300)));
      CHECK(s.OnEvent(MkStoryEvent(GBE_EVT_ATTACK, PERIOD_H1, GBE_SIDE_SELL, 101.0, TS0 + 300)));
      StoryBattle a, b;
      a.Reset(); b.Reset();
      CHECK(s.At(0, a) && a.kind == GBE_LEVEL_RESISTANCE);
      CHECK(s.At(1, b) && b.kind == GBE_LEVEL_SUPPORT);
      StoryResult r = s.Result();
      CHECK(r.opened == 2);
   }
   // Defense: SELL -> resistance, BUY -> support
   {
      CStoryEngine s;
      CHECK(MkStory(s, 8));
      CHECK(s.OnEvent(MkStoryEvent(GBE_EVT_DEFENSE, PERIOD_H4, GBE_SIDE_SELL, 100.0, TS0 + 300)));
      CHECK(s.OnEvent(MkStoryEvent(GBE_EVT_DEFENSE, PERIOD_H4, GBE_SIDE_BUY, 99.0, TS0 + 300)));
      StoryBattle a, b;
      a.Reset(); b.Reset();
      CHECK(s.At(0, a) && a.kind == GBE_LEVEL_RESISTANCE);
      CHECK(s.At(1, b) && b.kind == GBE_LEVEL_SUPPORT);
      StoryResult r = s.Result();
      CHECK(r.opened == 2);
   }
   // Price frozen: an event inside GBE_EPS joins, one outside opens a new story.
   {
      CStoryEngine s;
      CHECK(MkStory(s, 8));
      CHECK(s.OnEvent(AtkRes(TS0 + 300)));
      CHECK(s.OnEvent(AtkRes(TS0 + 600, PERIOD_H1, 100.0 + 5e-10)));   // < GBE_EPS: same story
      StoryResult r = s.Result();
      CHECK(r.opened == 1 && r.active == 1);
      StoryBattle b;
      b.Reset();
      CHECK(s.At(0, b));
      CHECK_NEAR(b.price, 100.0, 1e-12);                              // not updated
      CHECK(b.events == 2);
      CHECK(s.OnEvent(AtkRes(TS0 + 900, PERIOD_H1, 100.0 + 1e-6)));    // > GBE_EPS: new story
      r = s.Result();
      CHECK(r.opened == 2 && r.active == 2);
   }
   // Same price, different timeframe: distinct stories.
   {
      CStoryEngine s;
      CHECK(MkStory(s, 8));
      CHECK(s.OnEvent(AtkRes(TS0 + 300, PERIOD_D1)));
      CHECK(s.OnEvent(AtkRes(TS0 + 300, PERIOD_M5)));
      StoryResult r = s.Result();
      CHECK(r.opened == 2);
   }
   // Unknown timeframe is not a Story event.
   {
      CStoryEngine s;
      CHECK(MkStory(s, 8));
      CHECK(!s.OnEvent(MkStoryEvent(GBE_EVT_ATTACK, PERIOD_M1, GBE_SIDE_BUY, 100.0, TS0 + 300)));
      StoryResult r = s.Result();
      CHECK(r.opened == 0 && r.active == 0);
   }
}

// ---------------- 6. capacity, ring bound, determinism ----------------
void TestStoryCapacityAndDeterminism()
{
   Print("-- Story: capacity overflow, ring bound, determinism");

   // Active array full: the open is refused and counted, nothing else changes.
   {
      CStoryEngine s;
      CHECK(MkStory(s, 2));
      CHECK(s.OnEvent(AtkRes(TS0 + 300, PERIOD_H1, 100.0)));
      CHECK(s.OnEvent(AtkRes(TS0 + 300, PERIOD_H1, 101.0)));
      CHECK(s.OnEvent(AtkRes(TS0 + 300, PERIOD_H1, 102.0)));
      StoryResult r = s.Result();
      CHECK(r.opened == 2 && r.active == 2);
      CHECK(r.overflow == 1);
      CHECK(s.OnEvent(ExpRes(TS0 + 600, PERIOD_H1, 101.0)));
      r = s.Result();
      CHECK(r.ended == 1 && r.active == 1);
      CHECK(s.OnEvent(AtkRes(TS0 + 900, PERIOD_H1, 102.0)));   // slot is free again
      r = s.Result();
      CHECK(r.opened == 3 && r.active == 2 && r.overflow == 1);
   }
   // Ring keeps only the last GBE_STORY_ENDED_RING ends, oldest dropped.
   {
      const int total = GBE_STORY_ENDED_RING + 6;
      CStoryEngine s;
      CHECK(MkStory(s, 4));
      for(int i = 0; i < total; i++)
      {
         const double px = 100.0 + i * 0.001;
         CHECK(s.OnEvent(AtkRes(TS0 + 300 + i * 600, PERIOD_H1, px)));
         CHECK(s.OnEvent(ExpRes(TS0 + 600 + i * 600, PERIOD_H1, px)));
      }
      StoryResult r = s.Result();
      CHECK(r.opened == total && r.ended == total && r.active == 0);
      CHECK(r.expired_unbroken == total);
      CHECK(s.RingCount() == GBE_STORY_ENDED_RING);
      StoryEnd e;
      e.Reset();
      CHECK(s.EndAt(0, e));
      CHECK_NEAR(e.price, 100.0 + 6 * 0.001, 1e-12);             // first 6 dropped
      e.Reset();
      CHECK(s.EndAt(GBE_STORY_ENDED_RING - 1, e));
      CHECK_NEAR(e.price, 100.0 + (total - 1) * 0.001, 1e-12);   // newest kept
      CHECK(!s.EndAt(GBE_STORY_ENDED_RING, e));
   }
   // Same stream twice: identical counters and fingerprint.
   {
      CStoryEngine a, b;
      CHECK(MkStory(a, 8));
      CHECK(MkStory(b, 8));
      ENUM_TIMEFRAMES tfs[3];
      tfs[0] = PERIOD_H1; tfs[1] = PERIOD_M15; tfs[2] = PERIOD_M5;
      double prices[4];
      prices[0] = 100.0; prices[1] = 100.5; prices[2] = 101.0; prices[3] = 101.5;
      ulong seed = 20260101;
      for(int i = 0; i < 4000; i++)
      {
         seed = (seed * 1103515245 + 12345) & 0x7FFFFFFF;
         const int pick = (int)(seed % 40);
         const ENUM_TIMEFRAMES tf = tfs[(int)((seed >> 8) % 3)];
         const double px = prices[(int)((seed >> 16) % 4)];
         MarketEvent e;
         if(pick < 14)      e = MkStoryEvent(GBE_EVT_ATTACK,    tf, GBE_SIDE_BUY,  px, TS0 + i * 300);
         else if(pick < 26) e = MkStoryEvent(GBE_EVT_DEFENSE,   tf, GBE_SIDE_SELL, px, TS0 + i * 300);
         else if(pick < 32) e = MkStoryEvent(GBE_EVT_BREAK,     tf, GBE_SIDE_BUY,  px, TS0 + i * 300);
         else if(pick < 36) e = MkStoryEvent(GBE_EVT_REJECTION, tf, GBE_SIDE_SELL, px, TS0 + i * 300);
         else if(pick < 38) e = MkStoryEvent(GBE_EVT_BATTLE_EXPIRED, tf, GBE_SIDE_NONE, px, TS0 + i * 300);
         else               e = MkStoryEvent(GBE_EVT_BATTLE_EVICTED, tf, GBE_SIDE_NONE, px, TS0 + i * 300);
         const bool ra = a.OnEvent(e);
         const bool rb = b.OnEvent(e);
         CHECK(ra == rb);
      }
      const StoryResult ra = a.Result();
      const StoryResult rb = b.Result();
      CHECK(ra.fp == rb.fp);
      CHECK(ra.opened == rb.opened && ra.ended == rb.ended && ra.active == rb.active);
      CHECK(ra.expired_unbroken == rb.expired_unbroken && ra.expired_broken == rb.expired_broken);
      CHECK(ra.evicted_unbroken == rb.evicted_unbroken && ra.evicted_broken == rb.evicted_broken);
      CHECK(ra.ambiguous_end == rb.ambiguous_end && ra.orphan_end == rb.orphan_end);
      CHECK(ra.unmatched == rb.unmatched && ra.overflow == rb.overflow);
      // Invariants that must hold for any stream.
      CHECK(ra.opened == ra.ended + ra.active);
      CHECK(ra.expired_unbroken + ra.expired_broken + ra.evicted_unbroken + ra.evicted_broken == ra.ended);
      CHECK(ra.ended > 0 && a.RingCount() > 0);
      PrintFormat("   walk: opened=%I64d ended=%I64d active=%d | classes %I64d/%I64d/%I64d/%I64d | ambiguous=%I64d orphan=%I64d unmatched=%I64d overflow=%I64d",
                  ra.opened, ra.ended, ra.active, ra.expired_unbroken, ra.expired_broken,
                  ra.evicted_unbroken, ra.evicted_broken, ra.ambiguous_end, ra.orphan_end,
                  ra.unmatched, ra.overflow);
   }
   // Reset clears everything and returns the hash to the fresh basis.
   {
      CStoryEngine s;
      CHECK(MkStory(s, 8));
      CHECK(s.OnEvent(AtkRes(TS0 + 300)));
      const StoryResult r0 = s.Result();
      const ulong before = r0.fp;
      s.Reset();
      StoryResult r = s.Result();
      CHECK(r.opened == 0 && r.ended == 0 && r.active == 0);
      CHECK(r.expired_unbroken == 0 && r.expired_broken == 0);
      CHECK(r.ambiguous_end == 0 && r.orphan_end == 0 && r.unmatched == 0 && r.overflow == 0);
      CHECK(s.RingCount() == 0);
      CStoryEngine fresh;
      CHECK(MkStory(fresh, 8));
      const StoryResult rf = fresh.Result();
      CHECK(r.fp == rf.fp);                             // same basis as a fresh engine
      CHECK(r.fp != before);
   }
}

void OnStart()
{
   g_tests_run = 0;
   g_tests_failed = 0;
   TestStoryParamsAndOpen();
   TestStoryBreakRejection();
   TestStoryEndClasses();
   TestStoryAmbiguousOrphan();
   TestStoryKeyDerivation();
   TestStoryCapacityAndDeterminism();
   GBE_Summary();
}
