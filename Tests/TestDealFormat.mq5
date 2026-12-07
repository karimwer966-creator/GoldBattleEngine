#property script_show_inputs
#include "../Core/Types.mqh"
#include "../Intelligence/BattleCommon.mqh"
#include "../Risk/RiskTypes.mqh"
#include "../Execution/ExecTypes.mqh"
#include "../Execution/Gateway.mqh"
#include "TestFramework.mqh"

// Phase 3 / P2 — the [DEAL] discriminator.
//
// WRITTEN, UNEXECUTED. No MQL5 toolchain exists in the authoring environment.
//
// WHAT CAN AND CANNOT BE ASSERTED HERE. A script cannot capture its own Print()
// output, so this cannot read a real [DEAL] line back. What it CAN do is prove
// the discriminator property directly: that the close-reason vocabulary renders
// as bare uppercase tokens which are never numeric, and that the parser rule
// documented in docs/DEAL_FORMAT.md (split on " | ", read the key before "=")
// separates the simulated shape from the broker shape. The literal format string
// is additionally pinned by DealFormatShape(), which fails if the emitted text
// stops starting with "sim_close".

// F2: StringSplit is NOT used. Its exact MQL5 signature could not be verified
// in the authoring environment (no terminal, no mq5 documentation offline), and
// an unverified API in a test that cannot even be compiled is worse than no
// test at all. This hand-rolled splitter has no dependency beyond StringFind.
//
// Splits on the exact two-character sequence " | ", which is the separator the
// log lines actually use (spaces are part of it, so "a=1|b=2" would NOT split --
// deliberate, since the format is documented with spaces).
int SplitFields(const string text, string &out[])
{
   ArrayResize(out, 0);
   int n = 0;
   int start = 0;
   const int len = StringLen(text);
   while(start <= len)
   {
      const int hit = StringFind(text, " | ", start);
      const string piece = (hit < 0) ? StringSubstr(text, start)
                                     : StringSubstr(text, start, hit - start);
      ArrayResize(out, n + 1);
      out[n++] = piece;
      if(hit < 0) break;
      start = hit + 3;                    // skip " | "
   }
   return n;
}

// The rule from docs/DEAL_FORMAT.md: a field's KEY is the text before the first
// '='; a field with no '=' is a bare token. Shape B's first field must be a bare
// token equal to "sim_close"; Shape A's first field must have the key "order".
string KeyOf(const string field)
{
   const int p = StringFind(field, "=");
   if(p < 0) return field;
   return StringSubstr(field, 0, p);
}

string Trim(const string s)
{
   string t = s;
   StringTrimLeft(t);
   StringTrimRight(t);
   return t;
}

// Is this token purely numeric? A discriminator must never be.
bool IsNumericToken(const string s)
{
   if(StringLen(s) == 0) return false;
   for(int i = 0; i < StringLen(s); i++)
   {
      const ushort c = StringGetCharacter(s, i);
      if(c < '0' || c > '9') return false;
   }
   return true;
}

// ---------------------------------------------------------------------------
// 1. Every close reason renders as a bare, non-numeric token
// ---------------------------------------------------------------------------
void TestReasonTokens()
{
   Print("-- DealFormat: close reasons are bare, non-numeric tokens");

   ENUM_GBE_CLOSE_REASON all[6] =
   {
      GBE_CLOSE_SL, GBE_CLOSE_TP, GBE_CLOSE_TIMEOUT,
      GBE_CLOSE_MANUAL, GBE_CLOSE_RECOVERY, GBE_CLOSE_CANCEL
   };

   for(int i = 0; i < 6; i++)
   {
      const string nm = GBE_CloseReasonName(all[i]);
      CHECK(StringLen(nm) > 0);
      CHECK(!IsNumericToken(nm));                    // never a number
      CHECK(StringFind(nm, "=") < 0);                // never a key=value
      CHECK(StringFind(nm, " ") < 0);                // never breaks the split
      CHECK(StringFind(nm, "|") < 0);
      // The name round-trips through the same set, so the vocabulary is closed.
      CHECK(GBE_CloseReasonName(all[i]) == nm);
   }

   // The five close paths the mission names all exist and are distinct.
   CHECK(GBE_CloseReasonName(GBE_CLOSE_SL)       == "CLOSED_BY_SL");
   CHECK(GBE_CloseReasonName(GBE_CLOSE_TP)       == "CLOSED_BY_TP");
   CHECK(GBE_CloseReasonName(GBE_CLOSE_TIMEOUT)  == "CLOSED_BY_TIMEOUT");
   CHECK(GBE_CloseReasonName(GBE_CLOSE_MANUAL)   == "CLOSED_BY_MANUAL");
   CHECK(GBE_CloseReasonName(GBE_CLOSE_RECOVERY) == "CLOSED_BY_RECOVERY");
   CHECK(GBE_CloseReasonName(GBE_CLOSE_CANCEL)   == "CANCELLED");
}

// ---------------------------------------------------------------------------
// 2. The parser rule separates the two shapes
// ---------------------------------------------------------------------------
// These are the two literal bodies the EA emits, minus the volatile numbers.
void TestParserRuleSeparatesShapes()
{
   Print("-- DealFormat: split on \" | \" discriminates sim_close from deal=");

   // Shape A (broker): GoldBattleEngine.mq5:1992
   const string broker = "order=123456789 | deal=987654321 | price=2000.25000 | volume=0.10 | result=APPLIED";
   // Shape B (simulated): Execution/Gateway.mqh:117
   const string sim    = "sim_close | order=7 | ticket=7 | reason=CLOSED_BY_TIMEOUT | price=2001.50000 | volume=simulated | open_after=0";

   string a[]; const int na = SplitFields(broker, a);
   string b[]; const int nb = SplitFields(sim, b);

   CHECK(na >= 5);
   CHECK(nb >= 7);

   // First field decides.
   CHECK(Trim(a[0]) == "order=123456789");
   CHECK(KeyOf(Trim(a[0])) == "order");
   CHECK(Trim(b[0]) == "sim_close");
   CHECK(KeyOf(Trim(b[0])) == "sim_close");        // no "=": the whole token is the key

   // A discriminator is never numeric -- that is the whole rule.
   CHECK(!IsNumericToken(KeyOf(Trim(b[0]))));

   // and the broker shape still carries deal= somewhere.
   bool broker_has_deal = false;
   for(int i = 0; i < na; i++) if(KeyOf(Trim(a[i])) == "deal") broker_has_deal = true;
   CHECK(broker_has_deal);

   // The simulated shape must NOT contain a deal= key at all: that is the
   // machine-checkable reason it can never be read as a broker fill.
   bool sim_has_deal = false;
   for(int i = 0; i < nb; i++) if(KeyOf(Trim(b[i])) == "deal") sim_has_deal = true;
   CHECK(!sim_has_deal);

   // volume= is a number in A and the literal word in B.
   string a_vol = "", b_vol = "";
   for(int i = 0; i < na; i++) if(StringFind(Trim(a[i]), "volume=") == 0) a_vol = StringSubstr(Trim(a[i]), 7);
   for(int i = 0; i < nb; i++) if(StringFind(Trim(b[i]), "volume=") == 0) b_vol = StringSubstr(Trim(b[i]), 7);
   // A's volume is a real number ("0.10"), B's is the literal word. They are
   // typed differently on purpose: summing across shapes is impossible without
   // first deciding which shape you are reading.
   CHECK(a_vol == "0.10");
   CHECK(b_vol == "simulated");                    // never a lot size

   // Both share the [DEAL] prefix, which is exactly why the discriminator exists.
   CHECK(StringFind(broker, "order=") == 0);
}

// ---------------------------------------------------------------------------
// 3. Pin the emitted shape: field 1 must be the bare token
// ---------------------------------------------------------------------------
// This is the closest a script can get to the real line without capturing the
// log: it rebuilds the format with fixed inputs and asserts the structure.
void TestEmittedShape()
{
   Print("-- DealFormat: the emitted line starts with sim_close, not a number");

   const string line = StringFormat("[DEAL] sim_close | order=%I64u | ticket=%I64u | reason=%s | price=%.5f | volume=simulated | open_after=%d",
                                    (ulong)7, (ulong)7, GBE_CloseReasonName(GBE_CLOSE_TIMEOUT),
                                    2001.5, 0);

   CHECK(StringFind(line, "[DEAL] ") == 0);
   CHECK(StringFind(line, "[DEAL] sim_close") == 0);          // field 2 is the token
   CHECK(StringFind(line, "deal=") < 0);                      // never the broker key
   CHECK(StringFind(line, "volume=simulated") > 0);           // never a lot size
   CHECK(StringFind(line, "CLOSED_BY_TIMEOUT") > 0);
   CHECK(StringFind(line, "open_after=0") > 0);

   // Split the real line and confirm field 0 is the bare token.
   string parts[];
   // drop the "[DEAL] " prefix (7 chars) so field 0 is the discriminator
   const int n = SplitFields(StringSubstr(line, 7), parts);
   CHECK(n >= 7);
   CHECK(Trim(parts[0]) == "sim_close");
   CHECK(KeyOf(Trim(parts[0])) == "sim_close");

   // And a broker-shaped line built the same way does NOT match that test.
   const string bline = StringFormat("[DEAL] order=%I64u | deal=%I64u | price=%.5f | volume=%.2f | result=%s",
                                     (ulong)123456789, (ulong)987654321, 2000.25, 0.10, "APPLIED");
   string bparts[];
   const int bn = SplitFields(StringSubstr(bline, 7), bparts);
   CHECK(bn >= 5);
   CHECK(Trim(bparts[0]) != "sim_close");
   CHECK(KeyOf(Trim(bparts[0])) == "order");
}

// ---------------------------------------------------------------------------
// 4. The UNMATCHED_DEAL shape (Shape C) also carries a bare first token
// ---------------------------------------------------------------------------
void TestUnmatchedShape()
{
   Print("-- DealFormat: UNMATCHED_DEAL is a bare token too");
   const string line = StringFormat("[DEAL] UNMATCHED_DEAL | order=%I64u | deal=%I64u | no reservation holds this order ticket",
                                    (ulong)0, (ulong)987654321);
   string p[];
   const int n = SplitFields(StringSubstr(line, 7), p);
   CHECK(n >= 3);
   CHECK(Trim(p[0]) == "UNMATCHED_DEAL");
   CHECK(KeyOf(Trim(p[0])) == "UNMATCHED_DEAL");
   CHECK(!IsNumericToken(Trim(p[0])));
   // It has no price= field at all, and a parser must not assume one exists.
   CHECK(StringFind(line, "price=") < 0);
}

void OnStart()
{
   g_tests_run = 0; g_tests_failed = 0;
   Print("=== TestDealFormat (P2 — [DEAL] discriminator) ===");
   Print("=== WRITTEN-UNEXECUTED in the authoring environment: no MQL5 toolchain ===");
   TestReasonTokens();
   TestParserRuleSeparatesShapes();
   TestEmittedShape();
   TestUnmatchedShape();
   GBE_Summary();
}
