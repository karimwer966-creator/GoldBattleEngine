void GBE_CheckNear(const double a, const double b, const double eps, const string expr, const int line)
{
   g_tests_run++;
   if(MathAbs(a - b) > eps)
   {
      g_tests_failed++;
      PrintFormat("  FAIL (line %d): %s | got=%.10f expected=%.10f", line, expr, a, b);
   }
}
#define CHECK_NEAR(a, b, eps) GBE_CheckNear((a), (b), (eps), #a, __LINE__)
#ifndef GBE_TESTFRAMEWORK_MQH
#define GBE_TESTFRAMEWORK_MQH

int g_tests_run = 0;
int g_tests_failed = 0;

void GBE_Check(const bool cond, const string expr, const int line)
{
   g_tests_run++;
   if(!cond) { g_tests_failed++; PrintFormat("  FAIL (line %d): %s", line, expr); }
}
#define CHECK(c) GBE_Check((c), #c, __LINE__)

void GBE_Summary()
{
   PrintFormat("==== Tests: %d | Failed: %d ==== %s",
               g_tests_run, g_tests_failed, (g_tests_failed == 0) ? "ALL PASSED" : "FAILURES");
}

#endif