//+------------------------------------------------------------------+
//|                                                CGateRegister.mqh |
//|           64-Bit Boolean Gate Register & Microstructure Filters  |
//|                        Matches docs 08, 15, 16                   |
//+------------------------------------------------------------------+
#ifndef __QM5H_GATE_REGISTER_MQH__
#define __QM5H_GATE_REGISTER_MQH__

#property strict

//--- GateRegister bit indices (doc 16 & tools/preset_codec.py)
#define BIT_GATE_DATA_READY           0
#define BIT_GATE_SESSION_ACTIVE       1
#define BIT_GATE_SPREAD_OK            2
#define BIT_GATE_VOL_NORMAL           3
#define BIT_GATE_MARGIN_OK            4
#define BIT_GATE_DD_OK                5
#define BIT_GATE_COOLDOWN_OK          6
#define BIT_GATE_NEWS_CLEAR           7

#define BIT_REGIME_TREND_PERSISTENT   8
#define BIT_REGIME_MEAN_REVERT        9
#define BIT_REGIME_HTF_BULL           10
#define BIT_REGIME_HTF_BEAR           11

#define BIT_SIG_SINGLE_LONG_PULLBACK  12
#define BIT_SIG_SINGLE_SHORT_PULLBACK 13
#define BIT_OU_HALFLIFE_VALID         14
#define BIT_SIG_DCA_ZSCORE_LONG       15
#define BIT_SIG_DCA_ZSCORE_SHORT      16

#define BIT_ARB_ENGINE_A_ACTIVE       17
#define BIT_ARB_ENGINE_B_ACTIVE       18
#define BIT_ARB_RECOVERY_FREEZE       19

#define BIT_EXEC_BE_ARMED             32
#define BIT_EXEC_TRAIL_ACTIVE         33
#define BIT_EXEC_BASKET_SKEW_ON       34
#define BIT_EXEC_KILL_SWITCH_TRIPPED  35

#define MASK_OPS_GATES                ((ulong)0x00000000000000FF)
#define MASK_DCA_LAYER_COUNT          ((ulong)0x0000000000F00000)
#define MASK_QUANT_CONFIDENCE         ((ulong)0x00000000FF000000)
#define MASK_EXEC_FLAGS               ((ulong)0x0000000F00000000)

//+------------------------------------------------------------------+
//| 64-bit Bitmask Register (Branchless Predicate Evaluation)        |
//+------------------------------------------------------------------+
class CGateRegister
  {
private:
   ulong             m_reg;

public:
                     CGateRegister() : m_reg(0) {}

   void              Reset() { m_reg = 0; }
   ulong             GetRaw() const { return m_reg; }
   uint              GetLow32() const { return (uint)(m_reg & (ulong)0xFFFFFFFF); }

   void              SetBit(const int bit, const bool active)
     {
      if(bit < 0 || bit >= 64)
         return;
      ulong mask = ((ulong)1 << bit);
      if(active)
         m_reg |= mask;
      else
         m_reg &= ~mask;
     }

   bool              GetBit(const int bit) const
     {
      if(bit < 0 || bit >= 64)
         return false;
      return ((m_reg & ((ulong)1 << bit)) != 0);
     }

   void              SetDcaLayerCount(const int layers)
     {
      int clamped = layers;
      if(clamped < 0) clamped = 0;
      if(clamped > 15) clamped = 15;
      m_reg = (m_reg & ~MASK_DCA_LAYER_COUNT) | (((ulong)clamped) << 20);
     }

   int               GetDcaLayerCount() const
     {
      return (int)((m_reg & MASK_DCA_LAYER_COUNT) >> 20);
     }

   //--- C_t = floor(255 * (1 - H_ent/ln2) * exp(-0.5 * D_KL))
   void              SetQuantConfidence(const double entropy, const double dkl)
     {
      double ln2 = MathLog(2.0);
      double norm_ent = (ln2 > 0.0) ? (entropy / ln2) : 1.0;
      if(norm_ent < 0.0) norm_ent = 0.0;
      if(norm_ent > 1.0) norm_ent = 1.0;
      double dkl_pos = (dkl > 0.0) ? dkl : 0.0;
      int conf = (int)MathFloor(255.0 * (1.0 - norm_ent) * MathExp(-0.5 * dkl_pos));
      if(conf < 0) conf = 0;
      if(conf > 255) conf = 255;
      m_reg = (m_reg & ~MASK_QUANT_CONFIDENCE) | (((ulong)(conf & 0xFF)) << 24);
     }

   int               GetQuantConfidence() const
     {
      return (int)((m_reg & MASK_QUANT_CONFIDENCE) >> 24);
     }

   //--- Phi_{M,F}(R_t) = ((R & M_req) == M_req) && ((R & M_forbid) == 0)
   bool              EvaluatePredicate(const ulong req_mask, const ulong forbid_mask) const
     {
      return (((m_reg & req_mask) == req_mask) && ((m_reg & forbid_mask) == 0));
     }
  };

//+------------------------------------------------------------------+
//| Microstructure Filters: Roll Spread, Kyle Lambda, Amihud, Session|
//+------------------------------------------------------------------+
class CMicrostructureFilter
  {
private:
   int               m_win;
   int               m_illiq_hist_cap;

   // Ring buffers for O(1) Roll & Kyle & Amihud
   double            m_dp[];
   double            m_sv[];       // signed tick volume: tick_vol * sign(C - O)
   double            m_illiq[];    // |r_i| / (tick_vol + eps)
   double            m_illiq_hist[];
   int               m_head;
   int               m_count;
   int               m_hist_head;
   int               m_hist_count;

   double            m_sum_dp;
   double            m_sum_dp_prev;
   double            m_sum_dp_dp_prev;
   double            m_sum_sv;
   double            m_sum_sv2;
   double            m_sum_dp_sv;
   double            m_sum_illiq;

   double            m_prev_close;
   bool              m_has_prev_close;

   double            m_roll_spread;
   double            m_kyle_lambda;
   double            m_amihud_illiq;
   double            m_amihud_p95;

   void              ResyncSums()
     {
      m_sum_dp = 0.0;
      m_sum_dp_prev = 0.0;
      m_sum_dp_dp_prev = 0.0;
      m_sum_sv = 0.0;
      m_sum_sv2 = 0.0;
      m_sum_dp_sv = 0.0;
      m_sum_illiq = 0.0;
      for(int i = 0; i < m_count; i++)
        {
         int idx = (m_head - 1 - i + m_win) % m_win;
         int prev_idx = (idx - 1 + m_win) % m_win;
         double dp = m_dp[idx];
         double dp_p = (i < m_count - 1) ? m_dp[prev_idx] : 0.0;
         m_sum_dp += dp;
         m_sum_dp_prev += dp_p;
         m_sum_dp_dp_prev += dp * dp_p;
         m_sum_sv += m_sv[idx];
         m_sum_sv2 += m_sv[idx] * m_sv[idx];
         m_sum_dp_sv += dp * m_sv[idx];
         m_sum_illiq += m_illiq[idx];
        }
     }

public:
                     CMicrostructureFilter()
     {
      m_win = 32;
      m_illiq_hist_cap = 200;
      m_head = 0;
      m_count = 0;
      m_hist_head = 0;
      m_hist_count = 0;
      m_sum_dp = 0.0;
      m_sum_dp_prev = 0.0;
      m_sum_dp_dp_prev = 0.0;
      m_sum_sv = 0.0;
      m_sum_sv2 = 0.0;
      m_sum_dp_sv = 0.0;
      m_sum_illiq = 0.0;
      m_prev_close = 0.0;
      m_has_prev_close = false;
      m_roll_spread = 0.0;
      m_kyle_lambda = 0.0;
      m_amihud_illiq = 0.0;
      m_amihud_p95 = 0.0;
     }

   void              Init(const int window = 32, const int illiq_hist = 200)
     {
      m_win = (window < 10) ? 10 : window;
      m_illiq_hist_cap = (illiq_hist < 50) ? 50 : illiq_hist;
      ArrayResize(m_dp, m_win);
      ArrayResize(m_sv, m_win);
      ArrayResize(m_illiq, m_win);
      ArrayResize(m_illiq_hist, m_illiq_hist_cap);
      ArrayInitialize(m_dp, 0.0);
      ArrayInitialize(m_sv, 0.0);
      ArrayInitialize(m_illiq, 0.0);
      ArrayInitialize(m_illiq_hist, 0.0);

      m_head = 0;
      m_count = 0;
      m_hist_head = 0;
      m_hist_count = 0;
      m_sum_dp = 0.0;
      m_sum_dp_prev = 0.0;
      m_sum_dp_dp_prev = 0.0;
      m_sum_sv = 0.0;
      m_sum_sv2 = 0.0;
      m_sum_dp_sv = 0.0;
      m_sum_illiq = 0.0;
      m_prev_close = 0.0;
      m_has_prev_close = false;
      m_roll_spread = 0.0;
      m_kyle_lambda = 0.0;
      m_amihud_illiq = 0.0;
      m_amihud_p95 = 0.0;
     }

   void              UpdateBar(const double open_p, const double close_p, const long tick_vol)
     {
      if(!m_has_prev_close || m_prev_close <= 0.0 || close_p <= 0.0)
        {
         m_prev_close = close_p;
         m_has_prev_close = (close_p > 0.0);
         return;
        }

      double dp = close_p - m_prev_close;
      double log_ret = MathAbs(MathLog(close_p / m_prev_close));
      double dir = (close_p > open_p) ? 1.0 : ((close_p < open_p) ? -1.0 : 0.0);
      double sv = ((double)MathMax(tick_vol, (long)1)) * dir;
      double illiq = log_ret / ((double)MathMax(tick_vol, (long)1) + 1e-9);

      m_prev_close = close_p;

      m_dp[m_head] = dp;
      m_sv[m_head] = sv;
      m_illiq[m_head] = illiq;
      m_head = (m_head + 1) % m_win;
      if(m_count < m_win)
         m_count++;

      // Push into Amihud history for 95th percentile
      m_illiq_hist[m_hist_head] = illiq;
      m_hist_head = (m_hist_head + 1) % m_illiq_hist_cap;
      if(m_hist_count < m_illiq_hist_cap)
         m_hist_count++;

      // Compute exact window sums (win <= 64, tiny O(1) bounded loop)
      ResyncSums();

      if(m_count >= 4)
        {
         double n = (double)m_count;
         double cov_roll = (m_sum_dp_dp_prev / n) - (m_sum_dp / n) * (m_sum_dp_prev / n);
         m_roll_spread = (cov_roll < 0.0) ? (2.0 * MathSqrt(-cov_roll)) : 0.0;

         double var_sv = (m_sum_sv2 / n) - (m_sum_sv / n) * (m_sum_sv / n);
         double cov_kyle = (m_sum_dp_sv / n) - (m_sum_dp / n) * (m_sum_sv / n);
         m_kyle_lambda = (var_sv > 1e-12) ? (cov_kyle / var_sv) : 0.0;

         m_amihud_illiq = m_sum_illiq / n;
        }

      if(m_hist_count >= 20)
        {
         double tmp[];
         ArrayResize(tmp, m_hist_count);
         for(int i = 0; i < m_hist_count; i++)
            tmp[i] = m_illiq_hist[i];
         ArraySort(tmp);
         int p95_idx = (int)MathFloor(0.95 * (m_hist_count - 1));
         m_amihud_p95 = tmp[p95_idx];
        }
     }

   double            GetRollSpread() const { return m_roll_spread; }
   double            GetKyleLambda() const { return m_kyle_lambda; }
   double            GetAmihudIlliq() const { return m_amihud_illiq; }
   bool              IsIlliquidSpike() const
     {
      return (m_hist_count >= 20 && m_amihud_p95 > 0.0 && m_amihud_illiq > m_amihud_p95);
     }

   //--- Verify SYMBOL_TRADE_MODE_FULL & active MT5 trade session for modify/close safety
   static bool       IsMarketTradeableNow(const string sym)
     {
      long trade_mode = SymbolInfoInteger(sym, SYMBOL_TRADE_MODE);
      if(trade_mode != SYMBOL_TRADE_MODE_FULL)
         return false;

      datetime now_srv = TimeCurrent();
      if(now_srv <= 0)
         return false;

      MqlDateTime dt;
      TimeToStruct(now_srv, dt);
      ENUM_DAY_OF_WEEK dow = (ENUM_DAY_OF_WEEK)dt.day_of_week;
      uint sec_of_day = (uint)(dt.hour * 3600 + dt.min * 60 + dt.sec);

      datetime from_t = 0, to_t = 0;
      for(uint idx = 0; idx < 8; idx++)
        {
         if(!SymbolInfoSessionTrade(sym, dow, idx, from_t, to_t))
            break;
         uint s_from = (uint)(from_t % 86400);
         uint s_to   = (uint)(to_t % 86400);
         if(s_to == 0 && to_t > 0)
            s_to = 86400;
         if(sec_of_day >= s_from && sec_of_day < s_to)
            return true;
        }
      return false;
     }

   //--- Session window [start_hour, end_hour] & rollover blackout 03:45-05:15 (UTC+7)
   static bool       IsSessionActive(const string sym, const int start_hour, const int end_hour,
                                     const int tz_offset_hours = 7, const bool enforce_window = true)
     {
      if(!IsMarketTradeableNow(sym))
         return false;
      if(!enforce_window)
         return true;

      datetime gmt = TimeGMT();
      if(gmt <= 0)
         gmt = TimeCurrent();
      datetime local_t = gmt + (datetime)(tz_offset_hours * 3600);
      MqlDateTime dt;
      TimeToStruct(local_t, dt);

      int mins = dt.hour * 60 + dt.min;
      // Hard rollover blackout 03:45 - 05:15 UTC+7
      if(mins >= (3 * 60 + 45) && mins <= (5 * 60 + 15))
         return false;

      if(start_hour == end_hour)
         return true;
      if(start_hour < end_hour)
         return (dt.hour >= start_hour && dt.hour < end_hour);
      // Overnight wrap
      return (dt.hour >= start_hour || dt.hour < end_hour);
     }

   //--- Dynamic spread cap (doc 08)
   bool              IsSpreadOK(const string sym, const double max_spread_pts,
                                const double atr14, const double alpha_sp = 0.08) const
     {
      double pt = SymbolInfoDouble(sym, SYMBOL_POINT);
      if(pt <= 0.0)
         return false;
      long spread_pts = SymbolInfoInteger(sym, SYMBOL_SPREAD);
      double dyn_cap_pts = (atr14 > 0.0) ? (alpha_sp * (atr14 / pt)) : max_spread_pts;
      double eff_cap_pts = MathMin(max_spread_pts, dyn_cap_pts);
      if(eff_cap_pts < 5.0)
         eff_cap_pts = max_spread_pts;
      if((double)spread_pts > eff_cap_pts)
         return false;

      // Guard against excessive Roll effective spread vs ATR
      if(atr14 > 0.0 && m_count >= 16 && m_roll_spread > 0.45 * atr14)
         return false;

      return true;
     }

   //--- MT5 Economic Calendar high-impact news window (+/- 30 mins for USD/EUR/GBP)
   static bool       IsNewsClear(const bool enable_news_filter, const int window_mins = 30)
     {
      if(!enable_news_filter)
         return true;

      datetime now_srv = TimeCurrent();
      datetime from_t = now_srv - window_mins * 60;
      datetime to_t   = now_srv + window_mins * 60;
      MqlCalendarValue values[];

      ResetLastError();
      bool ok = CalendarValueHistory(values, from_t, to_t, NULL, NULL);
      if(!ok)
        {
         // Strategy Tester often has no calendar DB; avoid permanent lockout in tester
         if(MQLInfoInteger(MQL_TESTER) != 0)
            return true;
         return true;
        }

      int total = ArraySize(values);
      for(int i = 0; i < total; i++)
        {
         MqlCalendarEvent ev;
         if(!CalendarEventById(values[i].event_id, ev))
            continue;
         if(ev.importance != CALENDAR_IMPORTANCE_HIGH)
            continue;
         MqlCalendarCountry ctry;
         if(!CalendarCountryById(ev.country_id, ctry))
            continue;
         if(ctry.currency == "USD" || ctry.currency == "EUR" || ctry.currency == "GBP")
            return false;
        }
      return true;
     }
  };

#endif // __QM5H_GATE_REGISTER_MQH__
