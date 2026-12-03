# Hướng Dẫn Sử Dụng Bộ Tài Liệu Quant Với AI Agent (`QM5H v1.0` + `LGEM v2.0`)

Kho tài liệu này là **bộ đặc tả toán học & kiến trúc giao dịch mở** (không kèm mã nguồn EA `.mq5`/`.mqh` đóng gói sẵn hay bộ tham số tối ưu riêng cho từng sàn). Bạn có thể dùng nó cùng **Antigravity Desktop** (hoặc Cursor, Claude Code, Jan.ai) để AI tự hiểu hệ thống, tự code ra bot của riêng bạn, tự tối ưu trên MT5 của bạn và kiểm toán rủi ro chống overfit.

---

## 1. Trong gói này có những gì?

| Thành phần | Mô tả |
|---|---|
| `01`–`24_*.md` | Chuyên luận **QM5H v1.0** (Regime-switching XAUUSD: Kalman, Ornstein–Uhlenbeck DCA, Fractional Kelly, QBC1 Bytecode VM, Walk-Forward, Forward Test SPRT). |
| `LGEM_Quant_Docs/` | Bộ đặc tả **Liquidity Grab Entry Model (`LGEM-ALPHA-02`)** (`00`–`06`) + hợp đồng máy đọc [Liq_Grab_Entry_Model.agent.yaml](LGEM_Quant_Docs/Tonghop/Liq_Grab_Entry_Model.agent.yaml). |
| `bin/` | Cấu hình nhị phân tham chiếu `128B` (`xauusd_hybrid_v1.bin`) và bytecode `rule_program_v1.qbc`. *(Các tham số tối ưu trong `.bin` là giá trị mặc định/tham chiếu — bạn tự tìm bộ số phù hợp sàn qua Walk-Forward).* |
| `tools/decoder.html` | Trình giải mã `.bin`/`.qbc` & chạy thử VM ngay trên trình duyệt (không cần cài Python). |
| `tools/preset_codec.py` | Tool Python encode/decode `.bin`/`.qbc` và trace VM. |
| `tools/audit_mt5_report.py` | Tool Python kiểm toán báo cáo MT5 (`.htm` hoặc `_deals.csv`): tách hiệu suất theo tag lệnh, giờ/thứ, Bootstrap `DD95/DD99` và Wald SPRT. |
| `knowledge/` | Dữ liệu Q&A (`.jsonl`, `.db`, `.qkb`) để nạp vào RAG hoặc Local LLM (xem [knowledge/README.md](knowledge/README.md)). |
| `AGENTS.md` & `.agents/skills/` | Bộ ngữ cảnh & 3 kỹ năng chuẩn giúp AI Agent hiểu ngay toàn bộ hệ thống khi bạn mở thư mục này. |

---

## 2. Cách kích hoạt trên Antigravity Desktop / Coding AI

1. Giải nén / clone thư mục này về máy bạn.
2. Mở thẳng thư mục gốc chứa file `README.md` và `AGENTS.md` làm **Workspace** trong Antigravity Desktop (hoặc Cursor / Claude Code).
3. Nhờ có sẵn `AGENTS.md` và `.agents/skills/`:
   - AI tự biết bảng tra cứu 24 chương `QM5H` và 7 chương `LGEM`.
   - AI tự động kích hoạt đúng kỹ năng tương ứng:
     - `qm5h-mql5-builder`: Khi bạn yêu cầu code hoặc nâng cấp EA MQL5 từ `QM5H v1.0`.
     - `lgem-bot-builder`: Khi bạn yêu cầu dựng bot Python/MQL5 theo mô hình `LGEM v2.0`.
     - `quant-auditor-and-codec`: Khi bạn yêu cầu giải mã/tạo `.bin`/`.qbc` hoặc kiểm toán báo cáo MT5.

*(Nếu bạn chỉ dùng Local LLM / Chat như Jan.ai, hãy xem hướng dẫn nạp `knowledge/qm5h_v1_knowledge.db` trong [knowledge/README.md](knowledge/README.md).)*

---

## 3. Quy trình 4 bước từ Đặc tả $\to$ Bot chạy thật trên MT5 của bạn

1. **Bước 1 — Chọn mô hình & nhờ AI dựng code:**
   Yêu cầu AI sinh code vào một thư mục mới (ví dụ `my_ea/` hoặc `lgem_bot/`) theo đúng chuẩn non-repaint (shift `[1]`, zero-lookahead `t + k`, Joseph-form Kalman, kiểm tra phiên giao dịch trước khi modify lệnh).
2. **Bước 2 — Biên dịch & Chạy MT5 Strategy Tester (`Model=4`):**
   Cài MetaTrader 5 từ broker của bạn, compile EA bằng `MetaEditor64.exe` (`0 errors, 0 warnings`), và chạy backtest chế độ **`Every tick based on real ticks`**.
3. **Bước 3 — Kiểm toán chống Overfit (`audit_mt5_report.py`):**
   Xuất báo cáo `.htm` (hoặc `_deals.csv`) rồi chạy:
   ```bash
   python tools/audit_mt5_report.py path/to/your_report.htm
   ```
   Kiểm tra kỹ `Bootstrap DD95/DD99`, hiệu suất theo từng giờ/thứ và đánh giá Out-of-Sample theo Doc `21`.
4. **Bước 4 — Đóng gói `.bin` riêng & Forward Test (Doc `22`):**
   Sau khi có bộ tham số ổn định cho sàn của bạn, dùng `tools/preset_codec.py` xuất `.bin` riêng, kiểm tra lại bằng `tools/decoder.html`, và chạy Demo/Cent tối thiểu 2–4 tuần theo kiểm định Wald SPRT trước khi nghĩ tới vốn thật.

---

## 4. Mẫu câu lệnh (Prompt) gửi cho AI

- **Dựng EA MQL5 từ QM5H v1.0:**
  > *"Đọc `01`, `04`, `20` và `16`–`18`, hãy thiết kế và viết bộ khung MQL5 EA (`Experts` + `Include/QM5H`) vào thư mục `my_ea/` tuân thủ non-repaint shift `[1]`, hỗ trợ đọc `.bin` và `.qbc` từ `tools/preset_codec.py`."*

- **Dựng bot Liquidity Grab (LGEM v2.0):**
  > *"Đọc `LGEM_Quant_Docs/Tonghop/Liq_Grab_Entry_Model.agent.yaml` và `01`–`05`, viết cho tôi hệ thống bot (Python backtest hoặc MQL5 EA) vào thư mục `lgem_bot/` đúng máy trạng thái `S0–S7`, không lookahead `fractal_k`, và Quarter-Kelly sizing."*

- **Kiểm toán & Cải tiến từ báo cáo MT5 của bạn:**
  > *"Chạy `tools/audit_mt5_report.py` trên file báo cáo `<đường_dẫn_report.htm>`, chỉ ra khung giờ hoặc chiến lược con nào đang kéo tụt Profit Factor / Equity DD, rồi đề xuất đúng 1 cải tiến logic theo tài liệu để tôi test lại."*

- **Giải mã / Tạo preset `.bin`:**
  > *"Hướng dẫn tôi hoặc viết script ngắn dùng `tools/preset_codec.py` để tạo file `.bin` mới với bộ tham số tôi vừa tìm được từ Walk-Forward, sau đó verify CRC32 và VM trace."*

---

## 5. Lưu ý an toàn

- Tài liệu và công cụ trong kho này phục vụ nghiên cứu kỹ thuật và phát triển phần mềm giao dịch thuật toán — **không phải lời khuyên tài chính**.
- Không bao giờ bỏ qua bước kiểm thử `Every tick based on real ticks` và chạy Demo/Cent theo checklist ở `22_forward_test_and_vps_checklist.md`.
