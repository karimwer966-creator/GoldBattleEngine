#property script_show_inputs
#include "../Core/Types.mqh"
#include "../Intelligence/BattleCommon.mqh"
#include "../Risk/RiskTypes.mqh"
#include "../Execution/ExecTypes.mqh"
#include "../Execution/Gateway.mqh"
#include "../Execution/RealGateway.mqh"
#include "TestFramework.mqh"

// Phase 5 — G6: real send is blocked without the production preset.
//
// WRITTEN, UNEXECUTED. No MQL5 toolchain exists in the authoring environment.
//
// IMPORTANT SCOPE NOTE. Preflight() is the gate stack, and it is read-only: it
// inspects the terminal's connection/trade flags but never sends. That makes it
// the one part of CRealGateway that CAN be reasoned about statically. However,
// the LAST group of Preflight checks (terminal connected, MQL_TRADE_ALLOWED,
// account trade mode, server name) reads the live terminal and cannot pass in a
// script that is not attached to a broker. So:
//
//   * The first four gates (lock, owner switch, demo-only, magic) are asserted
//     directly here, because they depend only on Config().
//   * The account/server gates are NOT asserted; they are noted as reachable
//     only in a real terminal.
//
// This file therefore proves the ORDER and the REASON CODES of the first four
// gates. It does not prove a full preflight succeeds. Nothing here executes
// against a running EA.

void Cfg(CRealGateway &g, const bool release_lock, const bool allow_real,
         const bool demo_only, const ulong magic)
{
   g.Config(release_lock, allow_real, demo_only, "XAUUSD", magic);
}

// ---------------------------------------------------------------------------
// T1. demo_only = true: the demo policy is mandatory, so a real send is
//     impossible even with the lock open and the owner switch on.
// ---------------------------------------------------------------------------
void Test1DemoOnlyOn()
{
   Print("-- G6/T1: demo_only=true refuses a real send");

   CRealGateway g;
   Cfg(g, true, true, true, GBE_REQUIRED_MAGIC);

   string detail;
   const int why = g.Preflight(detail);
   CHECK(why == GBE_EXEC_R_NOT_DEMO);
   CHECK(StringLen(detail) > 0);          // a named reason, not a bare code
}

// ---------------------------------------------------------------------------
// T2. allow_real_send = false: the owner switch is off.
// ---------------------------------------------------------------------------
void Test2AllowRealOff()
{
   Print("-- G6/T2: allow_real_send=false refuses with REAL_SEND_LOCKED");

   CRealGateway g;
   Cfg(g, true, false, false, GBE_REQUIRED_MAGIC);

   string detail;
   const int why = g.Preflight(detail);
   CHECK(why == GBE_EXEC_R_REAL_SEND_LOCKED);
   CHECK(StringFind(detail, "allow") >= 0 || StringFind(detail, "switch") >= 0);
}

// ---------------------------------------------------------------------------
// T3. release_lock = false: the hard lock is closed. This is checked FIRST.
// ---------------------------------------------------------------------------
void Test3ReleaseLockOff()
{
   Print("-- G6/T3: release_lock=false refuses with REAL_SEND_LOCKED");

   CRealGateway g;
   Cfg(g, false, true, false, GBE_REQUIRED_MAGIC);

   string detail;
   const int why = g.Preflight(detail);
   CHECK(why == GBE_EXEC_R_REAL_SEND_LOCKED);
   CHECK(StringFind(detail, "release lock") >= 0);
}

// ---------------------------------------------------------------------------
// T4. All three gates open: this is the ONLY path past the first group.
// ---------------------------------------------------------------------------
void Test4AllThreeTrue()
{
   Print("-- G6/T4: all three open with the required magic passes the first group");

   CRealGateway g;
   Cfg(g, true, true, false, GBE_REQUIRED_MAGIC);

   string detail;
   const int why = g.Preflight(detail);

   // The first four gates are now satisfied. Whatever comes back must NOT be one
   // of them -- if it is, a gate did not open.
   CHECK(why != GBE_EXEC_R_REAL_SEND_LOCKED);
   CHECK(why != GBE_EXEC_R_NOT_DEMO);
   CHECK(why != GBE_EXEC_R_SYMBOL_TRADE_DISABLED);
   CHECK(why != GBE_EXEC_R_NOT_CONFIGURED);
   CHECK(why != GBE_EXEC_R_BAD_INTENT);

   // In this environment there is no terminal, so the account/server gates are
   // the ones that stop it. That is the correct behaviour, and it is recorded
   // rather than asserted as a pass.
   PrintFormat("   G6/T4 probe: first group open, Preflight returns %d (%s). "
               "Expected a terminal-state gate here because no broker is attached.",
               why, StringLen(detail) > 0 ? detail : "no detail");
}

// ---------------------------------------------------------------------------
// T5. Production preset + kill switch: refused before anything else.
// ---------------------------------------------------------------------------
// The kill switch lives on ExecParams, not on the gateway, so it is asserted on
// the executor: it must refuse on the FIRST gate, ahead of the orphan block and
// well ahead of any send.
void Test5KillSwitch()
{
   Print("-- G6/T5: kill_switch=true refuses everything, first gate");

   ExecParams p;
   p.Reset();
   p.enabled = true;
   p.gateway = GBE_GW_REAL;
   p.max_open = 1;
   p.timeout_bars = 12;
   p.kill_switch = true;
   p.allow_real_send = true;
   p.release_lock = true;
   p.demo_only = false;

   CTradeExecutor x;
   CHECK(x.Init(p));
   // No speculative accessor here: an assertion that can never fail ("|| true")
   // is not an assertion. The kill switch is proven by the gate below.

   CRealGateway g;
   Cfg(g, true, true, false, GBE_REQUIRED_MAGIC);

   RiskResult ok;
   ok.Reset();
   ok.approved = true;
   ok.direction = GBE_BUY;
   ok.volume = 0.10;
   ok.price = 2000.0;
   ok.sl_price = 1990.0;
   ok.tp_price = 2020.0;
   ok.evidence_count = 0;

   // A real intent must be refused by the kill switch, not by MAX_OPEN, not by
   // the gateway, and with zero sends.
   for(int i = 0; i < 3; i++)
   {
      x.OnBar(ok, g, 1, 2000.0, 2020.0);
      CHECK(x.LastReason() == GBE_EXEC_R_KILL_SWITCH);
   }
   CHECK(x.Intents() == 0);
}

// ---------------------------------------------------------------------------
// T6. Magic other than 20261201: refused. This is the Q19 hole, closed.
// ---------------------------------------------------------------------------
void Test6WrongMagic()
{
   Print("-- G6/T6: a magic other than 20261201 is refused (Q19)");

   // magic 0: not configured.
   {
      CRealGateway g;
      Cfg(g, true, true, false, 0);
      string detail;
      const int why = g.Preflight(detail);
      CHECK(why == GBE_EXEC_R_NOT_CONFIGURED);
   }
   // A plausible but wrong magic -- the case that used to pass every gate.
   {
      CRealGateway g;
      Cfg(g, true, true, false, 20261202UL);
      string detail;
      const int why = g.Preflight(detail);
      CHECK(why == GBE_EXEC_R_BAD_INTENT);
      CHECK(StringFind(detail, "20261201") >= 0);   // the message names the requirement
   }
   // Another instance's magic.
   {
      CRealGateway g;
      Cfg(g, true, true, false, 12345678UL);
      string detail;
      CHECK(g.Preflight(detail) == GBE_EXEC_R_BAD_INTENT);
   }
   // And the required value is NOT refused for being a magic.
   {
      CRealGateway g;
      Cfg(g, true, true, true, GBE_REQUIRED_MAGIC);   // demo_only on
      string detail;
      const int why = g.Preflight(detail);
      CHECK(why != GBE_EXEC_R_NOT_CONFIGURED);
      CHECK(why != GBE_EXEC_R_BAD_INTENT);
   }
}

// ---------------------------------------------------------------------------
// T7. Gate ORDER: the lock is checked before the account, and demo-only before
//     the symbol, so the first closed gate is the one reported.
// ---------------------------------------------------------------------------
void Test7GateOrder()
{
   Print("-- G6/T7: the first closed gate is the one reported");

   // All three closed: the release lock wins.
   { CRealGateway g; Cfg(g, false, false, true, 0);
     string d; CHECK(g.Preflight(d) == GBE_EXEC_R_REAL_SEND_LOCKED); }

   // Lock open, owner switch closed: still REAL_SEND_LOCKED.
   { CRealGateway g; Cfg(g, true, false, true, 0);
     string d; CHECK(g.Preflight(d) == GBE_EXEC_R_REAL_SEND_LOCKED); }

   // Both open, demo-only closed: NOT_DEMO beats the magic check.
   { CRealGateway g; Cfg(g, true, true, true, 0);
     string d; CHECK(g.Preflight(d) == GBE_EXEC_R_NOT_DEMO); }

   // All three open, wrong magic: the magic check is reached.
   { CRealGateway g; Cfg(g, true, true, false, 20261202UL);
     string d; CHECK(g.Preflight(d) == GBE_EXEC_R_BAD_INTENT); }
}

void OnStart()
{
   g_tests_run = 0; g_tests_failed = 0;
   Print("=== TestG6Guard (Phase 5 — G6) ===");
   Print("=== WRITTEN-UNEXECUTED in the authoring environment: no MQL5 toolchain ===");
   Print("=== T4/T5 probe terminal state; only the first four gate groups are asserted ===");
   Test1DemoOnlyOn();
   Test2AllowRealOff();
   Test3ReleaseLockOff();
   Test4AllThreeTrue();
   Test5KillSwitch();
   Test6WrongMagic();
   Test7GateOrder();
   GBE_Summary();
}
