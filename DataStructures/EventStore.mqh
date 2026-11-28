#ifndef GBE_EVENTSTORE_MQH
#define GBE_EVENTSTORE_MQH

#include "../Core/Types.mqh"

#define GBE_STORE_MAGIC     0x47424531   // "GBE1"
#define GBE_STORE_VERSION   1            // header قديم: 3 × int
#define GBE_STORE_VERSION_2 2            // header + بصمة التكوين (8 بايت)
#define GBE_STORE_HEADER    12
#define GBE_STORE_HEADER_V2 20

// 16 خانة hex كبيرة
string GBE_Hex64(const ulong v)
{
   string s = "";
   for(int i = 15; i >= 0; i--)
   {
      const int d = (int)((v >> (i * 4)) & 0xF);
      s += CharToString((uchar)(d < 10 ? '0' + d : 'A' + d - 10));
   }
   return s;
}

// سجل أحداث ثنائي append-only. الزمن غير متناقص (يُفرض في Append).
// الموقع: MQL5/Files (أو Common إذا common=true). في Strategy Tester يكون داخل مجلد الـ agent.
//
// Open()                  : header v1 (سلوك قديم، بلا بصمة).
// OpenWithFingerprint()   : header v2. إذا كان الملف الموجود بتكوين مختلف (أو v1)
//                           يُنقل إلى اسم مؤرشف ويبدأ ملف جديد. الملفات الغريبة/التالفة تُرفض ولا تُمسّ.
class CEventStore
{
private:
   int      m_h;
   long     m_count;
   uint     m_rec;
   uint     m_hdr;
   int      m_ver;
   ulong    m_fp;
   datetime m_last_time;
   string   m_archived;
   int      m_prev_ver;
   ulong    m_prev_fp;

   void Fail()
   {
      if(m_h != INVALID_HANDLE) { FileClose(m_h); m_h = INVALID_HANDLE; }
      m_count = 0;
   }

   // 0 = مفتوح وجاهز | 1 = ملف سليم بتكوين آخر (أُغلق المقبض) | -1 = فشل
   int Attach(const string name, const bool common, const int want_ver,
              const ulong want_fp, int &found_ver, ulong &found_fp)
   {
      Close();
      found_ver = 0;
      found_fp  = 0;
      int flags = FILE_READ | FILE_WRITE | FILE_BIN | FILE_SHARE_READ;
      if(common) flags |= FILE_COMMON;
      m_h = FileOpen(name, flags);
      if(m_h == INVALID_HANDLE) return -1;

      const bool v2 = (want_ver == GBE_STORE_VERSION_2);
      m_rec = (uint)sizeof(MarketEvent);
      m_count = 0; m_last_time = 0;
      m_ver = want_ver;
      m_fp  = v2 ? want_fp : 0;
      m_hdr = v2 ? (uint)GBE_STORE_HEADER_V2 : (uint)GBE_STORE_HEADER;

      const ulong size = FileSize(m_h);
      if(size == 0)
      {
         if(FileWriteInteger(m_h, GBE_STORE_MAGIC, INT_VALUE) != 4) { Fail(); return -1; }
         if(FileWriteInteger(m_h, want_ver,        INT_VALUE) != 4) { Fail(); return -1; }
         if(FileWriteInteger(m_h, (int)m_rec,      INT_VALUE) != 4) { Fail(); return -1; }
         if(v2 && FileWriteLong(m_h, (long)want_fp) != 8)           { Fail(); return -1; }
         return 0;
      }

      if(size < GBE_STORE_HEADER) { Fail(); return -1; }
      FileSeek(m_h, 0, SEEK_SET);
      const int magic = (int)FileReadInteger(m_h, INT_VALUE);
      const int ver   = (int)FileReadInteger(m_h, INT_VALUE);
      const int rec   = (int)FileReadInteger(m_h, INT_VALUE);
      if(magic != GBE_STORE_MAGIC || rec != (int)m_rec)          { Fail(); return -1; }
      if(ver != GBE_STORE_VERSION && ver != GBE_STORE_VERSION_2) { Fail(); return -1; }
      found_ver = ver;
      if(ver == GBE_STORE_VERSION_2)
      {
         if(size < GBE_STORE_HEADER_V2) { Fail(); return -1; }
         found_fp = (ulong)FileReadLong(m_h);
      }

      if(ver != want_ver || (v2 && found_fp != want_fp))
      {
         if(!v2) { Fail(); return -1; }   // Open() القديمة: رفض كما كان
         Close();
         m_count = 0;
         return 1;
      }

      if(((size - m_hdr) % m_rec) != 0) { Fail(); return -1; }   // ملف مقطوع/تالف
      m_count = (long)((size - m_hdr) / m_rec);
      if(m_count > 0)
      {
         MarketEvent last;
         if(!Read(m_count - 1, last)) { Fail(); return -1; }
         m_last_time = last.time;
      }
      return 0;
   }

   // اسم أرشيف غير موجود: stem_<tag>_<stamp>[_n].ext  ("" إذا فشل)
   string ArchiveName(const string name, const bool common, const int ver, const ulong fp) const
   {
      int dot = -1;
      for(int i = StringLen(name) - 1; i >= 0; i--)
      {
         const ushort ch = StringGetCharacter(name, i);
         if(ch == '.') { dot = i; break; }
         if(ch == '\\' || ch == '/') break;
      }
      const string stem = (dot >= 0) ? StringSubstr(name, 0, dot) : name;
      const string ext  = (dot >= 0) ? StringSubstr(name, dot) : "";
      const string tag  = (ver == GBE_STORE_VERSION_2) ? GBE_Hex64(fp) : "v1";

      string stamp = TimeToString(TimeLocal(), TIME_DATE | TIME_SECONDS);
      StringReplace(stamp, ".", "");
      StringReplace(stamp, " ", "");
      StringReplace(stamp, ":", "");

      const int fl = common ? FILE_COMMON : 0;
      for(int n = 0; n < 100; n++)
      {
         string cand = stem + "_" + tag + "_" + stamp;
         if(n > 0) cand += "_" + IntegerToString(n);
         cand += ext;
         if(!FileIsExist(cand, fl)) return cand;
      }
      return "";
   }

public:
   CEventStore() : m_h(INVALID_HANDLE), m_count(0), m_rec(0), m_hdr(GBE_STORE_HEADER),
                   m_ver(GBE_STORE_VERSION), m_fp(0), m_last_time(0),
                   m_archived(""), m_prev_ver(0), m_prev_fp(0) {}
   ~CEventStore() { Close(); }

   bool   IsOpen() const { return m_h != INVALID_HANDLE; }
   long   Count()  const { return m_count; }
   int    Version() const { return m_ver; }
   ulong  Fingerprint() const { return m_fp; }              // 0 لملفات v1
   string ArchivedName() const { return m_archived; }       // "" إن لم تحدث أرشفة في آخر فتح
   int    PrevVersion() const { return m_prev_ver; }        // نسخة الملف المؤرشف (0 = لا شيء)
   ulong  PrevFingerprint() const { return m_prev_fp; }     // بصمته (0 لـ v1)

   // سلوك قديم: header v1
   bool Open(const string name, const bool common = false)
   {
      m_archived = ""; m_prev_ver = 0; m_prev_fp = 0;
      int fv; ulong ff;
      return Attach(name, common, GBE_STORE_VERSION, 0, fv, ff) == 0;
   }

   // header v2. تكوين مختلف => أرشفة ثم ملف جديد. ملف غريب/تالف => false بلا أي تعديل.
   bool OpenWithFingerprint(const string name, const ulong fp, const bool common = false)
   {
      m_archived = ""; m_prev_ver = 0; m_prev_fp = 0;
      int fv; ulong ff;
      int st = Attach(name, common, GBE_STORE_VERSION_2, fp, fv, ff);
      if(st == 0)  return true;
      if(st < 0)   return false;

      const string dst = ArchiveName(name, common, fv, ff);
      if(dst == "") return false;
      const int fl = common ? FILE_COMMON : 0;
      if(!FileMove(name, fl, dst, fl)) return false;
      m_archived = dst; m_prev_ver = fv; m_prev_fp = ff;

      st = Attach(name, common, GBE_STORE_VERSION_2, fp, fv, ff);
      return st == 0;
   }

   void Flush() { if(m_h != INVALID_HANDLE) FileFlush(m_h); }
   void Close() { if(m_h != INVALID_HANDLE) { FileFlush(m_h); FileClose(m_h); m_h = INVALID_HANDLE; } }

   // false إذا لم يُفتح الملف، أو تراجع الزمن، أو فشلت الكتابة
   bool Append(const MarketEvent &e)
   {
      if(m_h == INVALID_HANDLE) return false;
      if(e.time < m_last_time) return false;
      if(!FileSeek(m_h, 0, SEEK_END)) return false;
      if(FileWriteStruct(m_h, e) != m_rec) return false;
      m_count++;
      m_last_time = e.time;
      return true;
   }

   bool Read(const long index, MarketEvent &out)
   {
      if(m_h == INVALID_HANDLE || index < 0 || index >= m_count) return false;
      if(!FileSeek(m_h, (long)m_hdr + index * (long)m_rec, SEEK_SET)) return false;
      return FileReadStruct(m_h, out) == m_rec;
   }

   // أول فهرس زمنه >= t. O(log n) قراءة. يرجع Count() إذا لم يوجد، و-1 عند خطأ I/O.
   long LowerBound(const datetime t)
   {
      long lo = 0, hi = m_count;
      MarketEvent e;
      while(lo < hi)
      {
         const long mid = lo + (hi - lo) / 2;
         if(!Read(mid, e)) return -1;
         if(e.time < t) lo = mid + 1; else hi = mid;
      }
      return lo;
   }
};

#endif