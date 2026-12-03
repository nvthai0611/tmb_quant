//+------------------------------------------------------------------+
//|                                               CRiskTargeting.mqh |
//|   Merton/Fractional Kelly, EWMA Vol Targeting, EVT/CVaR DCA Cap, |
//|           Margin Guard & Hard Equity Cut (docs 04, 12, 14, 15)   |
//+------------------------------------------------------------------+
#ifndef __QM5H_RISK_TARGETING_MQH__
#define __QM5H_RISK_TARGETING_MQH__

#property strict

#include "CBinaryConfig.mqh"

class CRiskTargeting
  {
private:
   double            m_peak_equity;
   double            m_max_single_risk_pct;
   double            m_min_margin_level_pct;
   double            m_dkl_drift_th;
   string            m_gv_peak_key;

public:
                     CRiskTargeting()
     {
      m_peak_equity = 0.0;
      m_max_single_risk_pct = 2.0;
      m_min_margin_level_pct = 500.0;
      m_dkl_drift_th = 0.35;
      m_gv_peak_key = "QM5H_PEAK_EQ";
     }

   void              Init(const string sym, const uint magic, const double max_single_risk_pct = 2.0,
                          const double min_margin_level_pct = 500.0, const double dkl_drift_th = 0.35)
     {
      m_max_single_risk_pct  = (max_single_risk_pct > 0.1) ? max_single_risk_pct : 2.0;
      m_min_margin_level_pct = (min_margin_level_pct >= 100.0) ? min_margin_level_pct : 500.0;
      m_dkl_drift_th         = (dkl_drift_th > 0.05) ? dkl_drift_th : 0.35;
      m_gv_peak_key          = "QM5H_PEAK_" + sym + "_" + IntegerToString((long)magic);

      double eq = AccountInfoDouble(ACCOUNT_EQUITY);
      if(MQLInfoInteger(MQL_TESTER) == 0 && GlobalVariableCheck(m_gv_peak_key))
        {
         double gv_peak = GlobalVariableGet(m_gv_peak_key);
         m_peak_equity = MathMax(gv_peak, eq);
        }
      else
        {
         m_peak_equity = eq;
        }
     }

   void              UpdateEquityPeak()
     {
      double eq = AccountInfoDouble(ACCOUNT_EQUITY);
      if(eq > m_peak_equity)
        {
         m_peak_equity = eq;
         if(MQLInfoInteger(MQL_TESTER) == 0)
            GlobalVariableSet(m_gv_peak_key, m_peak_equity);
        }
     }

   //--- Called after Kill-Switch cooldown expires while flat so trading can resume cleanly
   void              ResetEquityBaseline()
     {
      double eq = AccountInfoDouble(ACCOUNT_EQUITY);
      m_peak_equity = eq;
      if(MQLInfoInteger(MQL_TESTER) == 0)
         GlobalVariableSet(m_gv_peak_key, m_peak_equity);
     }

   double            GetPeakEquity() const { return m_peak_equity; }

   double            GetDrawdownPct() const
     {
      if(m_peak_equity <= 0.0)
         return 0.0;
      double eq = AccountInfoDouble(ACCOUNT_EQUITY);
      double dd = (m_peak_equity - eq) / m_peak_equity * 100.0;
      return (dd > 0.0) ? dd : 0.0;
     }

   bool              IsDrawdownOK(const double hard_cut_pct) const
     {
      return (GetDrawdownPct() < hard_cut_pct);
     }

   bool              IsHardEquityCutTriggered(const double hard_cut_pct) const
     {
      return (GetDrawdownPct() >= hard_cut_pct);
     }

   //--- Tick-size & Tick-value lot normalization (doc 04)
   static double     NormalizeLot(const string sym, const double raw_lots)
     {
      double min_lot  = SymbolInfoDouble(sym, SYMBOL_VOLUME_MIN);
      double max_lot  = SymbolInfoDouble(sym, SYMBOL_VOLUME_MAX);
      double step_lot = SymbolInfoDouble(sym, SYMBOL_VOLUME_STEP);

      if(min_lot <= 0.0)  min_lot = 0.01;
      if(max_lot < min_lot) max_lot = min_lot;
      if(step_lot <= 0.0) step_lot = 0.01;

      double lots = raw_lots;
      if(!MathIsValidNumber(lots) || lots <= 0.0)
         lots = min_lot;

      double steps = MathFloor((lots + 1e-12) / step_lot);
      double normed = steps * step_lot;
      if(normed < min_lot) normed = min_lot;
      if(normed > max_lot) normed = max_lot;

      int vol_digits = 2;
      if(step_lot >= 1.0) vol_digits = 0;
      else if(step_lot >= 0.1) vol_digits = 1;
      else if(step_lot >= 0.01) vol_digits = 2;
      else vol_digits = 3;

      return NormalizeDouble(normed, vol_digits);
     }

   static double     GetTickValuePerPriceUnit(const string sym)
     {
      double tick_size  = SymbolInfoDouble(sym, SYMBOL_TRADE_TICK_SIZE);
      double tick_value = SymbolInfoDouble(sym, SYMBOL_TRADE_TICK_VALUE);
      if(tick_size <= 0.0 || tick_value <= 0.0)
         return 0.0;
      return (tick_value / tick_size);
     }

   //--- Single-order risk lot sizing with Fractional Kelly & EWMA Vol Targeting (doc 14)
   double            ComputeSingleEngineLot(const string sym, const SQM5HPreset &preset,
                                            const double sl_dist, const double ann_vol,
                                            const double dkl) const
     {
      double val_per_unit = GetTickValuePerPriceUnit(sym);
      if(val_per_unit <= 0.0 || sl_dist <= 0.0)
         return NormalizeLot(sym, 0.01);

      double eq = MathMax(AccountInfoDouble(ACCOUNT_EQUITY), 0.0);
      double vol_safe = MathMax(ann_vol, 1e-4);
      double w_vol = preset.target_ann_vol / vol_safe;
      if(w_vol < 0.35) w_vol = 0.35;
      if(w_vol > 1.50) w_vol = 1.50;

      // Apply 50% Kelly penalty when D_KL regime drift exceeds threshold (doc 13)
      double kelly_eff = preset.kelly_fraction * ((dkl > m_dkl_drift_th) ? 0.5 : 1.0);
      double risk_cap  = m_max_single_risk_pct / 100.0;
      double risk_frac = MathMin(kelly_eff * 0.05 * w_vol, risk_cap);
      if(risk_frac <= 0.0)
         risk_frac = 0.0025;

      double risk_usd = eq * risk_frac;
      double raw_lots = risk_usd / (sl_dist * val_per_unit);
      return NormalizeLot(sym, raw_lots);
     }

   //--- Compute base lot & effective max DCA layers K_eff under Hard Equity Cut budget (doc 12)
   void              ComputeDcaPlan(const string sym, const SQM5HPreset &preset,
                                    const double ann_vol, const double dkl,
                                    const double survive_dist, double &out_base_lot,
                                    int &out_k_eff) const
     {
      double min_lot = SymbolInfoDouble(sym, SYMBOL_VOLUME_MIN);
      if(min_lot <= 0.0) min_lot = 0.01;

      double val_per_unit = GetTickValuePerPriceUnit(sym);
      if(val_per_unit <= 0.0 || survive_dist <= 0.0)
        {
         out_base_lot = min_lot;
         out_k_eff = 1;
         return;
        }

      double eq = MathMax(AccountInfoDouble(ACCOUNT_EQUITY), 0.0);
      double l_max = (preset.hard_equity_cut_pct / 100.0) * eq;

      double vol_safe = MathMax(ann_vol, 1e-4);
      double w_vol = preset.target_ann_vol / vol_safe;
      if(w_vol < 0.35) w_vol = 0.35;
      if(w_vol > 1.50) w_vol = 1.50;

      double kelly_eff = preset.kelly_fraction * ((dkl > m_dkl_drift_th) ? 0.5 : 1.0);

      // Compute weighted risk factor sum across K layers assuming progressive entry spacing
      int k_max = preset.max_dca_layers;
      double geom_sum = 0.0;
      for(int k = 0; k < k_max; k++)
        {
         double frac_dist = 1.0 - 0.15 * (double)k;
         if(frac_dist < 0.25) frac_dist = 0.25;
         geom_sum += MathPow(preset.dca_lot_mult, (double)k) * frac_dist;
        }
      if(geom_sum <= 0.0) geom_sum = 1.0;

      double raw_base = (l_max * MathMin(1.0, kelly_eff * 2.0 * w_vol)) / (geom_sum * survive_dist * val_per_unit);
      double base_lot = NormalizeLot(sym, raw_base);

      // Verify budget invariant; step down base_lot or solve K_eff downward if needed
      out_k_eff = k_max;
      while(out_k_eff > 1)
        {
         double worst_loss = 0.0;
         for(int k = 0; k < out_k_eff; k++)
           {
            double q_k = NormalizeLot(sym, base_lot * MathPow(preset.dca_lot_mult, (double)k));
            double frac_dist = 1.0 - 0.15 * (double)k;
            if(frac_dist < 0.25) frac_dist = 0.25;
            worst_loss += q_k * val_per_unit * (survive_dist * frac_dist);
           }
         if(worst_loss <= l_max)
            break;

         if(base_lot > min_lot + 1e-9)
           {
            double step_lot = SymbolInfoDouble(sym, SYMBOL_VOLUME_STEP);
            if(step_lot <= 0.0) step_lot = 0.01;
            base_lot = NormalizeLot(sym, MathMax(min_lot, base_lot - step_lot));
           }
         else
           {
            out_k_eff--;
           }
        }
      out_base_lot = base_lot;
     }

   //--- Projected Margin Level Guard >= 500% (doc 12)
   bool              IsMarginOK(const string sym, const ENUM_ORDER_TYPE order_type,
                                const double lots, const double price) const
     {
      double equity = AccountInfoDouble(ACCOUNT_EQUITY);
      double used_margin = AccountInfoDouble(ACCOUNT_MARGIN);
      if(equity <= 0.0)
         return false;

      double new_margin = 0.0;
      if(lots > 0.0 && price > 0.0)
        {
         if(!OrderCalcMargin(order_type, sym, lots, price, new_margin))
            return false;
        }

      double proj_margin = used_margin + new_margin;
      if(proj_margin <= 1e-9)
         return true;

      double proj_level = (equity / proj_margin) * 100.0;
      return (proj_level >= m_min_margin_level_pct);
     }
  };

#endif // __QM5H_RISK_TARGETING_MQH__
