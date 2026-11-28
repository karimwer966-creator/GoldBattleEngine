//+------------------------------------------------------------------+
//| ExecLedger.mqh                                                   |
//| GoldBattleEngine - Stage E/F: idempotency protection.            |
//|                                                                  |
//| Two independent guards, neither of which is the diagnostic        |
//| journal ring:                                                    |
//|   1. a restart floor: every bar at or below the seeded bar is     |
//|      refused, so a resumed session can never re-send an intent    |
//|      that the previous session already processed;                 |
//|   2. a fixed ledger of identities already executed, so a wrap of  |
//|      the ring (or a re-run of the same bar) cannot resubmit the   |
//|      same (bar, tf, kind, price, direction) twice.                |
//| When the ledger is full the OLDEST entry is dropped, but the      |
//| floor keeps protecting the restart path.                          |
//+------------------------------------------------------------------+
#ifndef GBE_EXEC_LEDGER_MQH
#define GBE_EXEC_LEDGER_MQH

#include "ExecTypes.mqh"

class CExecLedger
{
private:
   ulong m_id[GBE_EXEC_LEDGER_CAP];
   long  m_bar[GBE_EXEC_LEDGER_CAP];
   int   m_n;
   int   m_head;
   long  m_floor_bar;
   ulong m_floor_identity;

public:
   CExecLedger() { Reset(); }

   void Reset()
   {
      for(int i = 0; i < GBE_EXEC_LEDGER_CAP; i++)
      {
         m_id[i] = 0;
         m_bar[i] = -1;
      }
      m_n = 0;
      m_head = 0;
      m_floor_bar = -1;
      m_floor_identity = 0;
   }

   // Called once at startup with the state persisted by the previous session.
   void SeedRestart(const long last_bar, const ulong last_identity)
   {
      m_floor_bar = last_bar;
      m_floor_identity = last_identity;
      if(last_identity != 0) Remember(last_identity, last_bar);
   }

   long  FloorBar()      const { return m_floor_bar; }
   ulong FloorIdentity() const { return m_floor_identity; }
   int   Count()         const { return m_n; }

   // false = already processed (or older than the restart floor).
   bool Allow(const ulong identity, const long bar) const
   {
      if(identity == 0) return false;            // an anonymous intent is never allowed
      if(bar <= m_floor_bar) return false;       // resume path: already processed
      for(int i = 0; i < m_n; i++)
         if(m_id[i] == identity) return false;   // same decision, same bar window
      return true;
   }

   void Remember(const ulong identity, const long bar)
   {
      if(identity == 0) return;
      for(int i = 0; i < m_n; i++)
         if(m_id[i] == identity) return;         // idempotent
      const int idx = m_head;
      m_id[idx] = identity;
      m_bar[idx] = bar;
      m_head = (m_head + 1) % GBE_EXEC_LEDGER_CAP;
      if(m_n < GBE_EXEC_LEDGER_CAP) m_n++;
   }
};

#endif
