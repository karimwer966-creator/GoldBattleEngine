#property copyright "GoldBattleEngine"
#property version   "1.00"
#property script_show_inputs

#include "TestFramework.mqh"
#include "../Core/ConfigFingerprint.mqh"
#include "../DataStructures/EventStore.mqh"

string g_made[];

void Track(const string n)
{
   if(n == "") return;
   const int k = ArraySize(g_made);
   ArrayResize(g_made, k + 1);
   g_made[k] = n;
}

void Rm(const string n)
{
   if(n != "" && FileIsExist(n)) FileDelete(n);
}

void Cleanup()
{
   for(int i = 0; i < ArraySize(g_made); i++) Rm(g_made[i]);
}

ulong U64(const uint hi, const uint lo)
{
   return (((ulong)hi) << 32) | (ulong)lo;
}

ulong FnvOf(const string s)
{
   CFingerprint f;
   f.AddRaw(s);
   return f.Value();
}

long SizeOfFile(const string name)
{
   const int h = FileOpen(name, FILE_READ | FILE_BIN | FILE_SHARE_READ);
   if(h == INVALID_HANDLE) return -1;
   const long s = (long)FileSize(h);
   FileClose(h);
   return s;
}

void AppendJunkByte(const string name)
{
   const int h = FileOpen(name, FILE_READ | FILE_WRITE | FILE_BIN | FILE_SHARE_READ);
   if(h == INVALID_HANDLE) return;
   FileSeek(h, 0, SEEK_END);
   FileWriteInteger(h, 7, CHAR_VALUE);
   FileClose(h);
}

void WriteForeignFile(const string name)
{
   const int h = FileOpen(name, FILE_WRITE | FILE_BIN);
   if(h == INVALID_HANDLE) return;
   for(int i = 0; i < 5; i++) FileWriteInteger(h, 12345 + i, INT_VALUE);
   FileClose(h);
}

MarketEvent Ev(const ulong id, const datetime t)
{
   MarketEvent e;
   e.Reset();
   e.id = id;
   e.time = t;
   e.tf = PERIOD_M5;
   e.price = 2000.0 + (double)(int)id;
   e.strength = 1.5;
   e.type = GBE_EVT_NEW_BAR;
   e.source = GBE_SRC_TEST;
   return e;
}

// تكوين أساسي (إعدادات الـ EA الافتراضية) مع تعديل حقل واحد حسب variant
ulong MakeFp(const int variant)
{
   string sym = "XAUUSD";
   int m5 = 10000, htf = 1000, atr = 14;
   int w[5] = {5, 10, 24, 48, 0};
   double k = 0.5, tr = 0.5;
   int bc = 2, ex = 24, mb = 64;
   switch(variant)
   {
      case 1:  sym = "XAUUSDm"; break;
      case 2:  m5 = 10001; break;
      case 3:  htf = 1001; break;
      case 4:  atr = 15; break;
      case 5:  w[0] = 6; break;
      case 6:  w[1] = 11; break;
      case 7:  w[2] = 25; break;
      case 8:  w[3] = 49; break;
      case 9:  w[4] = 1; break;
      case 10: k = 0.51; break;
      case 11: tr = 0.51; break;
      case 12: bc = 3; break;
      case 13: ex = 25; break;
      case 14: mb = 65; break;
      case 15: { const int t = w[0]; w[0] = w[1]; w[1] = t; } break;   // الترتيب مهم
      case 16: return GBE_ConfigFingerprint(sym, m5, htf, atr, w, k, tr, bc, ex, mb, true);  // CB-05
   }
   return GBE_ConfigFingerprint(sym, m5, htf, atr, w, k, tr, bc, ex, mb);
}

void TestFnv()
{
   Print("-- FNV-1a 64 known answers");
   CHECK(FnvOf("")       == U64(0xCBF29CE4, 0x84222325));
   CHECK(FnvOf("a")      == U64(0xAF63DC4C, 0x8601EC8C));
   CHECK(FnvOf("foobar") == U64(0x85944171, 0xF73967E8));

   CFingerprint f;
   f.AddRaw("foo");
   f.AddRaw("bar");
   CHECK(f.Value() == FnvOf("foobar"));          // التجزئة التراكمية = دفعة واحدة
   f.Reset();
   CHECK(f.Value() == U64(0xCBF29CE4, 0x84222325));

   CFingerprint g;
   CHECK(g.Hex() == "CBF29CE484222325");
   CHECK(StringLen(g.Hex()) == 16);
   CHECK(GBE_Hex64(g.Value()) == g.Hex());
   CHECK(GBE_Hex64(U64(0x00000001, 0x0000000A)) == "000000010000000A");
}

void TestFieldFraming()
{
   Print("-- field framing and doubles");
   CFingerprint a, b;
   a.AddString("a", "bc");
   b.AddString("ab", "c");
   CHECK(a.Value() != b.Value());

   CFingerprint c, d;
   c.AddDouble("x", -1e-12);
   d.AddDouble("x", 0.0);
   CHECK(c.Value() == d.Value());                // لا فرق بين -0 و0

   CFingerprint e, f;
   e.AddDouble("x", 0.5);
   f.AddDouble("x", 0.50000001);
   CHECK(e.Value() != f.Value());                // فرق عند الخانة الثامنة يظهر

   CFingerprint g, h;
   g.AddDouble("x", 0.5);
   h.AddDouble("x", 0.5 + 1e-10);
   CHECK(g.Value() == h.Value());                // دقة البصمة 8 خانات عشرية (موثّق)
}

void TestConfigFingerprint()
{
   Print("-- config fingerprint");
   const ulong base = MakeFp(0);
   CHECK(MakeFp(0) == base);                     // حتمية
   for(int v = 1; v <= 16; v++)
      CHECK(MakeFp(v) != base);                  // كل حقل يغيّر البصمة

   int clashes = 0;
   for(int i = 0; i <= 16; i++)
      for(int j = i + 1; j <= 16; j++)
         if(MakeFp(i) == MakeFp(j)) clashes++;
   CHECK(clashes == 0);

   // إطفاء الكاشفات (نوافذ وعتبات صفرية) يختلف عن أي تكوين صالح
   int z[5] = {0, 0, 0, 0, 0};
   const ulong off = GBE_ConfigFingerprint("XAUUSD", 10000, 1000, 14, z, 0.0, 0.0, 0, 0, 0);
   CHECK(off != base);

   PrintFormat("   EA-default config fingerprint (XAUUSD) = %s", GBE_Hex64(base));

   // Known-answer vector (event-stream identity). Reproduced OUTSIDE MQL5 by an
   // independent reimplementation of CFingerprint (FNV-1a 64 over "name=value;")
   // and matching the value recorded in docs/HANDOFF_v1.20.md, so it is a real
   // constant of the current logic, not a captured log line. Pinning it turns a
   // print into an assertion: any field added to the fingerprint without a
   // documented migration now fails the build's test run instead of silently
   // orphaning every archived event file.
   CHECK(GBE_Hex64(base) == "EFAAEAF1CE71C0B0");

   // CB-05: the per-timeframe ATR switch changes emitted strengths, so it must
   // change the fingerprint (variant 16). The default false path is variant 0,
   // which is asserted above to equal the archived golden value, i.e. enabling
   // the flag can never reuse an event file written under the old behaviour.
   CHECK(MakeFp(16) != base);
}

void TestStoreV2()
{
   Print("-- EventStore header v2 + archiving");
   const string F = "GBE_test_fp_main.bin";
   const ulong  A = U64(0x11111111, 0x22222222);
   const ulong  B = U64(0xAAAAAAAA, 0xBBBBBBBB);
   const datetime t0 = D'2026.01.01 00:00';
   const long rec = (long)sizeof(MarketEvent);
   Track(F);
   Rm(F);

   // ملف جديد
   CEventStore s;
   CHECK(s.OpenWithFingerprint(F, A));
   CHECK(s.IsOpen());
   CHECK(s.Version() == 2);
   CHECK(s.Fingerprint() == A);
   CHECK(s.Count() == 0);
   CHECK(s.ArchivedName() == "");
   s.Close();
   CHECK(SizeOfFile(F) == (long)GBE_STORE_HEADER_V2);

   // كتابة وقراءة
   CHECK(s.OpenWithFingerprint(F, A));
   bool all_ok = true;
   for(int i = 0; i < 100; i++)
      if(!s.Append(Ev((ulong)(i + 1), t0 + i * 300))) all_ok = false;
   CHECK(all_ok);
   CHECK(s.Count() == 100);
   CHECK(!s.Append(Ev(999, t0 - 1)));            // تراجع الزمن مرفوض
   CHECK(s.Count() == 100);
   CHECK(s.LowerBound(t0 + 50 * 300) == 50);
   CHECK(s.LowerBound(t0 + 50 * 300 + 1) == 51);
   CHECK(s.LowerBound(t0 - 1) == 0);
   CHECK(s.LowerBound(t0 + 99 * 300 + 1) == 100);
   MarketEvent r;
   CHECK(s.Read(0, r));
   CHECK(r.id == 1);
   CHECK(r.time == t0);
   CHECK(s.Read(99, r));
   CHECK(r.id == 100);
   CHECK(r.time == t0 + 99 * 300);
   s.Close();
   CHECK(SizeOfFile(F) == (long)GBE_STORE_HEADER_V2 + 100 * rec);

   // إعادة فتح بالبصمة نفسها: استكمال بلا أرشفة
   CHECK(s.OpenWithFingerprint(F, A));
   CHECK(s.ArchivedName() == "");
   CHECK(s.Count() == 100);
   CHECK(s.Read(0, r));
   CHECK(r.id == 1);
   CHECK(s.Append(Ev(101, t0 + 100 * 300)));
   CHECK(s.Count() == 101);
   s.Close();

   // Open() القديمة ترفض ملف v2 ولا تمسّه
   CEventStore legacy;
   CHECK(!legacy.Open(F));
   CHECK(SizeOfFile(F) == (long)GBE_STORE_HEADER_V2 + 101 * rec);

   // بصمة مختلفة: أرشفة ثم ملف جديد
   CHECK(s.OpenWithFingerprint(F, B));
   const string arch1 = s.ArchivedName();
   Track(arch1);
   CHECK(arch1 != "");
   CHECK(s.PrevVersion() == 2);
   CHECK(s.PrevFingerprint() == A);
   CHECK(s.Fingerprint() == B);
   CHECK(s.Count() == 0);
   CHECK(FileIsExist(arch1));
   CHECK(StringFind(arch1, "GBE_test_fp_main") == 0);
   CHECK(StringFind(arch1, GBE_Hex64(A)) > 0);
   CHECK(StringFind(arch1, ".bin") == StringLen(arch1) - 4);
   CHECK(s.Append(Ev(1, t0)));                   // الملف الجديد مستقل زمنيًا
   CHECK(s.Count() == 1);
   s.Close();

   // الأرشيف سليم ويحمل كل السجلات القديمة
   CEventStore arch;
   CHECK(arch.OpenWithFingerprint(arch1, A));
   CHECK(arch.ArchivedName() == "");
   CHECK(arch.Count() == 101);
   CHECK(arch.Read(100, r));
   CHECK(r.id == 101);
   arch.Close();

   // تعاقب أرشفات (قد تتصادم أسماؤها إن وقعت في الثانية نفسها)
   CHECK(s.OpenWithFingerprint(F, A));           // يؤرشف ملف B
   const string arch2 = s.ArchivedName();
   Track(arch2);
   CHECK(arch2 != "");
   CHECK(s.PrevFingerprint() == B);
   s.Close();
   CHECK(s.OpenWithFingerprint(F, B));           // يؤرشف ملف A (وسمه كوسم arch1)
   const string arch3 = s.ArchivedName();
   Track(arch3);
   CHECK(arch3 != "");
   CHECK(arch3 != arch1);
   CHECK(arch3 != arch2);
   CHECK(FileIsExist(arch1));
   CHECK(FileIsExist(arch2));
   CHECK(FileIsExist(arch3));
   s.Close();
}

void TestStoreLegacyAndCorrupt()
{
   Print("-- EventStore: v1 legacy, truncated, foreign");
   const ulong A = U64(0x11111111, 0x22222222);
   const ulong B = U64(0xAAAAAAAA, 0xBBBBBBBB);
   const datetime t0 = D'2026.01.01 00:00';
   const long rec = (long)sizeof(MarketEvent);
   MarketEvent r;

   // ملف v1 قديم => يُعامل كتكوين مجهول ويُؤرشف
   const string G = "GBE_test_fp_legacy.bin";
   Track(G);
   Rm(G);
   CEventStore l1;
   CHECK(l1.Open(G));
   CHECK(l1.Version() == 1);
   CHECK(l1.Fingerprint() == 0);
   for(int i = 0; i < 3; i++) CHECK(l1.Append(Ev((ulong)(i + 1), t0 + i * 300)));
   l1.Close();
   CHECK(SizeOfFile(G) == (long)GBE_STORE_HEADER + 3 * rec);

   CEventStore s;
   CHECK(s.OpenWithFingerprint(G, A));
   const string arch4 = s.ArchivedName();
   Track(arch4);
   CHECK(arch4 != "");
   CHECK(s.PrevVersion() == 1);
   CHECK(StringFind(arch4, "_v1_") > 0);
   CHECK(s.Count() == 0);
   CHECK(s.Version() == 2);
   s.Close();
   CEventStore l2;
   CHECK(l2.Open(arch4));
   CHECK(l2.Count() == 3);
   CHECK(l2.Read(2, r));
   CHECK(r.id == 3);
   l2.Close();

   // ملف v2 مقطوع ببصمة مطابقة => رفض بلا مساس
   const string H = "GBE_test_fp_trunc.bin";
   Track(H);
   Rm(H);
   CHECK(s.OpenWithFingerprint(H, A));
   for(int i = 0; i < 5; i++) CHECK(s.Append(Ev((ulong)(i + 1), t0 + i * 300)));
   s.Close();
   AppendJunkByte(H);
   const long hsize = SizeOfFile(H);
   CHECK(hsize == (long)GBE_STORE_HEADER_V2 + 5 * rec + 1);
   CHECK(!s.OpenWithFingerprint(H, A));
   CHECK(!s.IsOpen());
   CHECK(s.ArchivedName() == "");
   CHECK(FileIsExist(H));
   CHECK(SizeOfFile(H) == hsize);

   // الملف نفسه ببصمة مختلفة => يُؤرشف كما هو (سلامة الجسم لا تُفحص لأننا لا نقرأه)
   CHECK(s.OpenWithFingerprint(H, B));
   const string arch5 = s.ArchivedName();
   Track(arch5);
   CHECK(arch5 != "");
   CHECK(SizeOfFile(arch5) == hsize);
   CHECK(s.Count() == 0);
   s.Close();

   // ملف غريب (magic خاطئ) => رفض بلا مساس
   const string J = "GBE_test_fp_foreign.bin";
   Track(J);
   Rm(J);
   WriteForeignFile(J);
   CHECK(SizeOfFile(J) == 20);
   CHECK(!s.OpenWithFingerprint(J, A));
   CHECK(s.ArchivedName() == "");
   CHECK(FileIsExist(J));
   CHECK(SizeOfFile(J) == 20);
}

void OnStart()
{
   Print("==== TestFingerprint ====");
   TestFnv();
   TestFieldFraming();
   TestConfigFingerprint();
   TestStoreV2();
   TestStoreLegacyAndCorrupt();
   Cleanup();
   GBE_Summary();
}