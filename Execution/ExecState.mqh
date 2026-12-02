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
#define GBE_EXEC_STATE_VERSION 1

struct ExecStateBlob
{
   ulong magic;
   int   version;
   long  last_bar;
   ulong last_identity;
   ulong fp_exec;

   void Reset()
   {
      magic = 0;
      version = 0;
      last_bar = -1;
      last_identity = 0;
      fp_exec = 0;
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

   bool Save(const long last_bar, const ulong identity, const ulong fp_exec) const
   {
      if(m_name == "" || last_bar < 0 || fp_exec == 0) return false;
      ExecStateBlob b;
      b.Reset();
      b.magic = GBE_EXEC_STATE_MAGIC;
      b.version = GBE_EXEC_STATE_VERSION;
      b.last_bar = last_bar;
      b.last_identity = identity;
      b.fp_exec = fp_exec;

      const int h = FileOpen(m_name, FILE_WRITE | FILE_BIN | FILE_ANSI);
      if(h == INVALID_HANDLE) return false;
      const bool ok = (FileWriteStruct(h, b) > 0);
      FileClose(h);
      return ok;
   }

   // Returns false when there is nothing usable; in that case the caller must
   // start unseeded (never invent a floor).
   bool Load(long &last_bar, ulong &identity, ulong &fp_exec) const
   {
      last_bar = -1;
      identity = 0;
      fp_exec = 0;
      if(m_name == "") return false;

      const int h = FileOpen(m_name, FILE_READ | FILE_BIN | FILE_ANSI);
      if(h == INVALID_HANDLE) return false;
      ExecStateBlob b;
      b.Reset();
      const bool ok = (FileReadStruct(h, b) > 0);
      FileClose(h);
      if(!ok) return false;
      if(b.magic != GBE_EXEC_STATE_MAGIC) return false;
      if(b.version != GBE_EXEC_STATE_VERSION) return false;
      if(b.last_bar < 0 || b.fp_exec == 0) return false;

      last_bar = b.last_bar;
      identity = b.last_identity;
      fp_exec = b.fp_exec;
      return true;
   }
};

#endif
