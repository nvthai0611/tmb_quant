//+------------------------------------------------------------------+
//|                                             CQuantEstimators.mqh |
//|   O(1) RingBuffer, Sliding Welford, Joseph Kalman, Hurst/DFA,    |
//|   Lo-MacKinlay VR(q), 2-State HMM, OU MLE + ADF, Garman-Klass,   |
//|   BNS Jump Test, CUSUM, EWMA Vol & KL-Divergence Drift           |
//|               Matches docs 03, 05, 06, 09, 13, 14, 15, 20        |
//+------------------------------------------------------------------+
#ifndef __QM5H_QUANT_ESTIMATORS_MQH__
#define __QM5H_QUANT_ESTIMATORS_MQH__

#property strict

#ifndef M_PI
#define M_PI 3.14159265358979323846
#endif

//+------------------------------------------------------------------+
//| Fixed-Capacity Circular Ring Buffer                              |
//+------------------------------------------------------------------+
class CRingBuffer
  {
private:
   double            m_buf[];
   int               m_cap;
   int               m_head;
   int               m_count;

public:
                     CRingBuffer() : m_cap(0), m_head(0), m_count(0) {}

   void              Init(const int capacity)
     {
      m_cap = (capacity < 2) ? 2 : capacity;
      ArrayResize(m_buf, m_cap);
      ArrayInitialize(m_buf, 0.0);
      m_head = 0;
      m_count = 0;
     }

   void              Push(const double val)
     {
      if(m_cap <= 0)
         return;
      m_buf[m_head] = val;
      m_head = (m_head + 1) % m_cap;
      if(m_count < m_cap)
         m_count++;
     }

   int               Count() const { return m_count; }
   int               Capacity() const { return m_cap; }
   bool              IsFull() const { return (m_cap > 0 && m_count == m_cap); }

   //--- lag=0 is newest, lag=1 is previous, ...
   double            Get(const int lag) const
     {
      if(lag < 0 || lag >= m_count || m_cap <= 0)
         return 0.0;
      int idx = (m_head - 1 - lag + m_cap) % m_cap;
      return m_buf[idx];
     }

   //--- chronological index i=0 (oldest) .. count-1 (newest)
   double            GetChrono(const int i) const
     {
      if(i < 0 || i >= m_count || m_cap <= 0)
         return 0.0;
      int oldest = (m_count < m_cap) ? 0 : m_head;
      int idx = (oldest + i) % m_cap;
      return m_buf[idx];
     }
  };

//+------------------------------------------------------------------+
//| O(1) Sliding-Window Welford Mean & Variance                      |
//+------------------------------------------------------------------+
class CWelfordWindow
  {
private:
   double            m_ring[];
   int               m_cap;
   int               m_head;
   int               m_count;
   int               m_updates;
   double            m_mean;
   double            m_m2;

   void              Resync()
     {
      double mean = 0.0;
      double m2 = 0.0;
      for(int i = 0; i < m_count; i++)
        {
         int oldest = (m_count < m_cap) ? 0 : m_head;
         double x = m_ring[(oldest + i) % m_cap];
         double d1 = x - mean;
         mean += d1 / (double)(i + 1);
         double d2 = x - mean;
         m2 += d1 * d2;
        }
      m_mean = mean;
      m_m2 = (m2 > 0.0) ? m2 : 0.0;
     }

public:
                     CWelfordWindow() : m_cap(0), m_head(0), m_count(0), m_updates(0), m_mean(0.0), m_m2(0.0) {}

   void              Init(const int window)
     {
      m_cap = (window < 2) ? 2 : window;
      ArrayResize(m_ring, m_cap);
      ArrayInitialize(m_ring, 0.0);
      m_head = 0;
      m_count = 0;
      m_updates = 0;
      m_mean = 0.0;
      m_m2 = 0.0;
     }

   void              Push(const double x_in)
     {
      if(m_cap <= 0)
         return;

      if(m_count < m_cap)
        {
         m_ring[m_head] = x_in;
         m_head = (m_head + 1) % m_cap;
         m_count++;
         double d1 = x_in - m_mean;
         m_mean += d1 / (double)m_count;
         double d2 = x_in - m_mean;
         m_m2 += d1 * d2;
        }
      else
        {
         double x_out = m_ring[m_head];
         m_ring[m_head] = x_in;
         m_head = (m_head + 1) % m_cap;

         double mean_old = m_mean;
         double mean_new = mean_old + (x_in - x_out) / (double)m_cap;
         m_m2 += (x_in - x_out) * ((x_in - mean_new) + (x_out - mean_old));
         m_mean = mean_new;
         if(m_m2 < 0.0)
            m_m2 = 0.0;
        }

      m_updates++;
      if((m_updates % 500) == 0)
         Resync();
     }

   int               Count() const { return m_count; }
   double            Mean() const { return m_mean; }
   double            Variance() const { return (m_count > 1) ? (m_m2 / (double)(m_count - 1)) : 0.0; }
   double            StdDev() const { return MathSqrt(MathMax(0.0, Variance())); }
  };

//+------------------------------------------------------------------+
//| 2-State Joseph-Form Kalman Filter + NIS Chi2 Outlier Gate        |
//+------------------------------------------------------------------+
class CKalmanFilter2D
  {
private:
   double            m_x0;       // position estimate p_t
   double            m_x1;       // velocity estimate v_t
   double            m_p00;
   double            m_p01;
   double            m_p10;
   double            m_p11;

   double            m_q_pos;
   double            m_q_vel;
   double            m_r_obs;
   bool              m_initialized;

   double            m_last_innov;
   double            m_last_S;
   double            m_last_nis;
   double            m_z_inn;
   double            m_z_inn_prev;
   double            m_vel_norm;
   double            m_snr;

public:
                     CKalmanFilter2D()
     {
      m_x0 = 0.0; m_x1 = 0.0;
      m_p00 = 1.0; m_p01 = 0.0; m_p10 = 0.0; m_p11 = 1.0;
      m_q_pos = 0.01; m_q_vel = 0.001; m_r_obs = 0.50;
      m_initialized = false;
      m_last_innov = 0.0; m_last_S = 1.0; m_last_nis = 0.0;
      m_z_inn = 0.0; m_z_inn_prev = 0.0;
      m_vel_norm = 0.0; m_snr = 0.0;
     }

   void              Init(const double q_pos, const double q_vel, const double r_obs)
     {
      m_q_pos = (q_pos > 1e-12) ? q_pos : 0.01;
      m_q_vel = (q_vel > 1e-12) ? q_vel : 0.001;
      m_r_obs = (r_obs > 1e-12) ? r_obs : 0.50;
      m_x0 = 0.0; m_x1 = 0.0;
      m_p00 = 1.0; m_p01 = 0.0; m_p10 = 0.0; m_p11 = 1.0;
      m_initialized = false;
      m_last_innov = 0.0; m_last_S = 1.0; m_last_nis = 0.0;
      m_z_inn = 0.0; m_z_inn_prev = 0.0;
      m_vel_norm = 0.0; m_snr = 0.0;
     }

   void              Update(const double y_obs)
     {
      if(!MathIsValidNumber(y_obs) || y_obs <= 0.0)
         return;

      if(!m_initialized)
        {
         m_x0 = y_obs;
         m_x1 = 0.0;
         m_p00 = m_r_obs;
         m_p01 = 0.0;
         m_p10 = 0.0;
         m_p11 = 0.1 * m_r_obs;
         m_initialized = true;
         return;
        }

      // 1. Time Update: F = [[1,1],[0,1]], P_pred = F * P * F^T + Q
      double x_pred0 = m_x0 + m_x1;
      double x_pred1 = m_x1;

      double fp00 = m_p00 + m_p10;
      double fp01 = m_p01 + m_p11;
      double fp10 = m_p10;
      double fp11 = m_p11;

      double pp00 = fp00 + fp01 + m_q_pos;
      double pp01 = fp01;
      double pp10 = fp10 + fp11;
      double pp11 = fp11 + m_q_vel;

      // 2. Innovation & Mahalanobis NIS chi^2 gate (99.9% quantile = 10.83)
      double innov = y_obs - x_pred0;
      double s_base = MathMax(pp00 + m_r_obs, 1e-12);
      double nis = (innov * innov) / s_base;

      double r_eff = m_r_obs;
      if(nis > 10.83)
         r_eff = m_r_obs * (nis / 10.83);

      double s_eff = MathMax(pp00 + r_eff, 1e-12);
      double k0 = pp00 / s_eff;
      double k1 = pp10 / s_eff;

      // 3. State Update
      m_x0 = x_pred0 + k0 * innov;
      m_x1 = x_pred1 + k1 * innov;

      // 4. Joseph-Form Covariance Update: P = A * P_pred * A^T + R_eff * K * K^T
      // where A = I - K * H = [[1 - k0, 0], [-k1, 1]]
      double a00 = 1.0 - k0;
      double a10 = -k1;

      double ap00 = a00 * pp00;
      double ap01 = a00 * pp01;
      double ap10 = a10 * pp00 + pp10;
      double ap11 = a10 * pp01 + pp11;

      double np00 = ap00 * a00 + r_eff * k0 * k0;
      double np01 = ap00 * a10 + ap01 + r_eff * k0 * k1;
      double np10 = ap10 * a00 + r_eff * k1 * k0;
      double np11 = ap10 * a10 + ap11 + r_eff * k1 * k1;

      // Enforce exact symmetry & SPD floor
      double sym_off = 0.5 * (np01 + np10);
      m_p00 = MathMax(np00, 1e-12);
      m_p11 = MathMax(np11, 1e-12);
      m_p01 = sym_off;
      m_p10 = sym_off;

      m_z_inn_prev = m_z_inn;
      m_last_innov = innov;
      m_last_S     = s_eff;
      m_last_nis   = nis;
      m_z_inn      = innov / MathSqrt(s_eff);
      m_vel_norm   = m_x1 / MathSqrt(m_p11 + 1e-12);
      m_snr        = (m_x1 * m_x1) / (m_p11 + 1e-12);
     }

   bool              IsReady() const { return m_initialized; }
   double            GetPos() const { return m_x0; }
   double            GetVel() const { return m_x1; }
   double            GetInnov() const { return m_last_innov; }
   double            GetS() const { return m_last_S; }
   double            GetSqrtS() const { return MathSqrt(MathMax(m_last_S, 1e-12)); }
   double            GetNIS() const { return m_last_nis; }
   double            GetZInnov() const { return m_z_inn; }
   double            GetZInnovPrev() const { return m_z_inn_prev; }
   double            GetVelNorm() const { return m_vel_norm; }
   double            GetSNR() const { return m_snr; }
  };

//+------------------------------------------------------------------+
//| O(1) Sliding-Window Ornstein-Uhlenbeck MLE & Dickey-Fuller Test  |
//+------------------------------------------------------------------+
class COUModel
  {
private:
   double            m_x_prev[];
   double            m_x_curr[];
   int               m_win;
   int               m_head;
   int               m_count;
   int               m_updates;

   double            m_sum_xm1;
   double            m_sum_x0;
   double            m_sum_xm1_sq;
   double            m_sum_x0_sq;
   double            m_sum_xm1_x0;

   double            m_prev_x;
   bool              m_has_prev;

   double            m_b;
   double            m_alpha;
   double            m_theta;
   double            m_mu;
   double            m_sigma_eta;
   double            m_sigma_inf;
   double            m_halflife;
   double            m_df_tstat;
   double            m_z_score;
   bool              m_valid;

   void              Resync()
     {
      m_sum_xm1 = 0.0;
      m_sum_x0 = 0.0;
      m_sum_xm1_sq = 0.0;
      m_sum_x0_sq = 0.0;
      m_sum_xm1_x0 = 0.0;
      for(int i = 0; i < m_count; i++)
        {
         int oldest = (m_count < m_win) ? 0 : m_head;
         int idx = (oldest + i) % m_win;
         double xm1 = m_x_prev[idx];
         double x0  = m_x_curr[idx];
         m_sum_xm1    += xm1;
         m_sum_x0     += x0;
         m_sum_xm1_sq += xm1 * xm1;
         m_sum_x0_sq  += x0 * x0;
         m_sum_xm1_x0 += xm1 * x0;
        }
     }

public:
                     COUModel()
     {
      m_win = 120; m_head = 0; m_count = 0; m_updates = 0;
      m_sum_xm1 = 0.0; m_sum_x0 = 0.0; m_sum_xm1_sq = 0.0; m_sum_x0_sq = 0.0; m_sum_xm1_x0 = 0.0;
      m_prev_x = 0.0; m_has_prev = false;
      m_b = 1.0; m_alpha = 0.0; m_theta = 0.0; m_mu = 0.0;
      m_sigma_eta = 0.0; m_sigma_inf = 0.0; m_halflife = 999.0;
      m_df_tstat = 0.0; m_z_score = 0.0; m_valid = false;
     }

   void              Init(const int window = 120)
     {
      m_win = (window < 30) ? 30 : window;
      ArrayResize(m_x_prev, m_win);
      ArrayResize(m_x_curr, m_win);
      ArrayInitialize(m_x_prev, 0.0);
      ArrayInitialize(m_x_curr, 0.0);
      m_head = 0; m_count = 0; m_updates = 0;
      m_sum_xm1 = 0.0; m_sum_x0 = 0.0; m_sum_xm1_sq = 0.0; m_sum_x0_sq = 0.0; m_sum_xm1_x0 = 0.0;
      m_prev_x = 0.0; m_has_prev = false;
      m_b = 1.0; m_alpha = 0.0; m_theta = 0.0; m_mu = 0.0;
      m_sigma_eta = 0.0; m_sigma_inf = 0.0; m_halflife = 999.0;
      m_df_tstat = 0.0; m_z_score = 0.0; m_valid = false;
     }

   void              Update(const double x_t, const double atr14, const double point)
     {
      if(!MathIsValidNumber(x_t))
         return;

      if(!m_has_prev)
        {
         m_prev_x = x_t;
         m_has_prev = true;
         return;
        }

      double xm1_in = m_prev_x;
      double x0_in  = x_t;
      m_prev_x = x_t;

      if(m_count < m_win)
        {
         m_x_prev[m_head] = xm1_in;
         m_x_curr[m_head] = x0_in;
         m_head = (m_head + 1) % m_win;
         m_count++;

         m_sum_xm1    += xm1_in;
         m_sum_x0     += x0_in;
         m_sum_xm1_sq += xm1_in * xm1_in;
         m_sum_x0_sq  += x0_in * x0_in;
         m_sum_xm1_x0 += xm1_in * x0_in;
        }
      else
        {
         double xm1_out = m_x_prev[m_head];
         double x0_out  = m_x_curr[m_head];
         m_x_prev[m_head] = xm1_in;
         m_x_curr[m_head] = x0_in;
         m_head = (m_head + 1) % m_win;

         m_sum_xm1    += (xm1_in - xm1_out);
         m_sum_x0     += (x0_in - x0_out);
         m_sum_xm1_sq += (xm1_in * xm1_in - xm1_out * xm1_out);
         m_sum_x0_sq  += (x0_in * x0_in - x0_out * x0_out);
         m_sum_xm1_x0 += (xm1_in * x0_in - xm1_out * x0_out);
        }

      m_updates++;
      if((m_updates % 500) == 0)
         Resync();

      if(m_count < 30)
        {
         m_valid = false;
         return;
        }

      double n = (double)m_count;
      double mean_xm1 = m_sum_xm1 / n;
      double mean_x0  = m_sum_x0 / n;

      double s_xx = m_sum_xm1_sq - n * mean_xm1 * mean_xm1;
      double s_yy = m_sum_x0_sq  - n * mean_x0 * mean_x0;
      double s_xy = m_sum_xm1_x0 - n * mean_xm1 * mean_x0;

      if(s_xx <= 1e-12)
        {
         m_valid = false;
         return;
        }

      m_b = s_xy / s_xx;
      m_alpha = mean_x0 - m_b * mean_xm1;

      // Residual variance of AR(1) OLS: RSS = s_yy - 2*b*s_xy + b^2*s_xx
      double rss = MathMax(0.0, s_yy - 2.0 * m_b * s_xy + m_b * m_b * s_xx);
      double dof = MathMax(1.0, n - 2.0);
      double sig_eta_sq = MathMax(rss / dof, 1e-12);
      m_sigma_eta = MathSqrt(sig_eta_sq);

      // Dickey-Fuller t-stat: phi = b - 1, SE(b) = sqrt(sig_eta_sq / s_xx)
      double se_b = MathSqrt(sig_eta_sq / s_xx);
      m_df_tstat = (se_b > 1e-12) ? ((m_b - 1.0) / se_b) : 0.0;

      if(m_b > 0.01 && m_b < 0.999)
        {
         m_theta    = -MathLog(m_b);
         m_mu       = m_alpha / (1.0 - m_b);
         m_halflife = MathLog(2.0) / m_theta;
         m_sigma_inf = MathSqrt(sig_eta_sq / (1.0 - m_b * m_b));
         m_valid    = true;
        }
      else
        {
         m_theta    = 0.0;
         m_mu       = mean_x0;
         m_halflife = 999.0;
         m_sigma_inf = MathSqrt(MathMax(s_yy / dof, 1e-12));
         m_valid    = false;
        }

      double denom = MathMax(m_sigma_inf, MathMax(0.5 * atr14, MathMax(point, 1e-9)));
      m_z_score = (x_t - m_mu) / denom;
     }

   bool              IsHalfLifeValid(const double hl_min, const double hl_max) const
     {
      return (m_valid && m_df_tstat < -2.58 && m_halflife >= hl_min && m_halflife <= hl_max);
     }

   double            GetHalfLife() const { return m_halflife; }
   double            GetDFStat() const { return m_df_tstat; }
   double            GetMu() const { return m_mu; }
   double            GetSigmaInf() const { return m_sigma_inf; }
   double            GetZScore() const { return m_z_score; }
  };

//+------------------------------------------------------------------+
//| Master Quantitative Estimators Container                         |
//+------------------------------------------------------------------+
class CQuantEstimators
  {
private:
   CRingBuffer       m_returns;
   CRingBuffer       m_std_returns;
   CWelfordWindow    m_ret_welford;
   CKalmanFilter2D   m_kalman;
   COUModel          m_ou;

   double            m_ewma_lambda;
   double            m_ewma_var;
   double            m_ewma_vol_bar;
   double            m_ewma_vol_ann;
   double            m_bars_per_year;

   double            m_gk_var_ema;
   double            m_sigma_price;

   double            m_hurst;
   double            m_var_ratio;
   double            m_vr_zstar;
   double            m_hmm_p_mr;
   double            m_hmm_p_trend;
   double            m_entropy;

   double            m_bns_jump;
   double            m_cusum_pos;
   int               m_vol_calm_streak;
   bool              m_vol_normal;
   double            m_dkl;

   double            m_prev_close;
   bool              m_has_prev_close;
   int               m_bar_updates;

   //--- Helper: OLS slope of y[i] vs x[i] for n points
   static double     CalcOlsSlope(const double &x[], const double &y[], const int n)
     {
      if(n < 2)
         return 0.5;
      double sx = 0.0, sy = 0.0, sxx = 0.0, sxy = 0.0;
      for(int i = 0; i < n; i++)
        {
         sx += x[i];
         sy += y[i];
         sxx += x[i] * x[i];
         sxy += x[i] * y[i];
        }
      double dn = (double)n;
      double denom = sxx - sx * sx / dn;
      if(MathAbs(denom) < 1e-12)
         return 0.5;
      return (sxy - sx * sy / dn) / denom;
     }

   void              ComputeHurstAndDFA()
     {
      int n_tot = m_returns.Count();
      if(n_tot < 64)
        {
         m_hurst = 0.5;
         return;
        }

      int scales[4] = {8, 16, 32, 64};
      double lx[4], ly_rs[4], ly_dfa[4];
      int valid_rs = 0, valid_dfa = 0;

      double series[];
      ArrayResize(series, n_tot);
      double mean_all = 0.0;
      for(int i = 0; i < n_tot; i++)
        {
         series[i] = m_returns.GetChrono(i);
         mean_all += series[i];
        }
      mean_all /= (double)n_tot;

      // Cumulative demeaned series Y(k) for DFA-1
      double Y[];
      ArrayResize(Y, n_tot);
      double acc = 0.0;
      for(int i = 0; i < n_tot; i++)
        {
         acc += (series[i] - mean_all);
         Y[i] = acc;
        }

      for(int s = 0; s < 4; s++)
        {
         int sc = scales[s];
         int blocks = n_tot / sc;
         if(blocks < 2)
            continue;

         // R/S average across non-overlapping blocks
         double rs_sum = 0.0;
         int rs_cnt = 0;
         for(int b = 0; b < blocks; b++)
           {
            int off = b * sc;
            double bmean = 0.0;
            for(int k = 0; k < sc; k++)
               bmean += series[off + k];
            bmean /= (double)sc;

            double cum = 0.0, cmax = -1e18, cmin = 1e18, sq = 0.0;
            for(int k = 0; k < sc; k++)
              {
               double d = series[off + k] - bmean;
               cum += d;
               if(cum > cmax) cmax = cum;
               if(cum < cmin) cmin = cum;
               sq += d * d;
              }
            double sd = MathSqrt(sq / (double)sc);
            if(sd > 1e-12)
              {
               rs_sum += (cmax - cmin) / sd;
               rs_cnt++;
              }
           }
         if(rs_cnt > 0)
           {
            double rs_avg = rs_sum / (double)rs_cnt;
            if(rs_avg > 1e-12)
              {
               lx[valid_rs] = MathLog((double)sc);
               ly_rs[valid_rs] = MathLog(rs_avg);
               valid_rs++;
              }
           }

         // DFA-1 across blocks
         double dfa_sq_sum = 0.0;
         double dn = (double)sc;
         double sum_k = 0.5 * (dn - 1.0) * dn;
         double sum_k2 = (dn - 1.0) * dn * (2.0 * dn - 1.0) / 6.0;
         double denom_k = sum_k2 - (sum_k * sum_k) / dn;

         for(int b = 0; b < blocks; b++)
           {
            int off = b * sc;
            double sy = 0.0, sky = 0.0;
            for(int k = 0; k < sc; k++)
              {
               double yv = Y[off + k];
               sy += yv;
               sky += (double)k * yv;
              }
            double slope = (denom_k > 1e-12) ? ((sky - sum_k * sy / dn) / denom_k) : 0.0;
            double inter = (sy / dn) - slope * (sum_k / dn);
            for(int k = 0; k < sc; k++)
              {
               double res = Y[off + k] - (slope * (double)k + inter);
               dfa_sq_sum += res * res;
              }
           }
         double fn = MathSqrt(dfa_sq_sum / (double)(blocks * sc));
         if(fn > 1e-12)
           {
            lx[valid_dfa] = MathLog((double)sc);
            ly_dfa[valid_dfa] = MathLog(fn);
            valid_dfa++;
           }
        }

      double h_rs = (valid_rs >= 2) ? CalcOlsSlope(lx, ly_rs, valid_rs) : 0.5;
      double h_dfa = (valid_dfa >= 2) ? CalcOlsSlope(lx, ly_dfa, valid_dfa) : 0.5;
      double h_comb = 0.5 * (h_rs + h_dfa);
      if(h_comb < 0.01) h_comb = 0.01;
      if(h_comb > 0.99) h_comb = 0.99;
      m_hurst = h_comb;
     }

   void              ComputeVarianceRatio(const int q = 4)
     {
      int n = m_returns.Count();
      if(n < q + 16)
        {
         m_var_ratio = 1.0;
         m_vr_zstar = 0.0;
         return;
        }

      double r[];
      ArrayResize(r, n);
      double mean = 0.0;
      for(int i = 0; i < n; i++)
        {
         r[i] = m_returns.GetChrono(i);
         mean += r[i];
        }
      mean /= (double)n;

      double ssq1 = 0.0;
      for(int i = 0; i < n; i++)
        {
         double d = r[i] - mean;
         ssq1 += d * d;
        }
      if(ssq1 <= 1e-15)
        {
         m_var_ratio = 1.0;
         m_vr_zstar = 0.0;
         return;
        }

      // Compute empirical lag autocorrelations rho_j & heteroscedastic weights delta_j (doc 03 eq 28-32)
      double vr = 1.0;
      double theta_q = 0.0;
      double ssq1_sq = ssq1 * ssq1;

      for(int j = 1; j < q; j++)
        {
         double cov_j = 0.0;
         double num_delta = 0.0;
         for(int t = j; t < n; t++)
           {
            double dt  = r[t] - mean;
            double dtj = r[t - j] - mean;
            cov_j += dt * dtj;
            num_delta += (dt * dt) * (dtj * dtj);
           }
         double rho_j = cov_j / ssq1;
         double w_j = 2.0 * (double)(q - j) / (double)q;
         vr += w_j * rho_j;
         double delta_j = num_delta / MathMax(ssq1_sq, 1e-30);
         theta_q += (w_j * w_j) * delta_j;
        }

      m_var_ratio = (vr > 0.01) ? vr : 0.01;
      m_vr_zstar  = (theta_q > 1e-15) ? ((m_var_ratio - 1.0) / MathSqrt(theta_q)) : 0.0;
     }

   void              UpdateHMM()
     {
      // 2-State HMM Forward Recursion (0=MeanRevert, 1=Trend)
      double a00 = 0.95, a01 = 0.05;
      double a10 = 0.05, a11 = 0.95;

      double o0 = m_var_ratio;
      double o1 = MathAbs(m_kalman.GetVelNorm());

      // Diagonal Gaussian emissions
      double d00 = (o0 - 0.85) / 0.22;
      double d01 = (o1 - 0.25) / 0.45;
      double ll0 = -0.5 * (d00 * d00 + d01 * d01) - MathLog(0.22 * 0.45);

      double d10 = (o0 - 1.20) / 0.25;
      double d11 = (o1 - 0.90) / 0.55;
      double ll1 = -0.5 * (d10 * d10 + d11 * d11) - MathLog(0.25 * 0.55);

      double max_ll = MathMax(ll0, ll1);
      double b0 = MathExp(ll0 - max_ll);
      double b1 = MathExp(ll1 - max_ll);

      double p_pred0 = m_hmm_p_mr * a00 + m_hmm_p_trend * a10;
      double p_pred1 = m_hmm_p_mr * a01 + m_hmm_p_trend * a11;

      double alpha0 = b0 * p_pred0;
      double alpha1 = b1 * p_pred1;
      double sum_a = alpha0 + alpha1;

      if(sum_a <= 1e-15)
        {
         m_hmm_p_mr = 0.5;
         m_hmm_p_trend = 0.5;
        }
      else
        {
         m_hmm_p_mr = alpha0 / sum_a;
         m_hmm_p_trend = alpha1 / sum_a;
        }

      double p0 = MathMax(m_hmm_p_mr, 1e-12);
      double p1 = MathMax(m_hmm_p_trend, 1e-12);
      m_entropy = -(p0 * MathLog(p0) + p1 * MathLog(p1));
     }

   void              ComputeBNSJumpAndVolGate(const double ret, const double atr3, const double atr50)
     {
      int w = 24;
      int n = m_returns.Count();
      if(n < w)
        {
         m_bns_jump = 0.0;
         m_vol_normal = true;
         return;
        }

      double rv = 0.0;
      double bv_sum = 0.0;
      double prev_abs = MathAbs(m_returns.Get(0));
      rv += prev_abs * prev_abs;
      for(int lag = 1; lag < w; lag++)
        {
         double cur_abs = MathAbs(m_returns.Get(lag));
         rv += cur_abs * cur_abs;
         bv_sum += cur_abs * prev_abs;
         prev_abs = cur_abs;
        }
      double bv = (M_PI / 2.0) * bv_sum;
      m_bns_jump = (rv > 1e-15) ? MathMax(0.0, (rv - bv) / rv) : 0.0;

      // CUSUM one-sided change-point
      double sig_prev = MathMax(m_ewma_vol_bar, 1e-8);
      double z_abs = MathAbs(ret) / sig_prev;
      m_cusum_pos = MathMax(0.0, m_cusum_pos + z_abs - 1.25);

      double rho_vol = (atr50 > 1e-9) ? (atr3 / atr50) : 1.0;

      // Schmitt Trigger (doc 15)
      bool trip = (m_bns_jump > 0.35 || z_abs > 4.0 || m_cusum_pos > 5.0 || rho_vol > 2.5);
      if(trip)
        {
         m_vol_normal = false;
         m_vol_calm_streak = 0;
        }
      else if(!m_vol_normal)
        {
         if(rho_vol < 1.6 && m_bns_jump <= 0.35 && m_cusum_pos < 1.5)
           {
            m_vol_calm_streak++;
            if(m_vol_calm_streak >= 3)
               m_vol_normal = true;
           }
         else
           {
            m_vol_calm_streak = 0;
           }
        }
     }

   void              ComputeDKLDrift()
     {
      int n = m_std_returns.Count();
      if(n < 50)
        {
         m_dkl = 0.0;
         return;
        }

      // B = 10 bins over [-3.0, +3.0] vs N(0,1) reference distribution
      const int B = 10;
      double edges[9] = {-2.0, -1.5, -1.0, -0.5, 0.0, 0.5, 1.0, 1.5, 2.0};
      // Precomputed N(0,1) probabilities for the 10 bins:
      double p_ref[10] = {0.02275, 0.04406, 0.09185, 0.14988, 0.19146, 0.19146, 0.14988, 0.09185, 0.04406, 0.02275};
      double counts[10];
      ArrayInitialize(counts, 0.5); // Laplace smoothing alpha=0.5

      double total = 5.0; // 10 * 0.5
      for(int i = 0; i < n; i++)
        {
         double z = m_std_returns.Get(i);
         int bin = B - 1;
         for(int e = 0; e < 9; e++)
           {
            if(z < edges[e])
              {
               bin = e;
               break;
              }
           }
         counts[bin] += 1.0;
         total += 1.0;
        }

      double dkl = 0.0;
      for(int b = 0; b < B; b++)
        {
         double p_live = counts[b] / total;
         dkl += p_live * MathLog(p_live / p_ref[b]);
        }
      m_dkl = MathMax(0.0, dkl);
     }

public:
                     CQuantEstimators()
     {
      m_ewma_lambda = 0.94;
      m_ewma_var = 1e-6;
      m_ewma_vol_bar = 1e-3;
      m_ewma_vol_ann = 0.15;
      m_bars_per_year = 252.0 * 23.0;
      m_gk_var_ema = 1e-6;
      m_sigma_price = 1.0;
      m_hurst = 0.5;
      m_var_ratio = 1.0;
      m_vr_zstar = 0.0;
      m_hmm_p_mr = 0.5;
      m_hmm_p_trend = 0.5;
      m_entropy = MathLog(2.0);
      m_bns_jump = 0.0;
      m_cusum_pos = 0.0;
      m_vol_calm_streak = 0;
      m_vol_normal = true;
      m_dkl = 0.0;
      m_prev_close = 0.0;
      m_has_prev_close = false;
      m_bar_updates = 0;
     }

   void              Init(const double q_pos, const double q_vel, const double r_obs,
                          const double ewma_lambda, const ENUM_TIMEFRAMES tf)
     {
      m_returns.Init(128);
      m_std_returns.Init(100);
      m_ret_welford.Init(128);
      m_kalman.Init(q_pos, q_vel, r_obs);
      m_ou.Init(120);

      m_ewma_lambda = (ewma_lambda > 0.0 && ewma_lambda < 1.0) ? ewma_lambda : 0.94;
      int sec = PeriodSeconds(tf);
      if(sec <= 0) sec = 900;
      // 252 trading days * 23 active hours/day
      m_bars_per_year = (252.0 * 23.0 * 3600.0) / (double)sec;

      m_ewma_var = 1e-6;
      m_ewma_vol_bar = 1e-3;
      m_ewma_vol_ann = m_ewma_vol_bar * MathSqrt(m_bars_per_year);
      m_gk_var_ema = 1e-6;
      m_sigma_price = 1.0;
      m_hurst = 0.5;
      m_var_ratio = 1.0;
      m_vr_zstar = 0.0;
      m_hmm_p_mr = 0.5;
      m_hmm_p_trend = 0.5;
      m_entropy = MathLog(2.0);
      m_bns_jump = 0.0;
      m_cusum_pos = 0.0;
      m_vol_calm_streak = 0;
      m_vol_normal = true;
      m_dkl = 0.0;
      m_prev_close = 0.0;
      m_has_prev_close = false;
      m_bar_updates = 0;
     }

   //--- Update all estimators on closed bar [1]
   void              UpdateBar(const double open_p, const double high_p, const double low_p,
                               const double close_p, const double atr3, const double atr14,
                               const double atr50, const double point)
     {
      if(!MathIsValidNumber(close_p) || close_p <= 0.0 ||
         !MathIsValidNumber(open_p) || open_p <= 0.0 ||
         !MathIsValidNumber(high_p) || high_p <= 0.0 ||
         !MathIsValidNumber(low_p)  || low_p <= 0.0)
         return;

      // 1. Garman-Klass range variance (doc 06)
      double hl = MathLog(MathMax(high_p, low_p) / MathMax(low_p, 1e-9));
      double co = MathLog(close_p / MathMax(open_p, 1e-9));
      double gk_sq = MathMax(1e-12, 0.5 * hl * hl - (2.0 * MathLog(2.0) - 1.0) * co * co);
      double alpha_gk = 2.0 / (14.0 + 1.0);
      if(m_bar_updates == 0)
         m_gk_var_ema = gk_sq;
      else
         m_gk_var_ema = alpha_gk * gk_sq + (1.0 - alpha_gk) * m_gk_var_ema;
      m_sigma_price = close_p * MathSqrt(MathMax(m_gk_var_ema, 1e-12));

      // 2. Kalman state estimation on closed price
      m_kalman.Update(close_p);

      // 3. OU residual X_t = P_t - p_hat_t
      double x_res = close_p - m_kalman.GetPos();
      m_ou.Update(x_res, atr14, point);

      // 4. Returns, EWMA Vol, BNS Jump, Hurst/DFA, VR(q), HMM, D_KL
      if(m_has_prev_close && m_prev_close > 0.0)
        {
         double ret = MathLog(close_p / m_prev_close);
         double sig_prev = MathMax(m_ewma_vol_bar, 1e-8);

         // BNS & CUSUM check against prior EWMA vol before updating EWMA
         ComputeBNSJumpAndVolGate(ret, atr3, atr50);

         if(m_bar_updates <= 1)
            m_ewma_var = MathMax(ret * ret, 1e-10);
         else
            m_ewma_var = m_ewma_lambda * m_ewma_var + (1.0 - m_ewma_lambda) * (ret * ret);
         m_ewma_vol_bar = MathSqrt(MathMax(m_ewma_var, 1e-12));
         m_ewma_vol_ann = m_ewma_vol_bar * MathSqrt(m_bars_per_year);

         m_returns.Push(ret);
         m_ret_welford.Push(ret);
         m_std_returns.Push(ret / sig_prev);

         if(m_returns.Count() >= 64)
           {
            ComputeHurstAndDFA();
            ComputeVarianceRatio(4);
            UpdateHMM();
            ComputeDKLDrift();
           }
        }

      m_prev_close = close_p;
      m_has_prev_close = true;
      m_bar_updates++;
     }

   bool              IsDataReady() const
     {
      return (m_bar_updates >= 128 &&
              m_returns.Count() >= 64 &&
              m_kalman.IsReady() &&
              MathIsValidNumber(m_hurst) &&
              MathIsValidNumber(m_ewma_vol_ann));
     }

   //--- Accessors
   double            GetHurst() const { return m_hurst; }
   double            GetVarRatio() const { return m_var_ratio; }
   double            GetVRZStar() const { return m_vr_zstar; }
   double            GetHmmPTrend() const { return m_hmm_p_trend; }
   double            GetHmmPMR() const { return m_hmm_p_mr; }
   double            GetEntropy() const { return m_entropy; }
   double            GetKalmanPos() const { return m_kalman.GetPos(); }
   double            GetKalmanVelNorm() const { return m_kalman.GetVelNorm(); }
   double            GetKalmanSNR() const { return m_kalman.GetSNR(); }
   double            GetKalmanSqrtS() const { return m_kalman.GetSqrtS(); }
   double            GetKalmanZInn() const { return m_kalman.GetZInnov(); }
   double            GetKalmanZInnPrev() const { return m_kalman.GetZInnovPrev(); }
   double            GetOUHalfLife() const { return m_ou.GetHalfLife(); }
   double            GetOUDFStat() const { return m_ou.GetDFStat(); }
   double            GetOUZScore() const { return m_ou.GetZScore(); }
   double            GetOUSigmaInf() const { return m_ou.GetSigmaInf(); }
   bool              IsOUHalfLifeValid(const double hl_min, const double hl_max) const
     {
      return m_ou.IsHalfLifeValid(hl_min, hl_max);
     }
   double            GetEwmaVolAnn() const { return m_ewma_vol_ann; }
   double            GetEwmaVolBar() const { return m_ewma_vol_bar; }
   double            GetSigmaPrice() const { return m_sigma_price; }
   double            GetBNSJump() const { return m_bns_jump; }
   double            GetCUSUM() const { return m_cusum_pos; }
   bool              IsVolNormal() const { return m_vol_normal; }
   double            GetDKL() const { return m_dkl; }
  };

#endif // __QM5H_QUANT_ESTIMATORS_MQH__
