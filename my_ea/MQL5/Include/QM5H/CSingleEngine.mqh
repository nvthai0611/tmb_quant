//+------------------------------------------------------------------+
//|                                                CSingleEngine.mqh |
//|   Engine A: Impulse Trend Control, Atomic SL/TP & 3-Phase Ratchet|
//|                        Matches docs 06, 07                       |
//+------------------------------------------------------------------+
#ifndef __QM5H_SINGLE_ENGINE_MQH__
#define __QM5H_SINGLE_ENGINE_MQH__

#property strict

#include <Trade\Trade.mqh>
#include "CBinaryConfig.mqh"
#include "CGateRegister.mqh"
#include "CQuantEstimators.mqh"
#include "CRiskTargeting.mqh"

class CSingleEngine
  {
private:
   CTrade            m_trade;
   string            m_sym;
   uint              m_magic;

   ulong             m_active_ticket;
   int               m_active_dir;    // +1 Long, -1 Short, 0 None
   double            m_entry_price;
   double            m_sl0_dist;
   double            m_max_r_excursion;
   bool              m_be_armed;
   bool              m_trail_active;
   double            m_chandelier_k;

   static string     GVKeySL0(const ulong ticket) { return "QM5H_SL0_" + IntegerToString((long)ticket); }
   static string     GVKeyMFE(const ulong ticket) { return "QM5H_MFE_" + IntegerToString((long)ticket); }

   void              SaveTicketState(const ulong ticket) const
     {
      if(ticket == 0 || MQLInfoInteger(MQL_TESTER) != 0)
         return;
      GlobalVariableSet(GVKeySL0(ticket), m_sl0_dist);
      GlobalVariableSet(GVKeyMFE(ticket), m_max_r_excursion);
     }

   void              ClearTicketState(const ulong ticket) const
     {
      if(ticket == 0 || MQLInfoInteger(MQL_TESTER) != 0)
         return;
      GlobalVariableDel(GVKeySL0(ticket));
      GlobalVariableDel(GVKeyMFE(ticket));
     }

   static bool       IsSingleComment(const string cmt)
     {
      return (StringFind(cmt, "QM5H_A_") == 0);
     }

public:
                     CSingleEngine()
     {
      m_sym = "";
      m_magic = 0;
      m_active_ticket = 0;
      m_active_dir = 0;
      m_entry_price = 0.0;
      m_sl0_dist = 0.0;
      m_max_r_excursion = 0.0;
      m_be_armed = false;
      m_trail_active = false;
      m_chandelier_k = 2.2;
     }

   void              Init(const string sym, const uint magic, const double chandelier_k = 2.2)
     {
      m_sym = sym;
      m_magic = magic;
      m_chandelier_k = (chandelier_k > 0.5) ? chandelier_k : 2.2;
      m_trade.SetExpertMagicNumber(m_magic);
      m_trade.SetTypeFillingBySymbol(m_sym);
      m_trade.SetDeviationInPoints(20);
      ResetState();
     }

   void              ResetState()
     {
      if(m_active_ticket != 0)
         ClearTicketState(m_active_ticket);
      m_active_ticket = 0;
      m_active_dir = 0;
      m_entry_price = 0.0;
      m_sl0_dist = 0.0;
      m_max_r_excursion = 0.0;
      m_be_armed = false;
      m_trail_active = false;
     }

   bool              HasActivePosition() const { return (m_active_ticket != 0); }
   int               GetActiveDir() const { return m_active_dir; }
   bool              IsBeArmed() const { return m_be_armed; }
   bool              IsTrailActive() const { return m_trail_active; }

   //--- Rehydrate state from terminal open positions
   bool              Rehydrate(const double fallback_atr14)
     {
      m_active_ticket = 0;
      m_active_dir = 0;
      m_entry_price = 0.0;
      m_sl0_dist = 0.0;
      m_max_r_excursion = 0.0;
      m_be_armed = false;
      m_trail_active = false;

      int total = PositionsTotal();
      for(int i = 0; i < total; i++)
        {
         ulong ticket = PositionGetTicket(i);
         if(ticket == 0 || !PositionSelectByTicket(ticket))
            continue;
         if(PositionGetString(POSITION_SYMBOL) != m_sym)
            continue;
         if((uint)PositionGetInteger(POSITION_MAGIC) != m_magic)
            continue;
         string cmt = PositionGetString(POSITION_COMMENT);
         if(!IsSingleComment(cmt))
            continue;

         ENUM_POSITION_TYPE ptype = (ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE);
         m_active_ticket = ticket;
         m_active_dir = (ptype == POSITION_TYPE_BUY) ? 1 : -1;
         m_entry_price = PositionGetDouble(POSITION_PRICE_OPEN);
         double sl = PositionGetDouble(POSITION_SL);

         if(MQLInfoInteger(MQL_TESTER) == 0 && GlobalVariableCheck(GVKeySL0(ticket)))
            m_sl0_dist = GlobalVariableGet(GVKeySL0(ticket));
         else if(sl > 0.0)
            m_sl0_dist = MathAbs(m_entry_price - sl);
         else
            m_sl0_dist = MathMax(fallback_atr14 * 1.5, SymbolInfoDouble(m_sym, SYMBOL_POINT) * 100.0);

         if(MQLInfoInteger(MQL_TESTER) == 0 && GlobalVariableCheck(GVKeyMFE(ticket)))
            m_max_r_excursion = GlobalVariableGet(GVKeyMFE(ticket));

         // Infer armed flags from current SL relative to entry
         if(sl > 0.0)
           {
            if(m_active_dir > 0 && sl >= m_entry_price)
               m_be_armed = true;
            if(m_active_dir < 0 && sl <= m_entry_price)
               m_be_armed = true;
           }
         if(m_max_r_excursion >= 2.0)
            m_trail_active = true;
         return true;
        }
      return false;
     }

   //--- Sync whether tracked position is still open
   bool              SyncOpenStatus()
     {
      if(m_active_ticket == 0)
         return false;
      if(PositionSelectByTicket(m_active_ticket))
         return true;
      ResetState();
      return false;
     }

   //--- Evaluate Entry Signals on closed bar [1] & [2] (non-repaint)
   void              EvaluateSignals(const ENUM_TIMEFRAMES tf, const CQuantEstimators &est,
                                     const CGateRegister &reg, bool &out_sig_long, bool &out_sig_short) const
     {
      out_sig_long = false;
      out_sig_short = false;

      if(!reg.GetBit(BIT_REGIME_TREND_PERSISTENT))
         return;

      double close1 = iClose(m_sym, tf, 1);
      double high2  = iHigh(m_sym, tf, 2);
      double low2   = iLow(m_sym, tf, 2);
      if(close1 <= 0.0 || high2 <= 0.0 || low2 <= 0.0)
         return;

      double vel_norm   = est.GetKalmanVelNorm();
      double snr        = est.GetKalmanSNR();
      double z_inn      = est.GetKalmanZInn();
      double z_inn_prev = est.GetKalmanZInnPrev();

      // Long: Trend + HTF Bull + SNR > 0.25 (|v_norm|>0.50) + Pullback compression + Breakout
      if(reg.GetBit(BIT_REGIME_HTF_BULL) && vel_norm > 0.50 && snr > 0.25)
        {
         bool pullback_zone = (z_inn_prev >= -1.50 && z_inn_prev <= -0.25) || (z_inn >= -1.50 && z_inn <= -0.25);
         bool accel = (z_inn > z_inn_prev) && (close1 > high2);
         if(pullback_zone && accel)
            out_sig_long = true;
        }

      // Short: Trend + HTF Bear + SNR > 0.25 (v_norm<-0.50) + Pullback compression + Breakdown
      if(reg.GetBit(BIT_REGIME_HTF_BEAR) && vel_norm < -0.50 && snr > 0.25)
        {
         bool pullback_zone = (z_inn_prev >= 0.25 && z_inn_prev <= 1.50) || (z_inn >= 0.25 && z_inn <= 1.50);
         bool accel = (z_inn < z_inn_prev) && (close1 < low2);
         if(pullback_zone && accel)
            out_sig_short = true;
        }
     }

   //--- Execute atomic entry with SL/TP (doc 06)
   bool              TryEnter(const int dir, const ENUM_TIMEFRAMES tf, const SQM5HPreset &preset,
                              const CQuantEstimators &est, const CRiskTargeting &risk,
                              const double atr14, string &out_note)
     {
      if(m_active_ticket != 0 || (dir != 1 && dir != -1))
         return false;

      if(!CMicrostructureFilter::IsMarketTradeableNow(m_sym))
        {
         out_note = "Market not tradeable";
         return false;
        }

      double ask = SymbolInfoDouble(m_sym, SYMBOL_ASK);
      double bid = SymbolInfoDouble(m_sym, SYMBOL_BID);
      double pt  = SymbolInfoDouble(m_sym, SYMBOL_POINT);
      int digits = (int)SymbolInfoInteger(m_sym, SYMBOL_DIGITS);
      if(ask <= 0.0 || bid <= 0.0 || pt <= 0.0)
         return false;

      double entry_px = (dir > 0) ? ask : bid;
      double spread   = ask - bid;
      long stops_pts  = SymbolInfoInteger(m_sym, SYMBOL_TRADE_STOPS_LEVEL);
      double min_broker_sl = (double)stops_pts * pt + spread + 5.0 * pt;

      // Local structure distance over L=8 closed bars [1..8]
      double struct_dist = 0.0;
      if(dir > 0)
        {
         int idx_low = iLowest(m_sym, tf, MODE_LOW, 8, 1);
         double swing_low = (idx_low >= 1) ? iLow(m_sym, tf, idx_low) : entry_px;
         struct_dist = MathMax(0.0, entry_px - swing_low);
        }
      else
        {
         int idx_high = iHighest(m_sym, tf, MODE_HIGH, 8, 1);
         double swing_high = (idx_high >= 1) ? iHigh(m_sym, tf, idx_high) : entry_px;
         struct_dist = MathMax(0.0, swing_high - entry_px);
        }

      double sigma_price = est.GetSigmaPrice();
      double sqrt_s      = est.GetKalmanSqrtS();
      double min_sl      = MathMax(min_broker_sl, 0.8 * atr14);

      double sl_dist = min_sl;
      sl_dist = MathMax(sl_dist, struct_dist + 0.6 * atr14);
      sl_dist = MathMax(sl_dist, 2.0 * sqrt_s);
      sl_dist = MathMax(sl_dist, 1.8 * sigma_price);

      // Tail Volatility Rejection (doc 06)
      double max_sl_cap = MathMax(4.0 * atr14, 3.5 * sigma_price);
      if(sigma_price > 1e-6 && sl_dist > 3.5 * sigma_price && sl_dist > max_sl_cap)
        {
         out_note = "Rejected: Tail volatility jump SL too wide";
         return false;
        }
      if(sl_dist <= min_broker_sl)
         sl_dist = min_broker_sl + 10.0 * pt;

      double tp_dist = sl_dist * preset.single_rr_ratio;
      double sl_px = NormalizeDouble((dir > 0) ? (entry_px - sl_dist) : (entry_px + sl_dist), digits);
      double tp_px = NormalizeDouble((dir > 0) ? (entry_px + tp_dist) : (entry_px - tp_dist), digits);

      double lots = risk.ComputeSingleEngineLot(m_sym, preset, sl_dist, est.GetEwmaVolAnn(), est.GetDKL());
      ENUM_ORDER_TYPE otype = (dir > 0) ? ORDER_TYPE_BUY : ORDER_TYPE_SELL;
      if(!risk.IsMarginOK(m_sym, otype, lots, entry_px))
        {
         out_note = "Rejected: Margin level < 500%";
         return false;
        }

      string comment = (dir > 0) ? "QM5H_A_L" : "QM5H_A_S";
      bool sent = (dir > 0)
                  ? m_trade.Buy(lots, m_sym, ask, sl_px, tp_px, comment)
                  : m_trade.Sell(lots, m_sym, bid, sl_px, tp_px, comment);

      if(!sent || (m_trade.ResultRetcode() != TRADE_RETCODE_DONE && m_trade.ResultRetcode() != TRADE_RETCODE_PLACED))
        {
         out_note = StringFormat("OrderSend failed ret=%u (%s)", m_trade.ResultRetcode(), m_trade.ResultRetcodeDescription());
         return false;
        }

      // Bind opened position
      Rehydrate(atr14);
      if(m_active_ticket != 0)
        {
         m_sl0_dist = sl_dist;
         m_max_r_excursion = 0.0;
         m_be_armed = false;
         m_trail_active = false;
         SaveTicketState(m_active_ticket);
        }
      out_note = StringFormat("Opened %s lots=%.2f SL0=%.2f", comment, lots, sl_dist);
      return (m_active_ticket != 0);
     }

   //--- Tick-level Free-Boundary BE & Chandelier/Kalman Ratchet Trailing (doc 07)
   void              OnTickManage(const ENUM_TIMEFRAMES tf, const SQM5HPreset &preset,
                                  const CQuantEstimators &est, const double atr14)
     {
      if(m_active_ticket == 0)
         return;
      if(!PositionSelectByTicket(m_active_ticket))
        {
         ResetState();
         return;
        }
      if(!CMicrostructureFilter::IsMarketTradeableNow(m_sym))
         return;

      double pt = SymbolInfoDouble(m_sym, SYMBOL_POINT);
      int digits = (int)SymbolInfoInteger(m_sym, SYMBOL_DIGITS);
      double bid = SymbolInfoDouble(m_sym, SYMBOL_BID);
      double ask = SymbolInfoDouble(m_sym, SYMBOL_ASK);
      if(pt <= 0.0 || bid <= 0.0 || ask <= 0.0 || m_sl0_dist <= 0.0)
         return;

      double cur_px = (m_active_dir > 0) ? bid : ask;
      double cur_r  = ((double)m_active_dir * (cur_px - m_entry_price)) / m_sl0_dist;
      if(cur_r > m_max_r_excursion)
        {
         m_max_r_excursion = cur_r;
         SaveTicketState(m_active_ticket);
        }

      // Phase I: Hold initial SL
      if(m_max_r_excursion < preset.single_be_trigger_r)
         return;

      double cur_sl = PositionGetDouble(POSITION_SL);
      double cur_tp = PositionGetDouble(POSITION_TP);
      double target_sl = cur_sl;

      // Phase II: Arm Breakeven with friction lock
      if(!m_be_armed)
         m_be_armed = true;

      double be_sl = m_entry_price + (double)m_active_dir * (preset.single_be_lock_r * m_sl0_dist);
      if(m_active_dir > 0)
        {
         if(cur_sl <= 0.0 || be_sl > target_sl)
            target_sl = be_sl;
        }
      else
        {
         if(cur_sl <= 0.0 || be_sl < target_sl)
            target_sl = be_sl;
        }

      // Phase III: Chandelier / Kalman Ratchet Trailing (M_t >= 2.0R)
      if(m_max_r_excursion >= 2.0)
        {
         m_trail_active = true;
         double vol_band = MathMax(atr14, est.GetSigmaPrice());
         double kalman_p = est.GetKalmanPos();

         if(m_active_dir > 0)
           {
            int idx_h = iHighest(m_sym, tf, MODE_HIGH, 5, 1);
            double hi5 = (idx_h >= 1) ? iHigh(m_sym, tf, idx_h) : bid;
            double chand_sl = hi5 - m_chandelier_k * vol_band;
            double kalm_sl  = (kalman_p > 0.0) ? (kalman_p - 0.5 * atr14) : target_sl;
            double cand_sl  = MathMax(chand_sl, kalm_sl);
            if(cand_sl > target_sl)
               target_sl = cand_sl;
           }
         else
           {
            int idx_l = iLowest(m_sym, tf, MODE_LOW, 5, 1);
            double lo5 = (idx_l >= 1) ? iLow(m_sym, tf, idx_l) : ask;
            double chand_sl = lo5 + m_chandelier_k * vol_band;
            double kalm_sl  = (kalman_p > 0.0) ? (kalman_p + 0.5 * atr14) : target_sl;
            double cand_sl  = MathMin(chand_sl, kalm_sl);
            if(target_sl <= 0.0 || cand_sl < target_sl)
               target_sl = cand_sl;
           }
        }

      // Broker StopsLevel, FreezeLevel & Deadband checks (doc 07)
      double stops_dist  = (double)SymbolInfoInteger(m_sym, SYMBOL_TRADE_STOPS_LEVEL) * pt;
      double freeze_dist = (double)SymbolInfoInteger(m_sym, SYMBOL_TRADE_FREEZE_LEVEL) * pt;
      double min_dist    = MathMax(stops_dist, freeze_dist) + 2.0 * pt;
      double deadband    = MathMax(0.1 * atr14, 2.0 * MathMax(stops_dist, pt));

      target_sl = NormalizeDouble(target_sl, digits);
      if(m_active_dir > 0)
        {
         if(target_sl >= bid - min_dist)
            return;
         if(cur_sl > 0.0 && (target_sl - cur_sl) < deadband)
            return;
         if(cur_sl > 0.0 && MathAbs(bid - cur_sl) <= freeze_dist)
            return;
        }
      else
        {
         if(target_sl <= ask + min_dist)
            return;
         if(cur_sl > 0.0 && (cur_sl - target_sl) < deadband)
            return;
         if(cur_sl > 0.0 && MathAbs(cur_sl - ask) <= freeze_dist)
            return;
        }

      m_trade.PositionModify(m_active_ticket, target_sl, cur_tp);
     }
  };

#endif // __QM5H_SINGLE_ENGINE_MQH__
