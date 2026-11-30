#property script_show_inputs
#include "../Core/Types.mqh"
#include "../Intelligence/BattleCommon.mqh"
#include "../Risk/RiskTypes.mqh"
#include "../Risk/RiskManager.mqh"
#include "../Execution/ExecTypes.mqh"
#include "../Execution/Gateway.mqh"
#include "../Execution/TradeExecutor.mqh"
#include "TestFramework.mqh"

// Micro-benchmark of the bar path added by Stage D/E (risk + execution).
// It measures only work that runs once per closed bar; it asserts the run
// completed, not a speed number (the number is machine dependent).

const int PERF_BARS = 50000;

void PerfSpec(SymbolSpec &s)
{
   s.Reset();
   s.point = 0.01;
   s.tick_size = 0.01;
   s.tick_value = 1.0;
   s.contract_size = 100.0;
   s.volume_min = 0.01;
   s.volume_max = 100.0;
   s.volume_step = 0.01;
   s.digits = 2;
   s.stops_level = 0;
   s.freeze_level = 0;
   s.spread_points = 20.0;
   s.valid = true;
}

void PerfRequest(RiskRequest &q, const int i)
{
   q.Reset();
   q.has_candidate = true;
   q.direction = ((i % 2) == 0) ? GBE_BUY : GBE_SELL;
   q.tf = PERIOD_H1;
   q.kind = GBE_LEVEL_RESISTANCE;
   q.price = 2000.0 + (double)(i % 7);
   q.level_price = q.price;
   q.bar_time = D'2025.01.06 00:00' + i * 300;
   q.evidence_count = 2;
   q.evidence[0] = 101;
   q.evidence[1] = 109;
   q.story_first_id = 101;
   q.story_last_id = 109;
}

void OnStart()
{
   g_tests_run = 0;
   g_tests_failed = 0;

   SymbolSpec spec;
   PerfSpec(spec);
   AccountSnapshot acct;
   acct.Reset();
   acct.equity = 10000.0;
   acct.balance = 10000.0;
   acct.margin_free = 10000.0;
   acct.open_positions = 0;
   acct.open_risk_money = 0.0;
   acct.server_time = D'2025.01.06 00:00';

   RiskParams rp;
   rp.Reset();
   rp.enabled = true;
   rp.volume_lots = 0.10;
   rp.sl_points = 100;
   rp.tp_points = 0;
   rp.max_risk_money = 50.0;
   rp.max_positions = 1000;
   rp.max_margin_pct = 0.0;
   rp.dup_window_bars = 0;
   rp.cooldown_bars = 0;
   CRiskManager risk;
   CHECK(risk.Init(rp));

   ExecParams xp;
   xp.Reset();
   xp.enabled = true;
   xp.gateway = GBE_GW_DRYRUN;
   xp.max_open = 100000;
   xp.timeout_bars = 5;
   xp.dedup_bars = 0;
   CTradeExecutor ex;
   CHECK(ex.Init(xp));
   CDryRunGateway gw;

   // ---- risk only ----
   const ulong t0 = GetMicrosecondCount();
   for(int i = 0; i < PERF_BARS; i++)
   {
      RiskRequest q;
      PerfRequest(q, i);
      risk.Evaluate(q, spec, acct);
   }
   const ulong risk_us = GetMicrosecondCount() - t0;

   // ---- risk + executor ----
   const ulong t1 = GetMicrosecondCount();
   for(int i = 0; i < PERF_BARS; i++)
   {
      RiskRequest q;
      PerfRequest(q, i + 1);
      risk.Evaluate(q, spec, acct);
      RiskResult rr = risk.Result();
      ex.OnBar(rr, gw, 99);
      Transaction t;
      if(ex.JournalAt(0, t) && t.state == GBE_TXN_FILLED)
      {
         GatewayAck ack;
         ack.Reset();
         gw.Cancel(t.ticket, ack);
      }
   }
   const ulong both_us = GetMicrosecondCount() - t1;

   CHECK(risk.Bars() == (long)(2 * PERF_BARS));
   CHECK(ex.Bars() == PERF_BARS);
   // One fill per bar is expected and still holds: the dry-run gateway fills at
   // submit time, the test cancels that ticket at the gateway, and the registry
   // releases the reconciled fill on the next bar's release sweep - so nothing
   // accumulates and MAX_OPEN never blocks. This checks the whole path, registry
   // included, at 50 000 bars, not the gateway alone.
   CHECK(ex.Filled() == PERF_BARS);
   CHECK(ex.RegistryFullRefusals() == 0);        // the registry never ran out
   CHECK(ex.RegistryReleased() >= (long)(PERF_BARS - 2));
   CHECK(ex.RegistryCount() <= 1);               // no leak over 50 000 bars
   CHECK(ex.RegistryPeak() <= 2);

   PrintFormat("[PERF] risk only:  %d bars | %.3f us/bar | %.0f bars/s",
               PERF_BARS, (double)risk_us / (double)PERF_BARS,
               (risk_us > 0) ? (1000000.0 * (double)PERF_BARS / (double)risk_us) : 0.0);
   PrintFormat("[PERF] risk+exec:  %d bars | %.3f us/bar | %.0f bars/s",
               PERF_BARS, (double)both_us / (double)PERF_BARS,
               (both_us > 0) ? (1000000.0 * (double)PERF_BARS / (double)both_us) : 0.0);
   PrintFormat("[PERF] exec share: %.3f us/bar (risk+exec minus risk only)",
               ((double)both_us - (double)risk_us) / (double)PERF_BARS);

   GBE_Summary();
}
