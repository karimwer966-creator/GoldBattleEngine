#property script_show_inputs
#include "../Core/Types.mqh"
#include "../Intelligence/BattleCommon.mqh"
#include "../Risk/RiskTypes.mqh"
#include "../Execution/ExecTypes.mqh"
#include "../Execution/Gateway.mqh"
#include "../Execution/ExecState.mqh"
#include "TestFramework.mqh"

// Phase 4 — persistence: write, simulated restart, load, registry parity.
//
// WRITTEN, UNEXECUTED. No MQL5 toolchain exists in the authoring environment.
//
// This is NOT recovery. GBE_REAL_RECOVERY_SUPPORTED is false and G5 is DEFERRED;
// nothing here proves a live position survives a terminal restart. What it does
// prove is that the state file round-trips: the floor, the config fingerprint,
// and the open positions all come back exactly, and that the dryrun gateway's
// capacity is RE-DERIVED from the restored slots rather than from a saved number.

const string TFILE = "GBE_test_state_phase4.bin";

void Wipe()
{
   if(FileIsExist(TFILE)) FileDelete(TFILE);
}

// A position as the EA would persist it.
void MkSlot(ExecStateSlot &s, const ulong ticket, const int dir,
            const double sl, const double tp, const long open_bar)
{
   s.Reset();
   s.ticket    = ticket;
   s.gw_kind   = GBE_GW_DRYRUN;
   s.direction = dir;
   s.sl        = sl;
   s.tp        = tp;
   s.open_bar  = open_bar;
   s.state     = (int)GBE_SIM_OPEN;
}

// ---------------------------------------------------------------------------
// T1. Save then load returns exactly what was written.
// ---------------------------------------------------------------------------
void TestRoundTrip()
{
   Print("-- Persistence: floor, fingerprint and slots round-trip");
   Wipe();

   CExecStateStore store;
   store.SetName(TFILE);

   const long  floor = 12345;
   const ulong ident = 0xAABBCCDD11223344;
   const ulong fp    = 0x0123456789ABCDEF;

   ExecStateSlot slots[3];
   MkSlot(slots[0], 101, (int)GBE_BUY,  1990.0, 2020.0, 12000);
   MkSlot(slots[1], 102, (int)GBE_SELL, 2010.0, 1980.0, 12300);
   MkSlot(slots[2], 103, (int)GBE_BUY,  0.0,    0.0,    12345);

   CHECK(store.Save(floor, ident, fp, slots, 3));
   CHECK(FileIsExist(TFILE));

   CExecStateStore fresh;                  // a NEW store: nothing shared in memory
   fresh.SetName(TFILE);

   long  lb = -1;
   ulong id = 0;
   ulong got_fp = 0;
   ExecStateSlot back[];
   CHECK(fresh.Load(lb, id, got_fp, back));

   CHECK(lb == floor);
   CHECK(id == ident);
   CHECK(got_fp == fp);
   CHECK(ArraySize(back) == 3);

   CHECK(back[0].ticket == 101);
   CHECK(back[0].direction == (int)GBE_BUY);
   CHECK(MathAbs(back[0].sl - 1990.0) < 1e-9);
   CHECK(MathAbs(back[0].tp - 2020.0) < 1e-9);
   CHECK(back[0].open_bar == 12000);

   CHECK(back[1].ticket == 102);
   CHECK(back[1].direction == (int)GBE_SELL);
   CHECK(MathAbs(back[1].sl - 2010.0) < 1e-9);

   CHECK(back[2].ticket == 103);
   CHECK(MathAbs(back[2].sl) < 1e-9);      // zero levels survive as zero

   Wipe();
}

// ---------------------------------------------------------------------------
// T2. The simulated restart: dryrun capacity is DERIVED, never restored.
// ---------------------------------------------------------------------------
// This is the 4d requirement. A saved counter can drift; a recount of the slots
// that justify it cannot.
void TestDryrunRestartDerivesCapacity()
{
   Print("-- Persistence: dryrun capacity is re-derived from restored slots");
   Wipe();

   // --- session 1: two positions open, persisted ---
   {
      CDryRunGateway gw;
      gw.Reset();
      gw.SetLogCloses(false);

      GatewayAck a, b;
      OrderIntent i1; i1.Reset(); i1.direction = GBE_BUY;  i1.price = 2000.0;
      i1.sl_price = 1990.0; i1.tp_price = 2020.0; i1.bar_index = 12000;
      OrderIntent i2; i2.Reset(); i2.direction = GBE_SELL; i2.price = 2005.0;
      i2.sl_price = 2015.0; i2.tp_price = 1995.0; i2.bar_index = 12010;
      CHECK(gw.Send(i1, a));
      CHECK(gw.Send(i2, b));
      CHECK(gw.OpenCount() == 2);

      // Persist what the EA would persist.
      ExecStateSlot slots[];
      ArrayResize(slots, 2);
      MkSlot(slots[0], a.ticket, (int)GBE_BUY,  1990.0, 2020.0, 12000);
      MkSlot(slots[1], b.ticket, (int)GBE_SELL, 2015.0, 1995.0, 12010);

      CExecStateStore st;
      st.SetName(TFILE);
      CHECK(st.Save(12010, 0, 0x1122334455667788, slots, 2));
   }

   // --- session 2: a brand new gateway and store ---
   {
      CExecStateStore st;
      st.SetName(TFILE);
      long lb = -1; ulong id = 0, fp = 0;
      ExecStateSlot slots[];
      CHECK(st.Load(lb, id, fp, slots));
      CHECK(ArraySize(slots) == 2);

      CDryRunGateway gw;                    // fresh: OpenCount() == 0
      gw.Reset();
      gw.SetLogCloses(false);
      CHECK(gw.OpenCount() == 0);

      for(int i = 0; i < ArraySize(slots); i++)
         gw.RestoreOpen(slots[i].ticket, slots[i].direction,
                        slots[i].sl, slots[i].tp, 0.0, slots[i].open_bar);

      // Capacity equals the number of open slots, because it was recounted --
      // not read from anywhere.
      CHECK(gw.OpenCount() == 2);
      CHECK(gw.IsOpen(slots[0].ticket));
      CHECK(gw.IsOpen(slots[1].ticket));

      // Restored positions are still subject to SL/TP: they are live, not ghosts.
      CHECK(MathAbs(gw.SlOf(slots[0].ticket) - 1990.0) < 1e-9);
      CHECK(MathAbs(gw.TpOf(slots[1].ticket) - 1995.0) < 1e-9);

      // A new send must not collide with a restored ticket.
      GatewayAck c;
      OrderIntent i3; i3.Reset(); i3.direction = GBE_BUY; i3.price = 2010.0;
      i3.sl_price = 2000.0; i3.tp_price = 2030.0; i3.bar_index = 12020;
      CHECK(gw.Send(i3, c));
      CHECK(c.ticket > slots[1].ticket);    // strictly ahead of every restored id
      CHECK(gw.OpenCount() == 3);
   }

   Wipe();
}

// ---------------------------------------------------------------------------
// T3. Closing everything then restarting leaves nothing to restore, and the
//     restored gateway reports zero -- the G1 shape for a persistence restart.
// ---------------------------------------------------------------------------
void TestRestartEndsWithNoOpenPositions()
{
   Print("-- Persistence: a restart after all closes restores nothing (G1 shape)");

   CExecStateStore st;
   st.SetName(TFILE);
   // floor only, zero slots: the normal end state of a clean run.
   CHECK(st.Save(99999, 0, 0x1122334455667788));

   CExecStateStore fresh;
   fresh.SetName(TFILE);
   long lb = -1; ulong id = 0, fp = 0;
   ExecStateSlot slots[];
   CHECK(fresh.Load(lb, id, fp, slots));
   CHECK(lb == 99999);
   CHECK(ArraySize(slots) == 0);

   CDryRunGateway gw;
   gw.Reset();
   gw.SetLogCloses(false);
   for(int i = 0; i < ArraySize(slots); i++)
      gw.RestoreOpen(slots[i].ticket, slots[i].direction, slots[i].sl,
                     slots[i].tp, 0.0, slots[i].open_bar);
   CHECK(gw.OpenCount() == 0);            // G1: nothing dangling after restart

   Wipe();
}

// ---------------------------------------------------------------------------
// T4. A file written by a DIFFERENT configuration is not accepted.
// ---------------------------------------------------------------------------
void TestConfigMismatchRejected()
{
   Print("-- Persistence: a file from a different configuration is refused");
   Wipe();

   CExecStateStore st;
   st.SetName(TFILE);
   const ulong fp_a = 0x1122334455667788;
   const ulong fp_b = 0x99AABBCCDDEEFF00;
   CHECK(st.Save(500, 0, fp_a));

   long lb = -1; ulong id = 0, fp = 0;
   CHECK(st.Load(lb, id, fp));
   CHECK(CExecStateStore::MatchesConfig(lb, fp, fp_a));      // same config: usable
   CHECK(!CExecStateStore::MatchesConfig(lb, fp, fp_b));     // different: refused
   CHECK(!CExecStateStore::MatchesConfig(-1, fp, fp_a));     // no floor: refused
   CHECK(!CExecStateStore::MatchesConfig(lb, 0, fp_a));      // no fp: refused

   Wipe();
}

// ---------------------------------------------------------------------------
// T5. A missing file is not an error: the session simply starts unseeded.
// ---------------------------------------------------------------------------
void TestMissingFileStartsUnseeded()
{
   Print("-- Persistence: a missing file starts unseeded, it does not fail");
   Wipe();

   CExecStateStore st;
   st.SetName(TFILE);
   long lb = -1; ulong id = 0, fp = 0;
   ExecStateSlot slots[];
   CHECK(!st.Load(lb, id, fp, slots));    // nothing to load
   CHECK(lb == -1);
   CHECK(id == 0);
   CHECK(fp == 0);
   CHECK(ArraySize(slots) == 0);
}

void OnStart()
{
   g_tests_run = 0; g_tests_failed = 0;
   Print("=== TestPersistence (Phase 4 — state file round trip) ===");
   Print("=== WRITTEN-UNEXECUTED in the authoring environment: no MQL5 toolchain ===");
   TestRoundTrip();
   TestDryrunRestartDerivesCapacity();
   TestRestartEndsWithNoOpenPositions();
   TestConfigMismatchRejected();
   TestMissingFileStartsUnseeded();
   GBE_Summary();
}
