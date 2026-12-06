#property strict
#ifndef GBE_CONFIG_FINGERPRINT_MQH
#define GBE_CONFIG_FINGERPRINT_MQH

// Bump this whenever detector/tracker logic changes in a way that
// alters the events produced for the same inputs.
// 1 = Attack/Defense/Break
// 2 = + Rejection (failed break)
// 3 = + BATTLE_EXPIRED / BATTLE_EVICTED (battle end events)
#define GBE_DETECTOR_LOGIC_VERSION 3

class CFingerprint
{
private:
   ulong m_h;
   void Mix(const uchar b)
   {
      m_h ^= (ulong)b;
      m_h *= (ulong)1099511628211;   // FNV-1a 64 prime (wraps mod 2^64)
   }
public:
   CFingerprint() { Reset(); }
   void Reset()
   {
      // FNV-1a 64 offset basis 0xCBF29CE484222325
      m_h = (((ulong)0xCBF29CE4) << 32) | (ulong)0x84222325;
   }
   // Raw bytes of the UTF-8 string, no separator (used by known-answer tests)
   void AddRaw(const string s)
   {
      uchar arr[];
      int n = StringToCharArray(s, arr, 0, WHOLE_ARRAY, CP_UTF8);
      if(n > 0 && arr[n - 1] == 0)
         n--;
      for(int i = 0; i < n; i++)
         Mix(arr[i]);
   }
   void AddString(const string name, const string v)
   {
      AddRaw(name);
      AddRaw("=");
      AddRaw(v);
      AddRaw(";");
   }
   void AddInt(const string name, const long v)
   {
      AddString(name, IntegerToString(v));
   }
   void AddDouble(const string name, const double v)
   {
      string s = DoubleToString(v, 8);
      if(MathAbs(v) < 5e-9)
         s = "0.00000000";            // no "-0.00000000"
      AddString(name, s);
   }
   ulong Value() const { return m_h; }
   // 16 uppercase hex digits
   string Hex() const
   {
      string s = "";
      for(int i = 15; i >= 0; i--)
      {
         int d = (int)((m_h >> (i * 4)) & 0xF);
         s += CharToString((uchar)(d < 10 ? '0' + d : 'A' + d - 10));
      }
      return s;
   }
};

// Fingerprint of every input that changes the events the engine produces.
ulong GBE_ConfigFingerprint(const string symbol,
                            const int    m5_bars,
                            const int    htf_bars,
                            const int    atr_period,
                            const int   &windows[],
                            const double attack_k,
                            const double tail_ratio,
                            const int    break_closes,
                            const int    expire_bars,
                            const int    max_battles,
                            const bool   atr_per_timeframe = false)
{
   CFingerprint f;
   f.AddInt("logic", GBE_DETECTOR_LOGIC_VERSION);
   f.AddString("symbol", symbol);
   f.AddInt("m5_bars", m5_bars);
   f.AddInt("htf_bars", htf_bars);
   f.AddInt("atr", atr_period);
   int n = ArraySize(windows);
   f.AddInt("nwin", n);
   for(int i = 0; i < n; i++)
      f.AddInt("win" + IntegerToString(i), windows[i]);
   f.AddDouble("attack_k", attack_k);
   f.AddDouble("tail_ratio", tail_ratio);
   f.AddInt("break_closes", break_closes);
   f.AddInt("expire_bars", expire_bars);
   f.AddInt("max_battles", max_battles);
   // CB-05 is an opt-in that changes the emitted strengths, so it MUST take part
   // in the fingerprint (otherwise two configurations would share one event file).
   // It is appended only when enabled: that keeps every existing default
   // configuration byte-identical, including the 64-bit golden value.
   if(atr_per_timeframe) f.AddInt("atr_per_tf", 1);
   return f.Value();
}

#endif