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

// Where an adopted position's bar anchor came from. Declared BEFORE the structs
// that use it: MQL5 needs a type to exist before it appears in a default argument
// or a cast. This enum originally sat ~100 lines below ReconItem::Reset() and
// ReconResult::Add(), which is why the compiler reported "undeclared identifier
// 'GBE_ANCHOR_FALLBACK'" at :93 instead of a plain syntax error.

// Where an adopted position's bar anchor came from. Declared BEFORE the structs
// that use it: MQL5 needs a type to exist before it appears in a default argument
// or a cast. It originally sat ~40 lines below ReconItem::Reset() and
// ReconResult::Add(), which is why the compiler reported "undeclared identifier
// 'GBE_ANCHOR_FALLBACK'" at :93 instead of a plain syntax error.
enum ENUM_GBE_ANCHOR_SOURCE
{
   GBE_ANCHOR_EXACT    = 0,
   GBE_ANCHOR_CLAMPED  = 1,
   GBE_ANCHOR_FALLBACK = 2
};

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
   long   open_bar;     // B1: bar index derived from POSITION_TIME, or the
                        // recovery bar when it could not be dated
   int    anchor_source;// ENUM_GBE_ANCHOR_SOURCE, for the adoption log

   void Reset()
   {
      ticket = 0; direction = 0; sl = 0.0; tp = 0.0;
      volume = 0.0; magic = 0; symbol = ""; open_bar = -1;
      anchor_source = (int)GBE_ANCHOR_FALLBACK;
   }
};

enum ENUM_GBE_RECON_VERDICT
{
   GBE_RECON_KEEP      = 0,   // in broker AND in file: normal, restore SL/TP from broker
   GBE_RECON_ADOPT     = 1,   // broker only, has protection: adopt
   GBE_RECON_ORPHAN    = 2,   // broker only, NO protection: block all new intents
   GBE_RECON_GHOST     = 3,   // file only: the position is gone, drop it
   GBE_RECON_FOREIGN   = 4    // broker, wrong magic/symbol: warn, never touch
};

struct ReconItem
{
   ulong  ticket;
   int    verdict;
   int    direction;
   double sl;
   double tp;
   double volume;
   long   open_bar;      // B1: what the executor should age from
   int    anchor_source;

   void Reset()
   {
      ticket = 0; verdict = 0; direction = 0; sl = 0.0; tp = 0.0; volume = 0.0;
      open_bar = -1; anchor_source = (int)GBE_ANCHOR_FALLBACK;
   }
};

struct ReconResult
{
   ReconItem items[];
   int  kept;
   int  adopted;
   int  orphans;
   int  ghosts;
   int  foreign;
   bool orphan_blocking;      // ALL new intents must be refused
   long floor_bar;            // max(file floor, newest open_bar seen)

   void Reset()
   {
      ArrayResize(items, 0);
      kept = 0; adopted = 0; orphans = 0; ghosts = 0;
      foreign = 0;
      orphan_blocking = false;
      floor_bar = -1;
   }

   void Add(const ulong ticket, const int verdict, const int dir,
            const double sl, const double tp, const double vol,
            const long open_bar = -1, const int anchor = GBE_ANCHOR_FALLBACK)
   {
      ReconItem it;
      it.Reset();
      it.ticket = ticket; it.verdict = verdict; it.direction = dir;
      it.sl = sl; it.tp = tp; it.volume = vol;
      it.open_bar = open_bar; it.anchor_source = anchor;
      const int n = ArraySize(items);
      ArrayResize(items, n + 1);
      items[n] = it;
   }
};

// ---------------------------------------------------------------------------
// B1: what bar a broker position was opened on.
//
// A broker reports POSITION_TIME (a server datetime), not a bar index. The
// executor's timeout is measured in BARS, so without this every recovered
// position had no anchor at all and could never time out -- which reproduces
// F-02 on the live path: one distant-SL position holds the only max_open slot
// forever.
//
// Returns the bar index to use, and reports HOW it was derived so the log can
// distinguish a real measurement from a fallback.
//
//   GBE_ANCHOR_EXACT      POSITION_TIME is usable and falls inside history
//   GBE_ANCHOR_CLAMPED    POSITION_TIME is in the future (clock skew) -> now
//   GBE_ANCHOR_FALLBACK   POSITION_TIME is 0, history is too shallow, or the bar
//                         could not be found -> age from recovery time
//
// The fallback is deliberately "age from recovery", not "never age": a position
// we cannot date must still be closable, or it blocks the slot forever. It is
// also deliberately NOT "age from zero": that would close a fresh position
// immediately.
// ---------------------------------------------------------------------------

string GBE_AnchorSourceName(const ENUM_GBE_ANCHOR_SOURCE src)
{
   switch(src)
   {
      case GBE_ANCHOR_EXACT:   return "POSITION_TIME";
      case GBE_ANCHOR_CLAMPED: return "POSITION_TIME_CLAMPED";
      case GBE_ANCHOR_FALLBACK:return "RECOVERY_FALLBACK";
   }
   return "RECOVERY_FALLBACK";
}

// Pure decision: given the three facts, which source applies?
// Kept separate from the terminal call so it can be tested without a terminal.
ENUM_GBE_ANCHOR_SOURCE GBE_AnchorSourceOf(const datetime pos_time,
                                          const datetime now,
                                          const int shift)
{
   if(pos_time <= 0)          return GBE_ANCHOR_FALLBACK;   // broker sent nothing
   if(pos_time > now)         return GBE_ANCHOR_CLAMPED;    // clock skew: future
   if(shift < 0)              return GBE_ANCHOR_FALLBACK;   // not in history
   return GBE_ANCHOR_EXACT;
}

// The bar index the executor should age from.
//   current_bar : the bar index the executor is at, right now
//   shift       : iBarShift() result, or -1 when unavailable
//   pos_time, now : as above
// A CLAMPED position ages from now; a FALLBACK position ages from recovery.
// Both mean "age == 0 at recovery", so a position we cannot date gets one full
// timeout window from the moment we noticed it, never less.
long GBE_ComputeOpenBar(const datetime pos_time, const datetime now,
                        const int shift, const long current_bar)
{
   if(GBE_AnchorSourceOf(pos_time, now, shift) != GBE_ANCHOR_EXACT)
      return current_bar;                     // age from recovery
   if(shift == 0)        return current_bar;
   return current_bar - (long)shift;
}

// ---------------------------------------------------------------------------
// The reconciliation itself. PURE: no terminal, no file, no clock.
//
// Inputs
//   expected_magic, expected_symbol : identity of OUR orders
//   broker[]        : the snapshot (set B)
//   persisted[]     : tickets from the state file (set F)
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
// B2 (Option A): the in-flight set is NOT an input. A close lives at most
// close_confirm_bars (= timeout_bars) bars, and that window cannot span a
// restart in a way this code could observe: m_close_in_flight is not persisted,
// so every ticket would arrive here as an empty set and the two "stale in flight"
// verdicts could never fire. They were deleted rather than persisted, because a
// position that survives a restart is already covered -- the broker still has it
// (KEEP/ADOPT) or it does not (GHOST).
ReconResult GBE_Reconcile(const ulong expected_magic, const string expected_symbol,
                          const BrokerPosition &broker[],
                          const ulong &persisted[], const int persisted_n,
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
         r.Add(b.ticket, GBE_RECON_FOREIGN, b.direction, b.sl, b.tp, b.volume,
               b.open_bar, b.anchor_source);
         r.foreign++;
         continue;
      }

      if(b.open_bar > r.floor_bar) r.floor_bar = b.open_bar;

      // Is this ticket also in the persisted set?
      bool in_file = false;
      for(int k = 0; k < persisted_n; k++)
         if(persisted[k] == b.ticket) { in_file = true; break; }

      if(in_file)
      {
         // KEEP: both sides agree it exists. SL/TP come from the BROKER -- the
         // file's copy is only a belief, the broker's is the fact, and a human
         // may have moved the stop while we were down.
         r.Add(b.ticket, GBE_RECON_KEEP, b.direction, b.sl, b.tp, b.volume,
               b.open_bar, b.anchor_source);
         r.kept++;
         continue;
      }

      // In the broker, not in the file: an ORPHAN. Adopt only with protection.
      if(b.sl != 0.0 && b.tp != 0.0)
      {
         r.Add(b.ticket, GBE_RECON_ADOPT, b.direction, b.sl, b.tp, b.volume,
               b.open_bar, b.anchor_source);
         r.adopted++;
      }
      else
      {
         // No SL/TP: indistinguishable from a foreign position, and we do not
         // own its history. Do NOT set protection unilaterally and do NOT adopt.
         r.Add(b.ticket, GBE_RECON_ORPHAN, b.direction, b.sl, b.tp, b.volume,
               b.open_bar, b.anchor_source);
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
   }
   return "UNKNOWN";
}

#endif
