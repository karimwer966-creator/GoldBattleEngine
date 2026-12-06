//+------------------------------------------------------------------+
//| ExecRecovery.mqh                                                 |
//| GoldBattleEngine - Stage F: broker-truth reconciliation          |
//|                                                                  |
//| WHAT THIS IS. After a restart the EA may hold a state file that  |
//| is out of date. The broker is the authority on what is actually  |
//| open; the file is the authority on what the executor believed.   |
//| Reconciliation compares the two sets and decides, per ticket,    |
//| whether to keep, adopt or drop.                                  |
//|                                                                  |
//| WHAT THIS IS NOT. It is not a substitute for a broker. Every     |
//| decision here is taken against a SNAPSHOT passed in by the       |
//| caller, never against live terminal state read from inside this  |
//| file, so the whole procedure is testable without a terminal.     |
//+------------------------------------------------------------------+
#ifndef GBE_EXEC_RECOVERY_MQH
#define GBE_EXEC_RECOVERY_MQH

#include "ExecTypes.mqh"

// One position as the broker reports it. A snapshot array of these is the only
// view reconciliation is allowed to use.
struct BrokerPosition
{
   ulong  ticket;
   int    direction;    // ENUM_GBE_DECISION
   double sl;
   double tp;
   double volume;
   ulong  magic;
   string symbol;
   long   open_bar;     // -1 when the broker position cannot be dated

   void Reset()
   {
      ticket = 0; direction = 0; sl = 0.0; tp = 0.0;
      volume = 0.0; magic = 0; symbol = ""; open_bar = -1;
   }
};

enum ENUM_GBE_RECON_VERDICT
{
   GBE_RECON_KEEP      = 0,   // in broker AND in file: normal, restore SL/TP from broker
   GBE_RECON_ADOPT     = 1,   // broker only, has protection: adopt
   GBE_RECON_ORPHAN    = 2,   // broker only, NO protection: block all new intents
   GBE_RECON_GHOST     = 3,   // file only: the position is gone, drop it
   GBE_RECON_FOREIGN   = 4,   // broker, wrong magic/symbol: warn, never touch
   GBE_RECON_STALE_KEPT    = 5,   // was in flight, broker still has it
   GBE_RECON_STALE_CLOSED  = 6    // was in flight, broker no longer has it
};

struct ReconItem
{
   ulong  ticket;
   int    verdict;
   int    direction;
   double sl;
   double tp;
   double volume;

   void Reset() { ticket = 0; verdict = 0; direction = 0; sl = 0.0; tp = 0.0; volume = 0.0; }
};

struct ReconResult
{
   ReconItem items[];
   int  kept;
   int  adopted;
   int  orphans;
   int  ghosts;
   int  foreign;
   int  stale_kept;
   int  stale_closed;
   bool orphan_blocking;      // ALL new intents must be refused
   long floor_bar;            // max(file floor, newest open_bar seen)

   void Reset()
   {
      ArrayResize(items, 0);
      kept = 0; adopted = 0; orphans = 0; ghosts = 0;
      foreign = 0; stale_kept = 0; stale_closed = 0;
      orphan_blocking = false;
      floor_bar = -1;
   }

   void Add(const ulong ticket, const int verdict, const int dir,
            const double sl, const double tp, const double vol)
   {
      ReconItem it;
      it.Reset();
      it.ticket = ticket; it.verdict = verdict; it.direction = dir;
      it.sl = sl; it.tp = tp; it.volume = vol;
      const int n = ArraySize(items);
      ArrayResize(items, n + 1);
      items[n] = it;
   }
};

// ---------------------------------------------------------------------------
// The reconciliation itself. PURE: no terminal, no file, no clock.
//
// Inputs
//   expected_magic, expected_symbol : identity of OUR orders
//   broker[]        : the snapshot (set B)
//   persisted[]     : tickets from the state file (set F)
//   inflight[]      : tickets that had a close requested last session
//   file_floor      : last_bar from the state file
//
// Snapshot isolation (Q13): the broker array is the ONLY view used. The function
// never re-reads the terminal, so a fill that completes mid-reconciliation cannot
// change a decision part-way through and leave the sets inconsistent. The
// trade-off is that the snapshot can be stale by the time it is acted on, so the
// caller re-checks each KEEP/ADOPT against live state before acting on it --
// acting on a stale "keep" is safe (the position is merely re-adopted and closed
// by the normal path), while acting on a stale "drop" is not, which is why ghosts
// are dropped from the EXECUTOR's books only and never closed at the broker.
// ---------------------------------------------------------------------------
ReconResult GBE_Reconcile(const ulong expected_magic, const string expected_symbol,
                          const BrokerPosition &broker[],
                          const ulong &persisted[], const int persisted_n,
                          const ulong &inflight[], const int inflight_n,
                          const long file_floor)
{
   ReconResult r;
   r.Reset();
   r.floor_bar = file_floor;

   const int nb = ArraySize(broker);

   // --- pass 1: walk the broker snapshot (set B) -------------------------
   for(int i = 0; i < nb; i++)
   {
      const BrokerPosition b = broker[i];
      if(b.ticket == 0) continue;

      // Identity first: anything that is not ours is never touched, and never
      // blocks anything -- we have no authority over it.
      if(b.magic != expected_magic || b.symbol != expected_symbol)
      {
         r.Add(b.ticket, GBE_RECON_FOREIGN, b.direction, b.sl, b.tp, b.volume);
         r.foreign++;
         continue;
      }

      if(b.open_bar > r.floor_bar) r.floor_bar = b.open_bar;

      // Is this ticket also in the persisted set?
      bool in_file = false;
      for(int k = 0; k < persisted_n; k++)
         if(persisted[k] == b.ticket) { in_file = true; break; }

      // Was a close requested for it in the previous session?
      bool was_inflight = false;
      for(int k = 0; k < inflight_n; k++)
         if(inflight[k] == b.ticket) { was_inflight = true; break; }

      if(in_file)
      {
         // KEEP: both sides agree it exists. SL/TP come from the BROKER -- the
         // file's copy is only a belief, the broker's is the fact, and a human
         // may have moved the stop while we were down.
         r.Add(b.ticket, GBE_RECON_KEEP, b.direction, b.sl, b.tp, b.volume);
         r.kept++;
         if(was_inflight)
         {
            r.Add(b.ticket, GBE_RECON_STALE_KEPT, b.direction, b.sl, b.tp, b.volume);
            r.stale_kept++;
         }
         continue;
      }

      // In the broker, not in the file: an ORPHAN. Adopt only with protection.
      if(b.sl != 0.0 && b.tp != 0.0)
      {
         r.Add(b.ticket, GBE_RECON_ADOPT, b.direction, b.sl, b.tp, b.volume);
         r.adopted++;
      }
      else
      {
         // No SL/TP: indistinguishable from a foreign position, and we do not
         // own its history. Do NOT set protection unilaterally and do NOT adopt.
         r.Add(b.ticket, GBE_RECON_ORPHAN, b.direction, b.sl, b.tp, b.volume);
         r.orphans++;
         r.orphan_blocking = true;       // every new intent is refused
      }
   }

   // --- pass 2: walk the persisted set for GHOSTS ------------------------
   for(int k = 0; k < persisted_n; k++)
   {
      const ulong t = persisted[k];
      if(t == 0) continue;
      bool in_broker = false;
      for(int i = 0; i < nb; i++) if(broker[i].ticket == t) { in_broker = true; break; }
      if(in_broker) continue;

      // In the file, not in the broker: it ended while we were down. Drop it
      // from our books. It is NOT a close -- no close line is emitted, because
      // no close happened on our initiative.
      r.Add(t, GBE_RECON_GHOST, 0, 0.0, 0.0, 0.0);
      r.ghosts++;
   }

   // --- pass 3: in-flight tickets the broker never had -------------------
   for(int k = 0; k < inflight_n; k++)
   {
      const ulong t = inflight[k];
      if(t == 0) continue;
      bool in_broker = false;
      for(int i = 0; i < nb; i++) if(broker[i].ticket == t) { in_broker = true; break; }
      if(in_broker) continue;             // handled as STALE_KEPT in pass 1

      bool already_ghost = false;
      for(int k2 = 0; k2 < persisted_n; k2++)
         if(persisted[k2] == t) { already_ghost = true; break; }
      if(already_ghost) continue;         // pass 2 already dropped it

      // In flight, never persisted, and gone: the close completed.
      r.Add(t, GBE_RECON_STALE_CLOSED, 0, 0.0, 0.0, 0.0);
      r.stale_closed++;
   }

   return r;
}

// The count of positions the executor must consider open afterwards.
// = |B ∩ F| + |adopted|.  Orphans and ghosts contribute NOTHING: an orphan is
// not ours to manage, and a ghost does not exist.
int GBE_ReconOpenCount(const ReconResult &r)
{
   return r.kept + r.adopted;
}

string GBE_ReconVerdictName(const int v)
{
   switch(v)
   {
      case GBE_RECON_KEEP:         return "KEEP";
      case GBE_RECON_ADOPT:        return "ADOPT";
      case GBE_RECON_ORPHAN:       return "ORPHAN_NO_PROTECTION";
      case GBE_RECON_GHOST:        return "GHOST_DROPPED";
      case GBE_RECON_FOREIGN:      return "FOREIGN_MAGIC";
      case GBE_RECON_STALE_KEPT:   return "STALE_INFLIGHT_KEPT";
      case GBE_RECON_STALE_CLOSED: return "STALE_INFLIGHT_CLOSED";
   }
   return "UNKNOWN";
}

#endif
