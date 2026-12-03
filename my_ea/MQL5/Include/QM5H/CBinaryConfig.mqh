//+------------------------------------------------------------------+
//|                                                CBinaryConfig.mqh |
//|                     QM5H v1.0 Binary Preset (.bin) & QBC1 Loader |
//|                Matches tools/preset_codec.py & docs 17, 18, 19   |
//+------------------------------------------------------------------+
#ifndef __QM5H_BINARY_CONFIG_MQH__
#define __QM5H_BINARY_CONFIG_MQH__

#property strict

#define QM5H_PRESET_SIZE     128
#define QM5H_PRESET_PAYLOAD  124
#define QM5H_PRESET_VERSION  0x0100
#define QM5H_QBC_HEADER_SIZE 8
#define QM5H_QBC_MAX_CODE    4096

//--- Decoded 128-byte HybridPreset matching <4sHH8sI19f4BQ16s + <I
struct SQM5HPreset
  {
   ushort            version;
   ushort            flags;
   string            symbol;
   uint              magic_number;

   // Regime detection (docs 03, 05)
   double            hurst_trend_th;
   double            hurst_mr_th;

   // Kalman filter noise covariances (doc 05)
   double            kalman_q_pos;
   double            kalman_q_vel;
   double            kalman_r_obs;

   // Volatility & sizing (doc 14)
   double            ewma_lambda;
   double            target_ann_vol;
   double            kelly_fraction;

   // Engine A — Trend (docs 06, 07)
   double            single_rr_ratio;
   double            single_be_trigger_r;
   double            single_be_lock_r;

   // Engine B — OU / DCA (docs 09, 10, 11)
   double            ou_halflife_min_bars;
   double            ou_halflife_max_bars;
   double            dca_z_entry;
   double            dca_z_step;
   double            dca_lot_mult;
   double            dca_skew_gamma;

   // Guard rails (docs 12, 15)
   double            hard_equity_cut_pct;
   double            max_spread_points;

   // Session & control (docs 08, 16)
   int               max_dca_layers;
   int               cooldown_bars;
   int               session_start_hour;
   int               session_end_hour;
   ulong             gate_required_mask;
   uint              crc32;
  };

//--- Decoded QBC1 bytecode container
struct SQBCProgram
  {
   ushort            code_len;
   ushort            crc16;
   uchar             code[];
  };

//--- IEEE-754 binary32 bit-cast union
union UFloat32Cast
  {
   uint              u32;
   float             f32;
  };

//+------------------------------------------------------------------+
//| Binary Config & Bytecode Loader                                  |
//+------------------------------------------------------------------+
class CBinaryConfig
  {
private:
   static uint       ReadUInt32LE(const uchar &buf[], const int off)
     {
      return ((uint)buf[off]) |
             ((uint)buf[off + 1] << 8) |
             ((uint)buf[off + 2] << 16) |
             ((uint)buf[off + 3] << 24);
     }

   static ushort     ReadUInt16LE(const uchar &buf[], const int off)
     {
      return (ushort)(((uint)buf[off]) | ((uint)buf[off + 1] << 8));
     }

   static ulong      ReadUInt64LE(const uchar &buf[], const int off)
     {
      ulong lo = (ulong)ReadUInt32LE(buf, off);
      ulong hi = (ulong)ReadUInt32LE(buf, off + 4);
      return lo | (hi << 32);
     }

   static double     ReadFloat32LE(const uchar &buf[], const int off)
     {
      UFloat32Cast cast;
      cast.u32 = ReadUInt32LE(buf, off);
      return (double)cast.f32;
     }

   static string     ReadAsciiFixed(const uchar &buf[], const int off, const int len)
     {
      string res = "";
      for(int i = 0; i < len; i++)
        {
         if(buf[off + i] == 0)
            break;
         res += ShortToString((ushort)buf[off + i]);
        }
      return res;
     }

   static bool       ReadAllBytes(const string rel_path, uchar &out_buf[])
     {
      int handle = FileOpen(rel_path, FILE_READ | FILE_BIN);
      if(handle == INVALID_HANDLE)
         handle = FileOpen(rel_path, FILE_READ | FILE_BIN | FILE_COMMON);
      if(handle == INVALID_HANDLE)
         return false;

      ulong fsize = FileSize(handle);
      if(fsize == 0 || fsize > 1048576)
        {
         FileClose(handle);
         return false;
        }
      ArrayResize(out_buf, (int)fsize);
      uint read_cnt = FileReadArray(handle, out_buf, 0, (int)fsize);
      FileClose(handle);
      return (read_cnt == (uint)fsize);
     }

public:
   //--- IEEE 802.3 CRC32 (GF(2) polynomial 0xEDB88320 reflected)
   static uint       CalcCRC32(const uchar &data[], const int start, const int len)
     {
      uint crc = 0xFFFFFFFF;
      for(int i = 0; i < len; i++)
        {
         crc ^= (uint)data[start + i];
         for(int b = 0; b < 8; b++)
           {
            if((crc & 1U) != 0U)
               crc = (crc >> 1) ^ 0xEDB88320U;
            else
               crc = (crc >> 1);
           }
        }
      return (crc ^ 0xFFFFFFFFU);
     }

   //--- CRC16-CCITT (poly 0x1021, init 0xFFFF) matching tools/preset_codec.py
   static ushort     CalcCRC16CCITT(const uchar &data[], const int start, const int len)
     {
      uint crc = 0xFFFFU;
      for(int i = 0; i < len; i++)
        {
         crc ^= ((uint)data[start + i] << 8);
         for(int b = 0; b < 8; b++)
           {
            if((crc & 0x8000U) != 0U)
               crc = ((crc << 1) ^ 0x1021U) & 0xFFFFU;
            else
               crc = (crc << 1) & 0xFFFFU;
           }
        }
      return (ushort)(crc & 0xFFFFU);
     }

   static bool       LoadPreset(const string rel_path, SQM5HPreset &preset, string &err_msg)
     {
      uchar buf[];
      if(!ReadAllBytes(rel_path, buf))
        {
         err_msg = "Failed to open preset file: " + rel_path;
         return false;
        }
      if(ArraySize(buf) != QM5H_PRESET_SIZE)
        {
         err_msg = StringFormat("Invalid preset size: %d (expected 128)", ArraySize(buf));
         return false;
        }
      if(buf[0] != 'Q' || buf[1] != 'M' || buf[2] != '5' || buf[3] != 'H')
        {
         err_msg = "Invalid preset magic (expected QM5H)";
         return false;
        }

      uint crc_read = ReadUInt32LE(buf, 0x7C);
      uint crc_calc = CalcCRC32(buf, 0, QM5H_PRESET_PAYLOAD);
      if(crc_read != crc_calc)
        {
         err_msg = StringFormat("Preset CRC32 mismatch: file=0x%08X calc=0x%08X", crc_read, crc_calc);
         return false;
        }

      preset.version              = ReadUInt16LE(buf, 0x04);
      if(preset.version != QM5H_PRESET_VERSION)
        {
         err_msg = StringFormat("Unsupported preset version: 0x%04X", preset.version);
         return false;
        }
      preset.flags                = ReadUInt16LE(buf, 0x06);
      preset.symbol               = ReadAsciiFixed(buf, 0x08, 8);
      preset.magic_number         = ReadUInt32LE(buf, 0x10);

      preset.hurst_trend_th       = ReadFloat32LE(buf, 0x14);
      preset.hurst_mr_th          = ReadFloat32LE(buf, 0x18);
      preset.kalman_q_pos         = ReadFloat32LE(buf, 0x1C);
      preset.kalman_q_vel         = ReadFloat32LE(buf, 0x20);
      preset.kalman_r_obs         = ReadFloat32LE(buf, 0x24);
      preset.ewma_lambda          = ReadFloat32LE(buf, 0x28);
      preset.target_ann_vol       = ReadFloat32LE(buf, 0x2C);
      preset.kelly_fraction       = ReadFloat32LE(buf, 0x30);
      preset.single_rr_ratio      = ReadFloat32LE(buf, 0x34);
      preset.single_be_trigger_r  = ReadFloat32LE(buf, 0x38);
      preset.single_be_lock_r     = ReadFloat32LE(buf, 0x3C);
      preset.ou_halflife_min_bars = ReadFloat32LE(buf, 0x40);
      preset.ou_halflife_max_bars = ReadFloat32LE(buf, 0x44);
      preset.dca_z_entry          = ReadFloat32LE(buf, 0x48);
      preset.dca_z_step           = ReadFloat32LE(buf, 0x4C);
      preset.dca_lot_mult         = ReadFloat32LE(buf, 0x50);
      preset.dca_skew_gamma       = ReadFloat32LE(buf, 0x54);
      preset.hard_equity_cut_pct  = ReadFloat32LE(buf, 0x58);
      preset.max_spread_points    = ReadFloat32LE(buf, 0x5C);

      preset.max_dca_layers       = (int)buf[0x60];
      preset.cooldown_bars        = (int)buf[0x61];
      preset.session_start_hour   = (int)buf[0x62];
      preset.session_end_hour     = (int)buf[0x63];
      preset.gate_required_mask   = ReadUInt64LE(buf, 0x64);
      preset.crc32                = crc_read;

      if(!ValidatePreset(preset, err_msg))
         return false;

      return true;
     }

   static bool       ValidatePreset(const SQM5HPreset &p, string &err_msg)
     {
      if(p.magic_number == 0)
        {
         err_msg = "Preset magic_number must be non-zero";
         return false;
        }
      if(p.ewma_lambda <= 0.0 || p.ewma_lambda >= 1.0)
        {
         err_msg = "Preset ewma_lambda must be in (0, 1)";
         return false;
        }
      if(p.kalman_r_obs <= 0.0 || p.kalman_q_pos <= 0.0 || p.kalman_q_vel <= 0.0)
        {
         err_msg = "Kalman noise covariances must be positive";
         return false;
        }
      if(p.hard_equity_cut_pct <= 0.0 || p.hard_equity_cut_pct >= 100.0)
        {
         err_msg = "hard_equity_cut_pct must be in (0, 100)";
         return false;
        }
      if(p.max_dca_layers < 1 || p.max_dca_layers > 15)
        {
         err_msg = "max_dca_layers must be in [1, 15]";
         return false;
        }
      if(p.single_rr_ratio <= 0.0 || p.kelly_fraction <= 0.0 || p.target_ann_vol <= 0.0)
        {
         err_msg = "RR ratio, Kelly fraction, and target_ann_vol must be positive";
         return false;
        }
      return true;
     }

   static bool       LoadQBC(const string rel_path, SQBCProgram &prog, string &err_msg)
     {
      uchar buf[];
      if(!ReadAllBytes(rel_path, buf))
        {
         err_msg = "Failed to open QBC bytecode file: " + rel_path;
         return false;
        }
      int total_sz = ArraySize(buf);
      if(total_sz < QM5H_QBC_HEADER_SIZE)
        {
         err_msg = "QBC file smaller than 8-byte header";
         return false;
        }
      if(buf[0] != 'Q' || buf[1] != 'B' || buf[2] != 'C' || buf[3] != '1')
        {
         err_msg = "Invalid QBC magic (expected QBC1)";
         return false;
        }

      ushort code_len = ReadUInt16LE(buf, 0x04);
      ushort crc_read = ReadUInt16LE(buf, 0x06);
      if(code_len == 0 || code_len > QM5H_QBC_MAX_CODE || total_sz < QM5H_QBC_HEADER_SIZE + (int)code_len)
        {
         err_msg = StringFormat("Invalid QBC code_len=%d (file=%d)", code_len, total_sz);
         return false;
        }

      ushort crc_calc = CalcCRC16CCITT(buf, QM5H_QBC_HEADER_SIZE, (int)code_len);
      if(crc_read != crc_calc)
        {
         err_msg = StringFormat("QBC CRC16 mismatch: file=0x%04X calc=0x%04X", crc_read, crc_calc);
         return false;
        }

      prog.code_len = code_len;
      prog.crc16    = crc_read;
      ArrayResize(prog.code, (int)code_len);
      for(int i = 0; i < (int)code_len; i++)
         prog.code[i] = buf[QM5H_QBC_HEADER_SIZE + i];

      return true;
     }
  };

#endif // __QM5H_BINARY_CONFIG_MQH__
