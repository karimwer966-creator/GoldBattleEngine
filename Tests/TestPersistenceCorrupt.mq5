#property script_show_inputs
#include "../Core/Types.mqh"
#include "../Intelligence/BattleCommon.mqh"
#include "../Risk/RiskTypes.mqh"
#include "../Execution/ExecTypes.mqh"
#include "../Execution/Gateway.mqh"
#include "../Execution/ExecState.mqh"
#include "TestFramework.mqh"

// Phase 4 — corruption. A corrupt state file must load NOTHING.
//
// WRITTEN, UNEXECUTED. No MQL5 toolchain exists in the authoring environment.
//
// The rule under test is all-or-nothing. If a damaged file could still yield a
// floor, the executor would be seeded with a bar position it cannot trust -- and
// every idempotency guarantee downstream (the ledger floor, the replay guard,
// MAX_OPEN accounting) is built on that floor. Half a floor is worse than none.

const string TFILE = "GBE_test_state_corrupt.bin";

void Wipe()
{
   if(FileIsExist(TFILE)) FileDelete(TFILE);
}

void MkSlot(ExecStateSlot &s, const ulong ticket, const int dir,
            const double sl, const double tp, const long open_bar)
{
   s.Reset();
   s.ticket = ticket; s.gw_kind = GBE_GW_DRYRUN; s.direction = dir;
   s.sl = sl; s.tp = tp; s.open_bar = open_bar; s.state = (int)GBE_SIM_OPEN;
}

// Overwrite the file with an arbitrary byte pattern, preserving nothing.
bool WriteRaw(const uchar &bytes[])
{
   const int h = FileOpen(TFILE, FILE_WRITE | FILE_BIN | FILE_ANSI);
   if(h == INVALID_HANDLE) return false;
   bool ok = true;
   for(int i = 0; i < ArraySize(bytes); i++)
      if(FileWriteInteger(h, (int)bytes[i], 1) != 1) { ok = false; break; }
   FileClose(h);
   return ok;
}

// ---------------------------------------------------------------------------
// T1. A file of zero bytes refuses to load.
// ---------------------------------------------------------------------------
void TestEmptyFile()
{
   Print("-- Corrupt: an empty file loads nothing");
   Wipe();
   {
      const int h = FileOpen(TFILE, FILE_WRITE | FILE_BIN | FILE_ANSI);
      CHECK(h != INVALID_HANDLE);
      FileClose(h);
   }
   CHECK(FileIsExist(TFILE));

   CExecStateStore st;
   st.SetName(TFILE);
   long lb = -1; ulong id = 0, fp = 0;
   ExecStateSlot slots[];
   CHECK(!st.Load(lb, id, fp, slots));
   CHECK(lb == -1);
   CHECK(id == 0);
   CHECK(fp == 0);
   CHECK(ArraySize(slots) == 0);          // NOT partially loaded
   Wipe();
}

// ---------------------------------------------------------------------------
// T2. Garbage bytes refuse to load.
// ---------------------------------------------------------------------------
void TestGarbageBytes()
{
   Print("-- Corrupt: random bytes load nothing");
   Wipe();
   uchar junk[256];
   for(int i = 0; i < 256; i++) junk[i] = (uchar)((i * 37 + 11) % 256);
   CHECK(WriteRaw(junk));

   CExecStateStore st;
   st.SetName(TFILE);
   long lb = -1; ulong id = 0, fp = 0;
   ExecStateSlot slots[];
   CHECK(!st.Load(lb, id, fp, slots));
   CHECK(lb == -1);
   CHECK(ArraySize(slots) == 0);
   Wipe();
}

// ---------------------------------------------------------------------------
// T3. THE IMPORTANT ONE: a valid record with one field flipped.
// ---------------------------------------------------------------------------
// This is what real corruption looks like -- a truncated write, a bad sector, a
// half-synced buffer. The magic and version still look right; only the checksum
// can catch it. If the checksum were missing, a wrong floor would be accepted.
void TestSingleFieldCorruption()
{
   Print("-- Corrupt: a valid record with a damaged field is refused");
   Wipe();

   const long  floor = 4242;
   const ulong ident = 0x1111222233334444;
   const ulong fp    = 0x5555666677778888;

   CExecStateStore st;
   st.SetName(TFILE);
   ExecStateSlot slots[2];
   MkSlot(slots[0], 7, (int)GBE_BUY,  1990.0, 2020.0, 4000);
   MkSlot(slots[1], 8, (int)GBE_SELL, 2010.0, 1980.0, 4100);
   CHECK(st.Save(floor, ident, fp, slots, 2));

   // Sanity: the intact file loads.
   {
      CExecStateStore ok;
      ok.SetName(TFILE);
      long lb = -1; ulong i = 0, f = 0;
      ExecStateSlot back[];
      CHECK(ok.Load(lb, i, f, back));
      CHECK(lb == floor);
      CHECK(ArraySize(back) == 2);
   }

   // Now damage ONE bit near the start of the file, where the floor and the
   // slot table live -- past the magic, so the magic check alone would pass.
   {
      const int h = FileOpen(TFILE, FILE_READ | FILE_BIN | FILE_ANSI);
      CHECK(h != INVALID_HANDLE);
      const ulong size = FileSize(h);
      FileClose(h);
      CHECK(size > 0);

      const int hw = FileOpen(TFILE, FILE_READ | FILE_WRITE | FILE_BIN | FILE_ANSI);
      CHECK(hw != INVALID_HANDLE);
      // Flip a byte in the middle of the record: past any header, before the end.
      const int pos = (int)(size / 2);
      FileSeek(hw, pos, SEEK_SET);
      const int cur = FileReadInteger(hw, 1);
      FileSeek(hw, pos, SEEK_SET);
      FileWriteInteger(hw, (cur ^ 0xFF) & 0xFF, 1);
      FileClose(hw);
   }

   // The damaged file must now load NOTHING -- not a floor, not a slot.
   {
      CExecStateStore bad;
      bad.SetName(TFILE);
      long lb = -1; ulong i = 0, f = 0;
      ExecStateSlot back[];
      const bool loaded = bad.Load(lb, i, f, back);
      CHECK(!loaded);                     // refused
      CHECK(lb == -1);                    // no floor was handed back
      CHECK(i == 0);
      CHECK(f == 0);
      CHECK(ArraySize(back) == 0);        // no partial slot table
   }

   Wipe();
}

// ---------------------------------------------------------------------------
// T4. A truncated file refuses to load.
// ---------------------------------------------------------------------------
void TestTruncated()
{
   Print("-- Corrupt: a truncated file loads nothing");
   Wipe();

   CExecStateStore st;
   st.SetName(TFILE);
   ExecStateSlot slots[2];
   MkSlot(slots[0], 7, (int)GBE_BUY, 1990.0, 2020.0, 4000);
   MkSlot(slots[1], 8, (int)GBE_SELL, 2010.0, 1980.0, 4100);
   CHECK(st.Save(4242, 0, 0x5555666677778888, slots, 2));

   // Truncate to a few bytes.
   {
      const int h = FileOpen(TFILE, FILE_READ | FILE_BIN | FILE_ANSI);
      CHECK(h != INVALID_HANDLE);
      uchar head[8];
      const uint got = FileReadArray(h, head, 0, 8);
      FileClose(h);
      CHECK(got > 0);
      const int hw = FileOpen(TFILE, FILE_WRITE | FILE_BIN | FILE_ANSI);
      CHECK(hw != INVALID_HANDLE);
      for(uint i = 0; i < got; i++) FileWriteInteger(hw, (int)head[i], 1);
      FileClose(hw);
   }

   CExecStateStore bad;
   bad.SetName(TFILE);
   long lb = -1; ulong i = 0, f = 0;
   ExecStateSlot back[];
   CHECK(!bad.Load(lb, i, f, back));
   CHECK(lb == -1);
   CHECK(ArraySize(back) == 0);
   Wipe();
}

// ---------------------------------------------------------------------------
// T5. A valid file is NOT rejected -- the checksum must not be so strict that
//     it fails on its own output.
// ---------------------------------------------------------------------------
void TestHealthyFileStillLoads()
{
   Print("-- Corrupt: a healthy file is not rejected by the checksum");
   Wipe();

   CExecStateStore st;
   st.SetName(TFILE);
   ExecStateSlot slots[1];
   MkSlot(slots[0], 55, (int)GBE_SELL, 2010.5, 1980.25, 777);
   CHECK(st.Save(777, 0xDEADBEEF, 0xCAFEBABE12345678, slots, 1));

   CExecStateStore ok;
   ok.SetName(TFILE);
   long lb = -1; ulong i = 0, f = 0;
   ExecStateSlot back[];
   CHECK(ok.Load(lb, i, f, back));
   CHECK(lb == 777);
   CHECK(ArraySize(back) == 1);
   CHECK(back[0].ticket == 55);
   CHECK(MathAbs(back[0].sl - 2010.5) < 1e-9);
   CHECK(MathAbs(back[0].tp - 1980.25) < 1e-9);

   // Deterministic: the same input produces the same checksum, so a file written
   // twice is byte-identical and re-loadable.
   CHECK(ok.Save(lb, i, f, back, 1));
   CExecStateStore again;
   again.SetName(TFILE);
   long lb2 = -1; ulong i2 = 0, f2 = 0;
   ExecStateSlot back2[];
   CHECK(again.Load(lb2, i2, f2, back2));
   CHECK(lb2 == lb && ArraySize(back2) == 1);

   Wipe();
}

void OnStart()
{
   g_tests_run = 0; g_tests_failed = 0;
   Print("=== TestPersistenceCorrupt (Phase 4 — corrupt file must refuse) ===");
   Print("=== WRITTEN-UNEXECUTED in the authoring environment: no MQL5 toolchain ===");
   TestEmptyFile();
   TestGarbageBytes();
   TestSingleFieldCorruption();
   TestTruncated();
   TestHealthyFileStillLoads();
   GBE_Summary();
}
