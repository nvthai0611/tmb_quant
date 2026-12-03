//+------------------------------------------------------------------+
//|                                               CHybridArbiter.mqh |
//|     Stochastic Hybrid Automaton, QBC1 Stack VM & Rehydration     |
//|                       Matches docs 13, 18, 20                    |
//+------------------------------------------------------------------+
#ifndef __QM5H_HYBRID_ARBITER_MQH__
#define __QM5H_HYBRID_ARBITER_MQH__

#property strict

#include <Trade\Trade.mqh>
#include "CBinaryConfig.mqh"
#include "CGateRegister.mqh"
#include "CQuantEstimators.mqh"
#include "CRiskTargeting.mqh"
#include "CSingleEngine.mqh"
#include "CDcaEngine.mqh"

//--- QBC1 VM Intents & Engines (matching tools/preset_codec.py & doc 18)
#define QBC_INTENT_FLAT      0
#define QBC_INTENT_LONG      1
#define QBC_INTENT_SHORT     2

#define QBC_ENGINE_NONE      0
#define QBC_ENGINE_SINGLE_A  1
#define QBC_ENGINE_DCA_B     2

//--- QBC1 Feature IDs (doc 18)
#define FEAT_HURST           0
#define FEAT_VAR_RATIO       1
#define FEAT_KALMAN_VEL_NORM 2
#define FEAT_Z_SCORE         3
#define FEAT_OU_HALFLIFE     4
#define FEAT_EWMA_VOL        5
#define FEAT_EQUITY_DD_PCT   6

//--- QBC1 Opcodes (doc 18)
#define OP_LOAD_REG_LOW32    0x01
#define OP_LOAD_FEATURE_F32  0x02
#define OP_PUSH_F32          0x03
#define OP_PUSH_U32          0x04
#define OP_AND_U32           0x10
#define OP_EQ_U32            0x11
#define OP_CMP_GT_F32        0x12
#define OP_CMP_LT_F32        0x13
#define OP_AND_BOOL          0x14
#define OP_OR_BOOL           0x15
#define OP_JZ                0x20
#define OP_JMP               0x21
#define OP_EMIT_INTENT       0x30
#define OP_HALT              0xFF

enum ENUM_ARB_STATE
  {
   ARB_IDLE = 0,
   ARB_SINGLE_ACTIVE = 1,
   ARB_DCA_ACTIVE = 2,
   ARB_DCA_FREEZE = 3,
   ARB_COOLDOWN = 4
  };

struct SVMValue
  {
   bool              is_u32;
   uint              u32;
   double            f64;
  };

class CHybridArbiter
  {
private:
   CTrade            m_trade;
   string            m_sym;
   uint              m_magic;
   ENUM_ARB_STATE    m_state;
   int               m_cooldown_rem;
   bool              m_kill_switch_tripped;
   int               m_k_eff;

   static uint       ReadU32LE(const uchar &code[], const int off)
     {
      return ((uint)code[off]) |
             ((uint)code[off + 1] << 8) |
             ((uint)code[off + 2] << 16) |
             ((uint)code[off + 3] << 24);
     }

   static short      ReadI16LE(const uchar &code[], const int off)
     {
      ushort u = (ushort)(((uint)code[off]) | ((uint)code[off + 1] << 8));
      return (short)u;
     }

   static double     ReadF32LE(const uchar &code[], const int off)
     {
      UFloat32Cast cast;
      cast.u32 = ReadU32LE(code, off);
      return (double)cast.f32;
     }

public:
                     CHybridArbiter()
     {
      m_sym = "";
      m_magic = 0;
      m_state = ARB_IDLE;
      m_cooldown_rem = 0;
      m_kill_switch_tripped = false;
      m_k_eff = 5;
     }

   void              Init(const string sym, const uint magic, const int max_layers)
     {
      m_sym = sym;
      m_magic = magic;
      m_state = ARB_IDLE;
      m_cooldown_rem = 0;
      m_kill_switch_tripped = false;
      m_k_eff = max_layers;
      m_trade.SetExpertMagicNumber(m_magic);
      m_trade.SetTypeFillingBySymbol(m_sym);
      m_trade.SetDeviationInPoints(30);
     }

   ENUM_ARB_STATE    GetState() const { return m_state; }
   int               GetCooldownRemaining() const { return m_cooldown_rem; }
   bool              IsKillSwitchTripped() const { return m_kill_switch_tripped; }
   int               GetEffectiveMaxLayers() const { return m_k_eff; }

   string            GetStateName() const
     {
      switch(m_state)
        {
         case ARB_IDLE:          return "IDLE";
         case ARB_SINGLE_ACTIVE: return "SINGLE_ACTIVE";
         case ARB_DCA_ACTIVE:    return "DCA_ACTIVE";
         case ARB_DCA_FREEZE:    return "DCA_FREEZE";
         case ARB_COOLDOWN:      return "COOLDOWN";
        }
      return "UNKNOWN";
     }

   //--- Small-step QBC1 Bytecode Stack VM (doc 18 & tools/preset_codec.py)
   static bool       RunQbcVm(const SQBCProgram &prog, const ulong reg64,
                              const double &feat[], int &out_intent, int &out_engine)
     {
      out_intent = QBC_INTENT_FLAT;
      out_engine = QBC_ENGINE_NONE;

      int code_len = (int)prog.code_len;
      if(code_len <= 0 || ArraySize(prog.code) < code_len)
         return false;

      SVMValue stack[32];
      int sp = 0;
      int pc = 0;
      int steps = 0;
      const int max_steps = code_len * 2 + 16;

      while(pc >= 0 && pc < code_len && steps < max_steps)
        {
         steps++;
         uchar op = prog.code[pc];

         if(op == OP_LOAD_REG_LOW32)
           {
            if(sp >= 32) return false;
            stack[sp].is_u32 = true;
            stack[sp].u32 = (uint)(reg64 & (ulong)0xFFFFFFFF);
            stack[sp].f64 = (double)stack[sp].u32;
            sp++;
            pc += 1;
           }
         else if(op == OP_LOAD_FEATURE_F32)
           {
            if(pc + 1 >= code_len || sp >= 32) return false;
            int fid = (int)prog.code[pc + 1];
            if(fid < 0 || fid >= ArraySize(feat)) return false;
            stack[sp].is_u32 = false;
            stack[sp].u32 = 0;
            stack[sp].f64 = feat[fid];
            sp++;
            pc += 2;
           }
         else if(op == OP_PUSH_F32)
           {
            if(pc + 4 >= code_len || sp >= 32) return false;
            stack[sp].is_u32 = false;
            stack[sp].u32 = 0;
            stack[sp].f64 = ReadF32LE(prog.code, pc + 1);
            sp++;
            pc += 5;
           }
         else if(op == OP_PUSH_U32)
           {
            if(pc + 4 >= code_len || sp >= 32) return false;
            stack[sp].is_u32 = true;
            stack[sp].u32 = ReadU32LE(prog.code, pc + 1);
            stack[sp].f64 = (double)stack[sp].u32;
            sp++;
            pc += 5;
           }
         else if(op == OP_AND_U32)
           {
            if(sp < 2) return false;
            uint b = stack[sp - 1].u32;
            uint a = stack[sp - 2].u32;
            sp--;
            stack[sp - 1].is_u32 = true;
            stack[sp - 1].u32 = (a & b);
            stack[sp - 1].f64 = (double)stack[sp - 1].u32;
            pc += 1;
           }
         else if(op == OP_EQ_U32)
           {
            if(sp < 2) return false;
            uint b = stack[sp - 1].u32;
            uint a = stack[sp - 2].u32;
            sp--;
            uint res = (a == b) ? 1U : 0U;
            stack[sp - 1].is_u32 = true;
            stack[sp - 1].u32 = res;
            stack[sp - 1].f64 = (double)res;
            pc += 1;
           }
         else if(op == OP_CMP_GT_F32)
           {
            if(sp < 2) return false;
            double b = stack[sp - 1].f64;
            double a = stack[sp - 2].f64;
            sp--;
            uint res = (a > b) ? 1U : 0U;
            stack[sp - 1].is_u32 = true;
            stack[sp - 1].u32 = res;
            stack[sp - 1].f64 = (double)res;
            pc += 1;
           }
         else if(op == OP_CMP_LT_F32)
           {
            if(sp < 2) return false;
            double b = stack[sp - 1].f64;
            double a = stack[sp - 2].f64;
            sp--;
            uint res = (a < b) ? 1U : 0U;
            stack[sp - 1].is_u32 = true;
            stack[sp - 1].u32 = res;
            stack[sp - 1].f64 = (double)res;
            pc += 1;
           }
         else if(op == OP_AND_BOOL)
           {
            if(sp < 2) return false;
            bool b = (stack[sp - 1].u32 != 0U);
            bool a = (stack[sp - 2].u32 != 0U);
            sp--;
            uint res = (a && b) ? 1U : 0U;
            stack[sp - 1].is_u32 = true;
            stack[sp - 1].u32 = res;
            stack[sp - 1].f64 = (double)res;
            pc += 1;
           }
         else if(op == OP_OR_BOOL)
           {
            if(sp < 2) return false;
            bool b = (stack[sp - 1].u32 != 0U);
            bool a = (stack[sp - 2].u32 != 0U);
            sp--;
            uint res = (a || b) ? 1U : 0U;
            stack[sp - 1].is_u32 = true;
            stack[sp - 1].u32 = res;
            stack[sp - 1].f64 = (double)res;
            pc += 1;
           }
         else if(op == OP_JZ)
           {
            if(pc + 2 >= code_len || sp < 1) return false;
            short rel = ReadI16LE(prog.code, pc + 1);
            uint cond = stack[sp - 1].u32;
            sp--;
            pc = (cond == 0U) ? (pc + 3 + (int)rel) : (pc + 3);
           }
         else if(op == OP_JMP)
           {
            if(pc + 2 >= code_len) return false;
            short rel = ReadI16LE(prog.code, pc + 1);
            pc = pc + 3 + (int)rel;
           }
         else if(op == OP_EMIT_INTENT)
           {
            if(pc + 2 >= code_len) return false;
            out_intent = (int)prog.code[pc + 1];
            out_engine = (int)prog.code[pc + 2];
            pc += 3;
           }
         else if(op == OP_HALT)
           {
            return true;
           }
         else
           {
            return false;
           }
        }
      return false;
     }

   //--- Close every open EA position on symbol (Hard Equity Cut emergency path)
   bool              CloseAllPositions()
     {
      if(!CMicrostructureFilter::IsMarketTradeableNow(m_sym))
         return false;

      bool ok = true;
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
         if(!m_trade.PositionClose(ticket))
            ok = false;
        }
      return ok;
     }

   //--- Crash-safe Rehydration on OnInit (doc 13)
   void              RehydrateFromTerminal(const SQM5HPreset &preset, const CQuantEstimators &est,
                                           const double atr14, CSingleEngine &single,
                                           CDcaEngine &dca, CGateRegister &reg)
     {
      bool has_single = single.Rehydrate(atr14);
      dca.RefreshBasketState(preset, est, atr14);
      bool has_dca = dca.HasActiveBasket();

      if(has_single && !has_dca)
         m_state = ARB_SINGLE_ACTIVE;
      else if(has_dca)
         m_state = ARB_DCA_ACTIVE;
      else
         m_state = ARB_IDLE;

      SyncExecutionBits(single, dca, reg);
     }

   void              SyncExecutionBits(const CSingleEngine &single, const CDcaEngine &dca,
                                       CGateRegister &reg) const
     {
      reg.SetBit(BIT_ARB_ENGINE_A_ACTIVE, (m_state == ARB_SINGLE_ACTIVE));
      reg.SetBit(BIT_ARB_ENGINE_B_ACTIVE, (m_state == ARB_DCA_ACTIVE || m_state == ARB_DCA_FREEZE));
      reg.SetBit(BIT_ARB_RECOVERY_FREEZE, (m_state == ARB_DCA_FREEZE));
      reg.SetDcaLayerCount(dca.GetLayerCount());

      reg.SetBit(BIT_EXEC_BE_ARMED, single.IsBeArmed());
      reg.SetBit(BIT_EXEC_TRAIL_ACTIVE, single.IsTrailActive());
      reg.SetBit(BIT_EXEC_BASKET_SKEW_ON, dca.IsBasketSkewActive());
      reg.SetBit(BIT_EXEC_KILL_SWITCH_TRIPPED, m_kill_switch_tripped);
     }

   //--- Tick-level Hard Equity Cut check
   bool              CheckTickHardEquityCut(const SQM5HPreset &preset, CRiskTargeting &risk,
                                            CSingleEngine &single, CDcaEngine &dca,
                                            CGateRegister &reg)
     {
      bool any_open = (single.HasActivePosition() || dca.HasActiveBasket());
      if(!any_open)
         return false;

      if(!risk.IsHardEquityCutTriggered(preset.hard_equity_cut_pct))
         return false;

      if(CloseAllPositions())
        {
         single.ResetState();
         dca.ResetState();
         m_kill_switch_tripped = true;
         m_state = ARB_COOLDOWN;
         m_cooldown_rem = MathMax(1, preset.cooldown_bars * 6);
         SyncExecutionBits(single, dca, reg);
         return true;
        }
      return false;
     }

   //--- Bar-close Hybrid Automaton Step (doc 13, 18, 20)
   void              OnNewBarStep(const ENUM_TIMEFRAMES tf, const SQM5HPreset &preset,
                                  const SQBCProgram &qbc, const bool use_qbc_vm,
                                  const CQuantEstimators &est, const CMicrostructureFilter &micro,
                                  CRiskTargeting &risk, CSingleEngine &single,
                                  CDcaEngine &dca, CGateRegister &reg,
                                  const double atr14, const bool verbose_log)
     {
      // 1. Reconcile active positions with terminal
      bool has_a = single.SyncOpenStatus();
      dca.RefreshBasketState(preset, est, atr14);
      bool has_b = dca.HasActiveBasket();

      // Detect position exit transitions into COOLDOWN
      if((m_state == ARB_SINGLE_ACTIVE && !has_a) ||
         ((m_state == ARB_DCA_ACTIVE || m_state == ARB_DCA_FREEZE) && !has_b))
        {
         m_state = ARB_COOLDOWN;
         m_cooldown_rem = MathMax(1, preset.cooldown_bars);
        }

      // Advance cooldown counter
      if(m_state == ARB_COOLDOWN)
        {
         if(m_cooldown_rem > 0)
            m_cooldown_rem--;
         if(m_cooldown_rem <= 0)
           {
            m_state = ARB_IDLE;
            if(m_kill_switch_tripped)
              {
               // Reset peak equity baseline after full 6x penalty cooldown while flat
               risk.ResetEquityBaseline();
               m_kill_switch_tripped = false;
              }
           }
        }

      // 2. Compute effective DCA layer cap K_eff under CVaR/HardCut
      double dummy_lot = 0.0;
      double sigma_dev = MathMax(est.GetOUSigmaInf(), 0.5 * atr14);
      double survive_dist = MathMax(3.5 * atr14, 2.5 * sigma_dev);
      risk.ComputeDcaPlan(m_sym, preset, est.GetEwmaVolAnn(), est.GetDKL(), survive_dist, dummy_lot, m_k_eff);

      // Update COOLDOWN_OK & DD_OK bits after possible state transition above
      reg.SetBit(BIT_GATE_COOLDOWN_OK, (m_state != ARB_COOLDOWN));
      reg.SetBit(BIT_GATE_DD_OK, risk.IsDrawdownOK(preset.hard_equity_cut_pct));

      // 3. Evaluate Engine A & Engine B entry signals
      bool sig_a_long = false, sig_a_short = false;
      single.EvaluateSignals(tf, est, reg, sig_a_long, sig_a_short);
      reg.SetBit(BIT_SIG_SINGLE_LONG_PULLBACK, sig_a_long);
      reg.SetBit(BIT_SIG_SINGLE_SHORT_PULLBACK, sig_a_short);

      bool sig_b_long = false, sig_b_short = false;
      dca.EvaluateSignals(preset, est, reg, m_k_eff, sig_b_long, sig_b_short);
      reg.SetBit(BIT_SIG_DCA_ZSCORE_LONG, sig_b_long);
      reg.SetBit(BIT_SIG_DCA_ZSCORE_SHORT, sig_b_short);

      // Lyapunov stability check for active DCA basket (doc 10 & 13)
      if(m_state == ARB_DCA_ACTIVE)
        {
         bool freeze_cond = (est.GetHurst() > 0.60) ||
                            !reg.GetBit(BIT_GATE_NEWS_CLEAR) ||
                            !reg.GetBit(BIT_GATE_VOL_NORMAL) ||
                            micro.IsIlliquidSpike();
         if(freeze_cond)
            m_state = ARB_DCA_FREEZE;
        }
      else if(m_state == ARB_DCA_FREEZE)
        {
         bool unfreeze_cond = (est.GetHurst() <= 0.55) &&
                              reg.GetBit(BIT_GATE_NEWS_CLEAR) &&
                              reg.GetBit(BIT_GATE_VOL_NORMAL) &&
                              !micro.IsIlliquidSpike();
         if(unfreeze_cond)
            m_state = ARB_DCA_ACTIVE;
        }

      SyncExecutionBits(single, dca, reg);

      // 4. Evaluate QBC1 Stack VM
      double feat[7];
      feat[FEAT_HURST]           = est.GetHurst();
      feat[FEAT_VAR_RATIO]       = est.GetVarRatio();
      feat[FEAT_KALMAN_VEL_NORM] = est.GetKalmanVelNorm();
      feat[FEAT_Z_SCORE]         = est.GetOUZScore();
      feat[FEAT_OU_HALFLIFE]     = est.GetOUHalfLife();
      feat[FEAT_EWMA_VOL]        = est.GetEwmaVolAnn();
      feat[FEAT_EQUITY_DD_PCT]   = risk.GetDrawdownPct();

      int vm_intent = QBC_INTENT_FLAT;
      int vm_engine = QBC_ENGINE_NONE;
      bool vm_ok = true;
      if(use_qbc_vm)
         vm_ok = RunQbcVm(qbc, reg.GetRaw(), feat, vm_intent, vm_engine);

      // 5. Required Operational Predicate (Phi_{M,F})
      bool ops_ok = reg.EvaluatePredicate(preset.gate_required_mask, 0);
      if(!ops_ok)
         return;

      string note = "";

      // 6. State Dispatch
      if(m_state == ARB_IDLE)
        {
         // Branch Engine A
         bool want_a_long  = reg.GetBit(BIT_SIG_SINGLE_LONG_PULLBACK);
         bool want_a_short = reg.GetBit(BIT_SIG_SINGLE_SHORT_PULLBACK);

         if(use_qbc_vm)
           {
            if(!vm_ok || vm_engine != QBC_ENGINE_SINGLE_A)
              {
               want_a_long = false;
               want_a_short = false;
              }
            else
              {
               want_a_long  = want_a_long  && (vm_intent == QBC_INTENT_LONG);
               want_a_short = want_a_short && (vm_intent == QBC_INTENT_SHORT);
              }
           }

         if(want_a_long || want_a_short)
           {
            int dir = want_a_long ? 1 : -1;
            if(single.TryEnter(dir, tf, preset, est, risk, atr14, note))
              {
               m_state = ARB_SINGLE_ACTIVE;
               SyncExecutionBits(single, dca, reg);
               if(verbose_log) Print("[QM5H] ", note);
               return;
              }
            else if(verbose_log && note != "")
              {
               Print("[QM5H] Engine A skip: ", note);
              }
           }

         // Branch Engine B (DCA) - block if Amihud illiquidity spike (doc 08)
         if(micro.IsIlliquidSpike())
            return;

         bool want_b_long  = reg.GetBit(BIT_SIG_DCA_ZSCORE_LONG);
         bool want_b_short = reg.GetBit(BIT_SIG_DCA_ZSCORE_SHORT);

         if(use_qbc_vm)
           {
            if(!vm_ok || vm_engine != QBC_ENGINE_DCA_B)
              {
               want_b_long = false;
               want_b_short = false;
              }
            else
              {
               want_b_long  = want_b_long  && (vm_intent == QBC_INTENT_LONG);
               want_b_short = want_b_short && (vm_intent == QBC_INTENT_SHORT);
              }
           }

         if(want_b_long || want_b_short)
           {
            int dir = want_b_long ? 1 : -1;
            if(dca.TryAddLayer(dir, preset, est, risk, atr14, m_k_eff, note))
              {
               m_state = ARB_DCA_ACTIVE;
               SyncExecutionBits(single, dca, reg);
               if(verbose_log) Print("[QM5H] ", note);
              }
            else if(verbose_log && note != "")
              {
               Print("[QM5H] Engine B skip: ", note);
              }
           }
        }
      else if(m_state == ARB_DCA_ACTIVE)
        {
         // Check adding subsequent layer k >= 1 in existing direction
         int cur_dir = dca.GetDir();
         bool want_add = ((cur_dir > 0 && reg.GetBit(BIT_SIG_DCA_ZSCORE_LONG)) ||
                          (cur_dir < 0 && reg.GetBit(BIT_SIG_DCA_ZSCORE_SHORT)));

         if(use_qbc_vm)
           {
            int req_intent = (cur_dir > 0) ? QBC_INTENT_LONG : QBC_INTENT_SHORT;
            want_add = want_add && vm_ok && (vm_engine == QBC_ENGINE_DCA_B) && (vm_intent == req_intent);
           }

         if(want_add && !micro.IsIlliquidSpike())
           {
            if(dca.TryAddLayer(cur_dir, preset, est, risk, atr14, m_k_eff, note))
              {
               SyncExecutionBits(single, dca, reg);
               if(verbose_log) Print("[QM5H] ", note);
              }
           }
        }
     }
  };

#endif // __QM5H_HYBRID_ARBITER_MQH__
