#ifndef GBE_LEVELSYNC_MQH
#define GBE_LEVELSYNC_MQH

#include "../Core/DataManager.mqh"
#include "LevelBook.mqh"

// يُغذّي نوافذ المستويات بشموع كل إطار المُغلقة عند T أو قبله فقط (لا نظر للمستقبل).
// البحث الثنائي يحدد الشموع الأحدث من آخر شمعة مدخلة دون مسح كامل.
// يعيد عدد الشموع التي عولجت (للتشخيص).
int GBE_SyncLevels(CLevelBook &book, CDataManager &data, const datetime T)
{
   int done = 0;
   MqlRates r;
   for(int k = 0; k < GBE_NTF; k++)
   {
      if(!book.Enabled(k)) continue;
      CMarketData *f = data.Frame(book.Tf(k));
      if(f == NULL || !f.IsReady()) continue;

      const datetime last = book.LastTime(k);
      int lo = 0, hi = f.Count();
      while(lo < hi)                              // lo = عدد الشموع الأحدث من last
      {
         const int mid = (lo + hi) / 2;
         if(f.Bar(mid, r) && r.time > last) lo = mid + 1; else hi = mid;
      }
      for(int s = lo - 1; s >= 0; s--)            // الأقدم أولاً
      {
         if(!f.Bar(s, r)) break;
         if(!book.Push(k, r, T)) break;           // لم تُغلق بعد عند T
         done++;
      }
   }
   return done;
}

#endif