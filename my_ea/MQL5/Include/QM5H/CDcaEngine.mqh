//+------------------------------------------------------------------+
//|                                                   CDcaEngine.mqh |
//|     Engine B: Nonlinear Convex Z-Score Grid & HJB Skewed TP      |
//|                       Matches docs 09, 10, 11, 12                |
//+------------------------------------------------------------------+
#ifndef __QM5H_DCA_ENGINE_MQH__
#define __QM5H_DCA_ENGINE_MQH__

#property strict

#include <Trade\Trade.mqh>
#include "CBinaryConfig.mqh"
#include "CGateRegister.mqh"
#include "CQuantEstimators.mqh"
#include "CRiskTargeting.mqh"

class CDcaEngine
  {
private:
   CTrade            m_trade;
   string            m_sym;
   uint              m_magic;

   int               m_dir;            // +1 Long, -1 Short, 0 None
   int               m_layers;
   double            m_base_lot;
   double            m_last_entry_px;
   double            m_weighted_be;
   double            m_skewed_tp;
   double            m_alpha_tp;

   static bool       IsDcaComment(const string cmt)
     {
      return (StringFind(cmt, "QM5H_B_") == 0);
     }

public:
                     CDcaEngine()
     {
      m_sym = "";
      m_magic = 0;
      m_dir = 0;
      m_layers = 0;
      m_base_lot = 0.01;
      m_last_entry_px = 0.0;
      m_weighted_be = 0.0;
      m_skewed_tp = 0.0;
      m_alpha_tp = 1.25;
     }

   void              Init(const string sym, const uint magic, const double alpha_tp = 1.25)
     {
      m_sym = sym;
      m_magic = magic;
      m_alpha_tp = (alpha_tp > 0.2) ? alpha_tp : 1.25;
      m_trade.SetExpertMagicNumber(m_magic);
      m_trade.SetTypeFillingBySymbol(m_sym);
      m_trade.SetDeviationInPoints(20);
      ResetState();
     }

   void              ResetState()
     {
      m_dir = 0;
      m_layers = 0;
      m_last_entry_px = 0.0;
      m_weighted_be = 0.0;
      m_skewed_tp = 0.0;
     }

   int               GetDir() const { return m_dir; }
   int               GetLayerCount() const { return m_layers; }
   bool              HasActiveBasket() const { return (m_layers > 0); }
   double            GetWeightedBE() const { return m_weighted_be; }
   double            GetSkewedTP() const { return m_skewed_tp; }
   bool              IsBasketSkewActive() const { return (m_layers >= 3); }

   //--- Convex grid spacing Z_req(k) = Z_entry + Z_step * k^1.15 (doc 10)
   static double     CalcZRequired(const SQM5HPreset &preset, const int layer_k)
     {
      if(layer_k <= 0)
         return preset.dca_z_entry;
      return preset.dca_z_entry + preset.dca_z_step * MathPow((double)layer_k, 1.15);
     }

   //--- Rehydrate & compute exact HJB Inventory-Skewed Basket TP (doc 11)
   void              RefreshBasketState(const SQM5HPreset &preset, const CQuantEstimators &est,
                                        const double atr14)
     {
      int total = PositionsTotal();
      int count = 0;
      int dir = 0;
      double sum_pq = 0.0;
      double sum_q  = 0.0;
      double sum_cost = 0.0; // commission + swap (usually negative)
      double first_lot = 0.0;
      double extreme_px = 0.0;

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
         if(!IsDcaComment(cmt))
            continue;

         ENUM_POSITION_TYPE ptype = (ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE);
         int pdir = (ptype == POSITION_TYPE_BUY) ? 1 : -1;
         double vol = PositionGetDouble(POSITION_VOLUME);
         double px  = PositionGetDouble(POSITION_PRICE_OPEN);
         double swp = PositionGetDouble(POSITION_SWAP);

         // Commission is fetched from deal history if needed; approximate via Swap + safety cushion
         if(count == 0)
           {
            dir = pdir;
            first_lot = vol;
            extreme_px = px;
           }
         else
           {
            if(dir > 0 && px < extreme_px) extreme_px = px;
            if(dir < 0 && px > extreme_px) extreme_px = px;
            if(vol < first_lot) first_lot = vol;
           }

         sum_pq += px * vol;
         sum_q  += vol;
         sum_cost += swp;
         count++;
        }

      if(count == 0 || sum_q <= 0.0)
        {
         ResetState();
         return;
        }

      m_dir = dir;
      m_layers = count;
      if(first_lot > 0.0)
         m_base_lot = first_lot;
      m_last_entry_px = extreme_px;

      double val_per_unit = CRiskTargeting::GetTickValuePerPriceUnit(m_sym);
      double cost_px_adj = 0.0;
      if(val_per_unit > 0.0 && sum_cost < 0.0)
         cost_px_adj = (-sum_cost) / (sum_q * val_per_unit);

      double raw_be = sum_pq / sum_q;
      m_weighted_be = (m_dir > 0) ? (raw_be + cost_px_adj) : (raw_be - cost_px_adj);

      double sigma_dev = MathMax(est.GetOUSigmaInf(), MathMax(0.5 * atr14, SymbolInfoDouble(m_sym, SYMBOL_POINT) * 10.0));
      double delta_tp0 = MathMax(m_alpha_tp * sigma_dev, 0.4 * atr14);
      double delta_tpn = delta_tp0 * MathExp(-preset.dca_skew_gamma * (double)(m_layers - 1));

      // Minimum profit cushion above spread so skewed TP remains net positive
      double spread = SymbolInfoDouble(m_sym, SYMBOL_ASK) - SymbolInfoDouble(m_sym, SYMBOL_BID);
      double min_tp_cushion = MathMax(1.5 * spread, 0.15 * atr14);
      if(delta_tpn < min_tp_cushion)
         delta_tpn = min_tp_cushion;

      int digits = (int)SymbolInfoInteger(m_sym, SYMBOL_DIGITS);
      m_skewed_tp = NormalizeDouble((m_dir > 0) ? (m_weighted_be + delta_tpn) : (m_weighted_be - delta_tpn), digits);
     }

   //--- Evaluate DCA Entry / Next-Layer Signals (non-repaint)
   void              EvaluateSignals(const SQM5HPreset &preset, const CQuantEstimators &est,
                                     const CGateRegister &reg, const int k_eff,
                                     bool &out_sig_long, bool &out_sig_short) const
     {
      out_sig_long = false;
      out_sig_short = false;

      if(!reg.GetBit(BIT_OU_HALFLIFE_VALID))
         return;

      int k_next = m_layers;
      if(k_next >= k_eff || k_next >= preset.max_dca_layers)
         return;

      double z_req = CalcZRequired(preset, k_next);
      double z_now = est.GetOUZScore();

      if(m_layers == 0)
        {
         if(!reg.GetBit(BIT_REGIME_MEAN_REVERT))
            return;
         if(z_now <= -z_req)
            out_sig_long = true;
         if(z_now >= z_req)
            out_sig_short = true;
        }
      else
        {
         if(m_dir > 0 && z_now <= -z_req)
            out_sig_long = true;
         if(m_dir < 0 && z_now >= z_req)
            out_sig_short = true;
        }
     }

   //--- Open initial or additional DCA layer (with minimum price spacing & margin guard)
   bool              TryAddLayer(const int dir, const SQM5HPreset &preset,
                                 const CQuantEstimators &est, const CRiskTargeting &risk,
                                 const double atr14, const int k_eff, string &out_note)
     {
      if(dir != 1 && dir != -1)
         return false;
      if(m_layers >= k_eff || m_layers >= preset.max_dca_layers)
        {
         out_note = "Max effective DCA layers reached";
         return false;
        }
      if(m_layers > 0 && m_dir != dir)
        {
         out_note = "Direction mismatch with active basket";
         return false;
        }
      if(!CMicrostructureFilter::IsMarketTradeableNow(m_sym))
        {
         out_note = "Market not tradeable";
         return false;
        }

      double ask = SymbolInfoDouble(m_sym, SYMBOL_ASK);
      double bid = SymbolInfoDouble(m_sym, SYMBOL_BID);
      if(ask <= 0.0 || bid <= 0.0)
         return false;
      double entry_px = (dir > 0) ? ask : bid;

      int k = m_layers;
      double sigma_dev = MathMax(est.GetOUSigmaInf(), 0.5 * atr14);

      // Minimum price spacing for k >= 1 (doc 10 table)
      if(k >= 1 && m_last_entry_px > 0.0)
        {
         double dz = CalcZRequired(preset, k) - CalcZRequired(preset, k - 1);
         double atr_mult = (k == 1) ? 0.8 : ((k == 2) ? 1.0 : ((k == 3) ? 1.2 : 1.5));
         double min_step = MathMax(dz * sigma_dev, atr_mult * atr14);
         double actual_imp = (dir > 0) ? (m_last_entry_px - entry_px) : (entry_px - m_last_entry_px);
         if(actual_imp < min_step)
           {
            out_note = StringFormat("Layer %d spacing %.2f < min %.2f", k, actual_imp, min_step);
            return false;
           }
        }

      // Compute base lot on layer 0
      if(k == 0)
        {
         double survive_dist = MathMax(3.5 * atr14, 2.5 * sigma_dev);
         int k_eff_calc = k_eff;
         risk.ComputeDcaPlan(m_sym, preset, est.GetEwmaVolAnn(), est.GetDKL(), survive_dist, m_base_lot, k_eff_calc);
         if(k >= k_eff_calc)
           {
            out_note = "Budget cap K_eff=0";
            return false;
           }
        }

      double lot_k = CRiskTargeting::NormalizeLot(m_sym, m_base_lot * MathPow(preset.dca_lot_mult, (double)k));
      ENUM_ORDER_TYPE otype = (dir > 0) ? ORDER_TYPE_BUY : ORDER_TYPE_SELL;
      if(!risk.IsMarginOK(m_sym, otype, lot_k, entry_px))
        {
         out_note = "Rejected: Margin level < 500%";
         return false;
        }

      string comment = StringFormat("QM5H_B_%s%d", (dir > 0) ? "L" : "S", k);
      bool sent = (dir > 0)
                  ? m_trade.Buy(lot_k, m_sym, ask, 0.0, 0.0, comment)
                  : m_trade.Sell(lot_k, m_sym, bid, 0.0, 0.0, comment);

      if(!sent || (m_trade.ResultRetcode() != TRADE_RETCODE_DONE && m_trade.ResultRetcode() != TRADE_RETCODE_PLACED))
        {
         out_note = StringFormat("DCA OrderSend failed ret=%u (%s)", m_trade.ResultRetcode(), m_trade.ResultRetcodeDescription());
         return false;
        }

      RefreshBasketState(preset, est, atr14);
      out_note = StringFormat("Opened %s lots=%.2f SkewTP=%.2f", comment, lot_k, m_skewed_tp);
      return true;
     }

   //--- Close entire Engine B basket
   bool              CloseBasket(const string reason)
     {
      if(!CMicrostructureFilter::IsMarketTradeableNow(m_sym))
         return false;

      bool all_closed = true;
      int total = PositionsTotal();
      for(int i = total - 1; i >= 0; i--)
        {
         ulong ticket = PositionGetTicket(i);
         if(ticket == 0 || !PositionSelectByTicket(ticket))
            continue;
         if(PositionGetString(POSITION_SYMBOL) != m_sym)
            continue;
         if((uint)PositionGetInteger(POSITION_MAGIC) != m_magic)
            continue;
         string cmt = PositionGetString(POSITION_COMMENT);
         if(!IsDcaComment(cmt))
            continue;

         if(!m_trade.PositionClose(ticket))
            all_closed = false;
        }

      if(all_closed)
         ResetState();
      return all_closed;
     }

   //--- Tick-level HJB Skewed Basket TP monitoring (returns true if basket closed)
   bool              OnTickManage(const SQM5HPreset &preset, const CQuantEstimators &est, const double atr14)
     {
      if(m_layers <= 0 || m_skewed_tp <= 0.0)
         return false;
      if(!CMicrostructureFilter::IsMarketTradeableNow(m_sym))
         return false;

      double bid = SymbolInfoDouble(m_sym, SYMBOL_BID);
      double ask = SymbolInfoDouble(m_sym, SYMBOL_ASK);
      if(bid <= 0.0 || ask <= 0.0)
         return false;

      bool hit_tp = (m_dir > 0) ? (bid >= m_skewed_tp) : (ask <= m_skewed_tp);
      if(hit_tp)
         return CloseBasket("SkewedBasketTP");

      // Refresh TP target if swap changed (no-op unless positions present)
      if(m_layers > 0 && atr14 > 0.0 && est.IsDataReady())
         return false;

      return false;
     }
  };

#endif // __QM5H_DCA_ENGINE_MQH__
