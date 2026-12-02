//+------------------------------------------------------------------+
//| DecisionEngine.mqh                                               |
//| GoldBattleEngine - Decision layer (Stage C, phase 5)             |
//|                                                                  |
//| Reads TWO finished read-only views and nothing else:             |
//|   - CStoryEngine (per-level battle narratives + evidence ids)    |
//|   - ControlResult (the existing market classification)           |
//| No candles, no levels, no tracker, no event store, no terminal.  |
//|                                                                  |
//| This layer NEVER invents a trading rule. The mechanism is here;  |
//| the strategy is the owner's, and it arrives as two inputs:       |
//|   broken_policy   -> what a BROKEN story means                   |
//|   unbroken_policy -> what an UNBROKEN, still-touched story means |
//|                                                                  |
//| v2 adds two OPTIONAL constraints, both owner inputs:              |
//|   require_coherence -> the policy direction must agree with the   |
//|     level's geometry: breaking a ceiling is bullish, breaking a   |
//|     floor is bearish, a held floor is bullish, a held ceiling is  |
//|     bearish. This is the definition of resistance/support, not a  |
//|     threshold. Off = v1 behaviour (policy alone decides).        |
//|   allowed -> a hard direction filter (BOTH / BUY_ONLY / SELL_ONLY)|
//|     so a mode can never hand a disallowed direction to Risk.      |
//| With the defaults (both GBE_DEC_NO_SIGNAL) the layer produces    |
//| NOTHING: no candidate, no direction, no influence downstream.    |
//|                                                                  |
//| One decision per closed M5 bar, at most. Called AFTER the bar's  |
//| battle events have been fed and after Control's OnBar, so the    |
//| feed order of the engine is untouched.                           |
//|                                                                  |
//| Determinism: pure function of the Story snapshot, the            |
//| ControlResult and this layer's own counters. No randomness, no   |
//| clock, no dependence on slot order. A rolling state fingerprint  |
//| is mixed after every bar so live and replay can be compared.     |
//|                                                                  |
//| Hard limits (Stage C design, section 1 and 5):                   |
//|   - no order, size, stop, target or risk field exists here;      |
//|   - no EventStore write;                                         |
//|   - no CEventIdGenerator use (ids are CITED, never created);     |
//|   - no dynamic allocation on the path: one fixed result struct,  |
//|     one bounded scan over the story slots, one bounded scan over |
//|     Control's carried ids, one fixed evidence array.             |
//|   - its own GBE_DECISION_LOGIC_VERSION and its own fingerprint;  |
//|     it never enters EFAAEAF1CE71C0B0 or 6F32040EB3005BAE.        |
//+------------------------------------------------------------------+
#ifndef GBE_DECISION_ENGINE_MQH
#define GBE_DECISION_ENGINE_MQH
#include "../Core/Types.mqh"
#include "BattleCommon.mqh"
#include "StoryEngine.mqh"
#include "ControlAnalyzer.mqh"

// Must be raised whenever Decision logic changes its results.
// 1 = first version: ranking + input-driven policy + filters + evidence.
// 2 = + structural coherence gate + allowed-direction filter (two new inputs).
// 3 = suppress repeated emissions for the same active story state; carry explicit story IDs.
#define GBE_DECISION_LOGIC_VERSION 3
#define GBE_DEC_EVIDENCE            8   // capacity, not a tunable
#define GBE_DEC_REASONS            14   // number of ENUM_GBE_DEC_REASON values

// The ONLY place a direction can come from. NO_SIGNAL is inert.
enum ENUM_GBE_DEC_POLICY
{
   GBE_DEC_NO_SIGNAL = 0,
   GBE_DEC_BUY       = 1,
   GBE_DEC_SELL      = -1
};

// Hard direction filter. BOTH = no constraint (v1 behaviour).
// The owner asks for "BUY only" modes with this, never with a special case.
enum ENUM_GBE_DEC_ALLOWED_DIR
{
   GBE_DEC_ALLOW_BOTH      =  0,   // no constraint (v1 behaviour)
   GBE_DEC_ALLOW_BUY_ONLY  =  1,   // a SELL candidate is never handed to Risk
   GBE_DEC_ALLOW_SELL_ONLY = -1    // a BUY candidate is never handed to Risk
};

// Diagnostic only: names the branch a bar took. Never an event, never upstream.
enum ENUM_GBE_DEC_REASON
{
   GBE_DEC_R_NONE            = 0,
   GBE_DEC_R_DISABLED        = 1,
   GBE_DEC_R_NO_POLICY       = 2,
   GBE_DEC_R_NO_STORY        = 3,
   GBE_DEC_R_STORY_TOO_YOUNG = 4,
   GBE_DEC_R_CONTROL_CONFLICT= 5,
   GBE_DEC_R_COOLDOWN        = 6,
   GBE_DEC_R_CAPACITY        = 7,
   GBE_DEC_R_POLICY_BROKEN   = 8,   // policy consulted for a broken story
   GBE_DEC_R_POLICY_UNBROKEN = 9,   // policy consulted for an unbroken story
   GBE_DEC_R_INCOHERENT        = 10,  // policy direction contradicts the level's geometry
   GBE_DEC_R_DIRECTION_BLOCKED = 11, // resolved direction is not allowed in this mode
   GBE_DEC_R_DUPLICATE_SETUP   = 12, // same active story state already emitted this session
   GBE_DEC_R_SETUP_ID_UNKNOWN  = 13  // no stable source event ID: refuse the candidate
};

struct DecisionParams
{
   bool                 enabled;
   ENUM_GBE_DEC_POLICY  broken_policy;
   ENUM_GBE_DEC_POLICY  unbroken_policy;
   bool                 require_control;   // true = Control must agree (veto only)
   int                  min_story_events;  // >= 1
   int                  max_candidates;    // >= 0, 0 = mute; we report at most one per bar
   int                  cooldown_bars;     // >= 0, 0 = no cooldown
   bool                 require_coherence; // v2: policy must agree with the level's geometry
   ENUM_GBE_DEC_ALLOWED_DIR allowed;       // v2: hard direction filter

   void Reset()
   {
      enabled = false;
      broken_policy = GBE_DEC_NO_SIGNAL;
      unbroken_policy = GBE_DEC_NO_SIGNAL;
      require_control = false;
      min_story_events = 0;
      max_candidates = 0;
      cooldown_bars = 0;
      require_coherence = false;             // Reset() is inert; the caller opts in
      allowed = GBE_DEC_ALLOW_BOTH;
   }
   bool Valid() const
   {
      if(!(min_story_events >= 1)) return false;
      if(!(max_candidates >= 0)) return false;   // 0 = valid but mute (reports nothing)
      if(!(cooldown_bars >= 0)) return false;
      if(allowed != GBE_DEC_ALLOW_BOTH && allowed != GBE_DEC_ALLOW_BUY_ONLY &&
         allowed != GBE_DEC_ALLOW_SELL_ONLY) return false;
      if(broken_policy != GBE_DEC_NO_SIGNAL && broken_policy != GBE_DEC_BUY && broken_policy != GBE_DEC_SELL) return false;
      if(unbroken_policy != GBE_DEC_NO_SIGNAL && unbroken_policy != GBE_DEC_BUY && unbroken_policy != GBE_DEC_SELL) return false;
      return true;
   }
};

struct DecisionResult
{
   bool              has_setup;
   ENUM_GBE_DECISION decision;       // WATCH / BUY / SELL (existing Types.mqh enum)
   ENUM_TIMEFRAMES   tf;
   int               kind;
   double            price;
   datetime          bar_time;
   datetime          story_first_time;
   datetime          story_last_time;
   ulong             story_first_id;
   ulong             story_last_id;
   int               story_events;
   int               story_breaks;
   int               story_rejections;
   int               story_defenses;   // v2: copied for diagnostics (never a threshold)
   int               structural_dir;   // v2: +1 bullish / -1 bearish / 0 unknown (geometry of the level)
   bool              story_broken;
   ENUM_GBE_CONTROL  control;        // copied, never used as a threshold
   double            control_score;  // copied verbatim
   int               reason;         // ENUM_GBE_DEC_REASON
   int               evidence_count;
   ulong             evidence[GBE_DEC_EVIDENCE];

   void Reset()
   {
      has_setup = false;
      decision = GBE_WATCH;
      tf = PERIOD_CURRENT;
      kind = 0;
      price = 0.0;
      bar_time = 0;
      story_first_time = 0;
      story_last_time = 0;
      story_first_id = 0;
      story_last_id = 0;
      story_events = 0;
      story_breaks = 0;
      story_rejections = 0;
      story_defenses = 0;
      structural_dir = 0;
      story_broken = false;
      control = GBE_CONTROL_CONTESTED;
      control_score = 0.0;
      reason = GBE_DEC_R_NONE;
      evidence_count = 0;
      ArrayInitialize(evidence, 0);
   }
};

class CDecisionEngine
{
private:
   DecisionParams m_p;
   DecisionResult m_result;
   long           m_bars;
   long           m_setups;
   long           m_buy;
   long           m_sell;
   long           m_reason[GBE_DEC_REASONS];
   long           m_last_setup_bar;   // -1 = none yet
   // Per active StoryEngine slot: state bit 0=UNBROKEN emitted, bit 1=BROKEN emitted.
   // Story first_id changes when a slot is reused, resetting the state mask.
   ulong          m_setup_first_id[GBE_STORY_MAX_ACTIVE];
   uchar          m_setup_state_mask[GBE_STORY_MAX_ACTIVE];
   ulong          m_fp;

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

   // Strict total order, independent of slot order:
   // newest last_time first, then top-down timeframe, then resistance before
   // support, then the lower price. The (tf,kind,price) key is unique among
   // active stories, so this never ties.
   bool Better(const StoryBattle &a, const StoryBattle &b) const
   {
      if(a.last_time != b.last_time) return (a.last_time > b.last_time);
      const int ia = TfIndex(a.tf), ib = TfIndex(b.tf);
      if(ia != ib) return (ia < ib);
      if(a.kind != b.kind) return (a.kind > b.kind);
      return (a.price < b.price);
   }

   // The geometry of a level, not a threshold:
   //   resistance broken  -> price went up through a ceiling -> +1 (bullish)
   //   support    held    -> a floor held                      -> +1 (bullish)
   //   support    broken  -> price went down through a floor    -> -1 (bearish)
   //   resistance held    -> a ceiling held                    -> -1 (bearish)
   // 0 = the kind cannot be derived, so no structural claim is made.
   int StructuralDir(const int kind, const bool broken) const
   {
      if(kind == GBE_LEVEL_RESISTANCE) return broken ? 1 : -1;
      if(kind == GBE_LEVEL_SUPPORT)    return broken ? -1 : 1;
      return 0;
   }

   void MixU(const ulong v)
   {
      m_fp ^= v;
      m_fp *= (ulong)1099511628211;
   }

   void MixBar()
   {
      MixU((ulong)(uint)GBE_DECISION_LOGIC_VERSION);
      MixU(m_result.has_setup ? (ulong)1 : (ulong)0);
      MixU((ulong)(uint)(m_result.decision + 1));
      MixU((ulong)(uint)m_result.reason);
      MixU((ulong)(uint)(TfIndex(m_result.tf) + 1));
      MixU((ulong)(uint)(m_result.kind + 2));
      MixU(m_result.story_first_id);
      MixU(m_result.story_last_id);
      MixU(m_result.story_broken ? (ulong)1 : (ulong)0);
      MixU((ulong)m_setups);
      MixU((ulong)m_bars);
   }

   void ResetHash()
   {
      m_fp = (((ulong)0xCBF29CE4) << 32) | (ulong)0x84222325;   // FNV-1a 64 basis
      MixU((ulong)(uint)GBE_DECISION_LOGIC_VERSION);
      MixU((ulong)(uint)m_p.min_story_events);
      MixU((ulong)(uint)m_p.max_candidates);
      MixU((ulong)(uint)m_p.cooldown_bars);
      MixU(m_p.require_control ? (ulong)1 : (ulong)0);
      MixU((ulong)(uint)(m_p.allowed + 2));   // -1/0/+1 -> 1/2/3 (no negative cast)
      MixU(m_p.require_coherence ? (ulong)1 : (ulong)0);
   }

   void AddEvidence(ulong &ev[], int &n, const ulong id)
   {
      if(id == 0 || n >= GBE_DEC_EVIDENCE) return;
      for(int i = 0; i < n; i++) if(ev[i] == id) return;   // no duplicates
      ev[n++] = id;
   }

   // Ascending id order, fixed array only (ids grow with time).
   void SortEvidence(ulong &ev[], const int n)
   {
      for(int i = 1; i < n; i++)
      {
         const ulong v = ev[i];
         int j = i - 1;
         while(j >= 0 && ev[j] > v)
         {
            ev[j + 1] = ev[j];
            j--;
         }
         ev[j + 1] = v;
      }
   }

   void EndBar(const int reason)
   {
      m_result.has_setup = false;
      m_result.decision = GBE_WATCH;
      m_result.reason = reason;
      m_reason[reason]++;
      MixBar();
   }

public:
   CDecisionEngine() { m_p.Reset(); Reset(); }

   bool Init(const DecisionParams &p)
   {
      if(!p.Valid()) return false;
      m_p = p;
      Reset();
      return true;
   }

   void Reset()
   {
      m_result.Reset();
      m_bars = 0;
      m_setups = 0;
      m_buy = 0;
      m_sell = 0;
      ArrayInitialize(m_reason, 0);
      m_last_setup_bar = -1;
      ArrayInitialize(m_setup_first_id, 0);
      ArrayInitialize(m_setup_state_mask, 0);
      ResetHash();
   }

   // One call per closed M5 bar, after the bar's events reached Story and
   // after Control's OnBar for that bar.
   void OnBar(const datetime bar_time, CStoryEngine &story, const ControlResult &ctrl)
   {
      m_bars++;
      m_result.Reset();
      m_result.bar_time = bar_time;
      m_result.control = ctrl.control;
      m_result.control_score = ctrl.score;

      if(!m_p.enabled)                     { EndBar(GBE_DEC_R_DISABLED);  return; }
      if(m_p.broken_policy == GBE_DEC_NO_SIGNAL &&
         m_p.unbroken_policy == GBE_DEC_NO_SIGNAL) { EndBar(GBE_DEC_R_NO_POLICY); return; }

      // --- candidate scan: bounded by capacity, no allocation, no slot-order bias
      StoryBattle best;
      best.Reset();
      int best_slot = -1;
      bool have = false;
      for(int i = 0; i < story.Capacity(); i++)
      {
         StoryBattle c;
         c.Reset();
         if(!story.At(i, c)) continue;
         if(!have || Better(c, best)) { best = c; best_slot = i; have = true; }
      }
      if(!have)                            { EndBar(GBE_DEC_R_NO_STORY); return; }

      m_result.story_first_time = best.first_time;
      m_result.story_last_time = best.last_time;
      m_result.story_first_id = best.first_id;
      m_result.story_last_id = best.last_id;
      m_result.story_events = best.events;
      m_result.story_breaks = best.breaks;
      m_result.story_rejections = best.rejections;
      m_result.story_defenses = best.defenses;
      m_result.structural_dir = StructuralDir(best.kind, best.broken);
      m_result.story_broken = best.broken;
      m_result.tf = best.tf;
      m_result.kind = best.kind;
      m_result.price = best.price;

      if(best.events < m_p.min_story_events) { EndBar(GBE_DEC_R_STORY_TOO_YOUNG); return; }

      if(m_p.cooldown_bars > 0 && m_last_setup_bar >= 0 &&
         (m_bars - 1 - m_last_setup_bar) < (long)m_p.cooldown_bars)
      { EndBar(GBE_DEC_R_COOLDOWN); return; }

      // --- the only source of a direction: the owner's policy for this state
      const ENUM_GBE_DEC_POLICY pol = best.broken ? m_p.broken_policy : m_p.unbroken_policy;
      const int pol_reason = best.broken ? GBE_DEC_R_POLICY_BROKEN : GBE_DEC_R_POLICY_UNBROKEN;
      if(pol == GBE_DEC_NO_SIGNAL)         { EndBar(pol_reason); return; }

      // v2: the policy may not contradict the level it is applied to. A broken
      // support is a bearish structure; calling it BUY is not a strategy choice,
      // it is a contradiction. Off = the owner keeps v1 behaviour explicitly.
      if(m_p.require_coherence)
      {
         const int sdir = m_result.structural_dir;
         if(sdir != 0)
         {
            const int pdir = (pol == GBE_DEC_BUY) ? 1 : -1;
            if(pdir != sdir)               { EndBar(GBE_DEC_R_INCOHERENT); return; }
         }
      }

      // v2: owner constraint. A disallowed direction never reaches Risk, and it
      // is rejected here, with its own reason, not deep inside another layer.
      if(m_p.allowed != GBE_DEC_ALLOW_BOTH)
      {
         const bool want_buy = (m_p.allowed == GBE_DEC_ALLOW_BUY_ONLY);
         if(want_buy != (pol == GBE_DEC_BUY)) { EndBar(GBE_DEC_R_DIRECTION_BLOCKED); return; }
      }

      if(m_p.require_control)
      {
         const bool agree = (pol == GBE_DEC_BUY  && ctrl.control == GBE_CONTROL_BUYERS) ||
                            (pol == GBE_DEC_SELL && ctrl.control == GBE_CONTROL_SELLERS);
         if(!agree)                        { EndBar(GBE_DEC_R_CONTROL_CONFLICT); return; }
      }

      if(best_slot < 0 || best_slot >= GBE_STORY_MAX_ACTIVE || best.first_id == 0)
                                             { EndBar(GBE_DEC_R_SETUP_ID_UNKNOWN); return; }
      const uchar state_bit = best.broken ? (uchar)2 : (uchar)1;
      const uchar prior_states = (m_setup_first_id[best_slot] == best.first_id)
                                 ? m_setup_state_mask[best_slot] : (uchar)0;
      if((prior_states & state_bit) != 0)    { EndBar(GBE_DEC_R_DUPLICATE_SETUP); return; }
      if(m_p.max_candidates < 1)             { EndBar(GBE_DEC_R_CAPACITY); return; }   // 0 = muted by config

      // --- a candidate exists
      m_result.has_setup = true;
      m_result.decision = (pol == GBE_DEC_BUY) ? GBE_BUY : GBE_SELL;
      m_result.reason = pol_reason;
      m_reason[pol_reason]++;
      m_setups++;
      if(m_result.decision == GBE_BUY) m_buy++; else m_sell++;
      m_last_setup_bar = m_bars - 1;
      if(m_setup_first_id[best_slot] != best.first_id)
      {
         m_setup_first_id[best_slot] = best.first_id;
         m_setup_state_mask[best_slot] = 0;
      }
      m_setup_state_mask[best_slot] |= state_bit;

      // --- evidence: the story's boundary ids plus Control's carried ids
      ulong ev[GBE_DEC_EVIDENCE];
      ArrayInitialize(ev, 0);
      int n = 0;
      AddEvidence(ev, n, best.first_id);
      AddEvidence(ev, n, best.last_id);
      for(int k = 0; k < ctrl.ids_count && n < GBE_DEC_EVIDENCE; k++)
         AddEvidence(ev, n, ctrl.ids[k]);
      SortEvidence(ev, n);
      for(int k = 0; k < GBE_DEC_EVIDENCE; k++) m_result.evidence[k] = ev[k];
      m_result.evidence_count = n;

      MixBar();
   }

   DecisionResult Result() const { return m_result; }
   ulong Fp() const { return m_fp; }
   long  Bars() const { return m_bars; }
   long  Setups() const { return m_setups; }
   long  Buys() const { return m_buy; }
   long  Sells() const { return m_sell; }
   long  ReasonCount(const int r) const
   {
      if(r < 0 || r >= GBE_DEC_REASONS) return 0;
      return m_reason[r];
   }
};

#endif
