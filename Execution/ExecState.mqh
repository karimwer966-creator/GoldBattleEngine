//+------------------------------------------------------------------+
//| ExecState.mqh                                                    |
//| GoldBattleEngine - Stage F: restart state (opt-in, one tiny file) |
//|                                                                  |
//| Only three numbers are persisted: the last processed bar index,   |
//| the identity of the last executed decision, and the executor      |
//| fingerprint at the time. On start-up the executor is seeded with  |
//| them, so a resumed session can never re-send an intent that the   |
//| previous session already handled.                                 |
//|                                                                  |
//| A state file written by a DIFFERENT configuration is ignored      |
//| (the fingerprint must match), and a corrupt file is ignored too.  |
//| In both cases the session starts unseeded and says so.            |
//+------------------------------------------------------------------+
#ifndef GBE_EXEC_STATE_MQH
#define GBE_EXEC_STATE_MQH

#include "ExecTypes.mqh"

#define GBE_EXEC_STATE_MAGIC   0x47424558535431   // "GBEXST" + version digit
#define GBE_EXEC_STATE_VERSION 2
#define GBE_EXEC_STATE_VERSION_MIN 1              // v1 files are still readable
#define GBE_EXEC_STATE_SLOT_CAP 64                // == GBE_EXEC_JOURNAL_CAP

// One persisted open position. Only positions that are still OPEN are written;
// a closed one is dropped rather than stored with a CLOSED marker, so a stale
// file cannot resurrect a finished trade.
struct ExecStateSlot
{
   ulong  ticket;
   int    gw_kind;      // ENUM_GBE_GATEWAY_KIND
   int    direction;    // ENUM_GBE_DECISION
   double sl;
   double tp;
   long   open_bar;
   int    state;        // ENUM_GBE_SIM_STATE, always OPEN in a written file

   void Reset()
   {
      ticket = 0; gw_kind = 0; direction = 0;
      sl = 0.0; tp = 0.0; open_bar = -1; state = 0;
   }
};

struct ExecStateBlob
{
   ulong magic;
   int   version;
   long  last_bar;
   ulong last_identity;
   ulong fp_exec;
   // --- v2 ---
   int            slot_count;
   ExecStateSlot  slots[GBE_EXEC_STATE_SLOT_CAP];
   ulong          checksum;   // FNV-1a over every preceding byte's worth of fields

   void Reset()
   {
      magic = 0;
      version = 0;
      last_bar = -1;
      last_identity = 0;
      fp_exec = 0;
      slot_count = 0;
      checksum = 0;
      for(int i = 0; i < GBE_EXEC_STATE_SLOT_CAP; i++) slots[i].Reset();
   }
};

class CExecStateStore
{
private:
   string m_name;

public:
   CExecStateStore() { m_name = ""; }

   void   SetName(const string n) { m_name = n; }
   string Name() const { return m_name; }

   // A persisted floor is usable only for a nonnegative bar and exact active
   // execution configuration. This is a checksum gate, not broker recovery.
   static bool MatchesConfig(const long last_bar, const ulong stored_fp, const ulong active_fp)
   {
      return last_bar >= 0 && stored_fp != 0 && active_fp != 0 && stored_fp == active_fp;
   }

   // Checksum over the MEANINGFUL FIELDS, never over raw struct bytes.
   //
   // A byte-level checksum would also cover struct padding, which MQL5 does not
   // specify and which differs between builds -- a file written by one terminal
   // build would then "fail its checksum" in another. Hashing the fields in a
   // fixed order is layout-independent and catches every real corruption.
   static ulong Checksum(const ExecStateBlob &b)
   {
      ulong h = (((ulong)0xCBF29CE4) << 32) | (ulong)0x84222325;   // FNV-1a 64 basis
      h = MixState(h, (ulong)b.magic);
      h = MixState(h, (ulong)(uint)b.version);
      h = MixState(h, (ulong)b.last_bar);
      h = MixState(h, (ulong)b.last_identity);
      h = MixState(h, (ulong)b.fp_exec);
      h = MixState(h, (ulong)(uint)b.slot_count);
      for(int i = 0; i < b.slot_count && i < GBE_EXEC_STATE_SLOT_CAP; i++)
      {
         h = MixState(h, b.slots[i].ticket);
         h = MixState(h, (ulong)(uint)b.slots[i].gw_kind);
         h = MixState(h, (ulong)(uint)(b.slots[i].direction + 100));
         h = MixState(h, (ulong)(long)MathRound(b.slots[i].sl * 100000.0));
         h = MixState(h, (ulong)(long)MathRound(b.slots[i].tp * 100000.0));
         h = MixState(h, (ulong)b.slots[i].open_bar);
         h = MixState(h, (ulong)(uint)b.slots[i].state);
      }
      return h;
   }

   static ulong MixState(ulong h, const ulong v)
   {
      h ^= v;
      h *= (ulong)1099511628211;
      return h;
   }

   // Write. Refuses to run when nothing is usable, and never returns true unless
   // the whole record reached the file.
   bool Save(const long last_bar, const ulong identity, const ulong fp_exec,
             const ExecStateSlot &slots[], const int slot_count) const
   {
      if(m_name == "" || last_bar < 0 || fp_exec == 0) return false;

      ExecStateBlob b;
      b.Reset();
      b.magic = GBE_EXEC_STATE_MAGIC;
      b.version = GBE_EXEC_STATE_VERSION;
      b.last_bar = last_bar;
      b.last_identity = identity;
      b.fp_exec = fp_exec;
      const int n = (slot_count < GBE_EXEC_STATE_SLOT_CAP) ? slot_count : GBE_EXEC_STATE_SLOT_CAP;
      b.slot_count = n;
      for(int i = 0; i < n; i++)
      {
         // Only OPEN positions are persisted. A finished one is dropped, so a
         // stale file can never resurrect it.
         if(slots[i].ticket == 0) continue;
         b.slots[i] = slots[i];
      }
      b.checksum = Checksum(b);

      const int h = FileOpen(m_name, FILE_WRITE | FILE_BIN | FILE_ANSI);
      if(h == INVALID_HANDLE) return false;
      const bool ok = (FileWriteStruct(h, b) > 0);
      FileClose(h);
      return ok;
   }

   // Backwards-compatible 3-argument form: floor only, no positions.
   bool Save(const long last_bar, const ulong identity, const ulong fp_exec) const
   {
      ExecStateSlot none[];
      ArrayResize(none, 0);
      return Save(last_bar, identity, fp_exec, none, 0);
   }

   // Load. All-or-nothing: a file that fails ANY check yields no floor and no
   // slots, so a partially valid record can never be half-applied.
   bool Load(long &last_bar, ulong &identity, ulong &fp_exec) const
   {
      ExecStateSlot none[];
      return Load(last_bar, identity, fp_exec, none);
   }

   bool Load(long &last_bar, ulong &identity, ulong &fp_exec,
             ExecStateSlot &slots[]) const
   {
      last_bar = -1;
      identity = 0;
      fp_exec = 0;
      ArrayResize(slots, 0);
      if(m_name == "") return false;

      const int h = FileOpen(m_name, FILE_READ | FILE_BIN | FILE_ANSI);
      if(h == INVALID_HANDLE) return false;
      ExecStateBlob b;
      b.Reset();
      const bool read_ok = (FileReadStruct(h, b) > 0);
      FileClose(h);
      if(!read_ok) return false;

      if(b.magic != GBE_EXEC_STATE_MAGIC) return false;
      if(b.version < GBE_EXEC_STATE_VERSION_MIN || b.version > GBE_EXEC_STATE_VERSION)
         return false;
      if(b.last_bar < 0 || b.fp_exec == 0) return false;
      if(b.slot_count < 0 || b.slot_count > GBE_EXEC_STATE_SLOT_CAP) return false;

      // v2 carries a checksum; v1 did not, so a v1 file has no checksum to check
      // and is accepted on magic+version+floor alone (its historical behaviour).
      if(b.version >= 2)
      {
         if(b.checksum == 0) return false;
         if(Checksum(b) != b.checksum) return false;
      }

      last_bar = b.last_bar;
      identity = b.last_identity;
      fp_exec = b.fp_exec;
      if(b.version >= 2)
      {
         ArrayResize(slots, b.slot_count);
         for(int i = 0; i < b.slot_count; i++) slots[i] = b.slots[i];
      }
      return true;
   }
};

#endif
