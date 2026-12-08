# Tài Liệu Ôn Vấn Đáp — Phân Hệ Giao Dịch Kho (`QLVT`)

Tài liệu này tóm tắt ngắn gọn, dễ nhớ toàn bộ kiến trúc **Database (Triggers + Stored Procedures + Bắt lỗi nghiệp vụ)** và cách tầng **Python / Web** phối hợp để bạn tự tin trình bày trước thầy.

---

## 1. Kiến trúc 3 lớp bảo vệ dữ liệu (Điểm ăn điểm nhất!)

```text
Giao diện HTML/JS  ──►  Python Service (Flask + pyodbc)  ──►  SQL Server (QLVT)
  (Nhập liệu,             (Chuẩn hóa định dạng, phân quyền       ├── Lớp 1: Constraints (PK, FK, CHECK > 0)
   SubForm, Undo)          người lập/Admin, gọi EXEC SP_*,       ├── Lớp 2: Stored Procedures (Bắt lỗi nghiệp vụ chi tiết + Transaction)
                           bóc lỗi tiếng Việt từ SQL)            └── Lớp 3: 4 Triggers (Tự cập nhật tồn kho & chốt chặn cuối cùng)
```

> **Câu trả lời chuẩn khi thầy hỏi *"Tại sao vừa kiểm tra trong SP vừa có Trigger?"*:**
> - **Stored Procedure** là cửa ngõ cho ứng dụng: kiểm tra chi tiết từng điều kiện nghiệp vụ (như số lượng đặt, đã nhập, tồn hiện tại, nhân viên nghỉ việc) và trả thông báo lỗi rõ con số cho người dùng, đồng thời bọc trong `BEGIN TRAN ... COMMIT / ROLLBACK`.
> - **Trigger** là chốt chặn toàn vẹn cuối cùng ở tầng bảng: đảm bảo dù ai đó mở SSMS gõ trực tiếp lệnh `INSERT / UPDATE / DELETE` không đi qua SP, dữ liệu vẫn không bao giờ bị sai tồn kho hay vượt số lượng đặt.
> - **Không bị cộng/trừ tồn kho 2 lần:** chỉ có **Trigger** (`TRG_CTPN_CapNhatTonKho`, `TRG_CTPX_CapNhatTonKho`) được quyền cập nhật `Vattu.Soluongton`, còn SP chỉ thực hiện `INSERT/UPDATE/DELETE` trên `CTPN`/`CTPX`.

---

## 2. Bảng tra cứu 4 Trigger (`sql/02_triggers.sql`)

| Trigger | Bảng & Sự kiện | Chức năng chính |
| :--- | :--- | :--- |
| **`TRG_CTPN_CapNhatTonKho`** | `CTPN` (`INSERT, UPDATE, DELETE`) | 1. Vật tư nhập phải có trong `CTDDH` của `MasoDDH` tương ứng.<br>2. Tổng `CTPN.SOLUONG` (cộng mọi phiếu cùng `MasoDDH`) `<= CTDDH.SOLUONG`.<br>3. Gom `Delta = inserted - deleted` vào `@BienDongTon`, kiểm tra `Soluongton + Delta >= 0` **TRƯỚC** khi `UPDATE Vattu`.<br>4. Cập nhật `Vattu.Soluongton += Delta`. |
| **`TRG_CTPX_CapNhatTonKho`** | `CTPX` (`INSERT, UPDATE, DELETE`) | 1. Gom `Delta = deleted - inserted` vào `@BienDongTon`.<br>2. Kiểm tra `Soluongton + Delta >= 0` **TRƯỚC** khi `UPDATE Vattu`.<br>3. Cập nhật `Vattu.Soluongton += Delta`. |
| **`TRG_CTDDH_KiemTraRangBuoc`** | `CTDDH` (`UPDATE, DELETE`) | 1. Chặn xóa hoặc đổi `MAVT` của dòng đặt hàng đã có `CTPN`.<br>2. Chặn sửa giảm `CTDDH.SOLUONG <` tổng số lượng đã nhập trong `CTPN`. |
| **`TRG_PhieuNhap_KiemTraNgay`** | `PhieuNhap` (`INSERT, UPDATE`) | 1. Chặn đổi `MasoDDH` khi phiếu nhập đã có `CTPN`.<br>2. Chặn `PhieuNhap.NGAY < DatHang.NGAY`. |

---

## 3. Bảng tra cứu Stored Procedures bắt lỗi nghiệp vụ (`sql/05_giao_dich_kho.sql`)

### A. Đơn đặt hàng (`DatHang` – `CTDDH`)
- **Truy vấn (3 SP):** `SP_DanhSachDonDatHang`, `SP_ChiTietDonDatHang`, `SP_DSChiTietDDH` *(tự tính 3 trạng thái: `Chưa nhập`, `Nhập một phần`, `Đã nhập đủ`)*.
- **Ghi dữ liệu & Bắt lỗi (6 SP):**
  - `SP_ThemDonDatHang`: chặn mã rỗng / trùng `MasoDDH`, `NhaCC` rỗng / `< 2` ký tự / không có chữ cái (chặn nhập toàn số `123456`) / chứa ký tự lạ, `NGAY > GETDATE()`, nhân viên không tồn tại hoặc nghỉ việc (`TrangThaiXoa = 1`).
  - `SP_SuaDonDatHang`: chặn đơn không tồn tại, **đơn đã nhập đủ**, `NhaCC` không hợp lệ (toàn số / ký tự lạ), `NGAY > GETDATE()`, **`NGAY >` ngày phiếu nhập sớm nhất**, đổi sang nhân viên đã nghỉ việc.
  - `SP_XoaDonDatHang`: chặn đơn không tồn tại, **đơn đã có `PhieuNhap`**; xóa `CTDDH` + `DatHang` trong 1 `TRANSACTION`.
  - `SP_ThemCTDDH`: chặn đơn không tồn tại / đã nhập đủ, vật tư không tồn tại, `SOLUONG <= 0`, `DONGIA <= 0`, trùng `(MasoDDH, MAVT)`.
  - `SP_SuaCTDDH`: chặn dòng không tồn tại / đơn đã nhập đủ, `SOLUONG <= 0`, `DONGIA <= 0`, **`SOLUONG < SLDaNhap`**.
  - `SP_XoaCTDDH`: chặn dòng không tồn tại, **vật tư đã nhập kho (`SLDaNhap > 0`)**.

### B. Phiếu nhập kho (`PhieuNhap` – `CTPN`)
- **Truy vấn (4 SP):** `SP_DanhSachPhieuNhap`, `SP_ChiTietPhieuNhap`, `SP_DSChiTietPN`, `SP_HanMucNhapVatTu`.
- **Ghi dữ liệu & Bắt lỗi (7 SP):**
  - `SP_ThemPhieuNhap`: chặn trùng `MAPN`, ĐĐH không tồn tại / chưa có chi tiết / **đã nhập đủ**, `NGAY > GETDATE()`, **`NGAY < DatHang.NGAY`**, nhân viên nghỉ việc.
  - `SP_SuaPhieuNhap`: chặn phiếu không tồn tại, `NGAY > GETDATE()`, **`NGAY < DatHang.NGAY`**.
  - `SP_XoaPhieuNhap`: chặn nếu phiếu **đang có mặt hàng chi tiết (`CTPN`)** — buộc phải xóa từng dòng `CTPN` trước (mỗi dòng xóa tự kiểm tra `Soluongton >= SOLUONG`), chỉ cho xóa khi phiếu đã rỗng.
  - `SP_ThemCTPN`: chặn phiếu không tồn tại, `SOLUONG/DONGIA <= 0`, vật tư không thuộc `CTDDH`, trùng `(MAPN, MAVT)`, **vượt hạn mức `@SLDat - @DaNhap`**.
  - `SP_SuaCTPN`: chặn vượt hạn mức qua nhiều phiếu (**loại trừ phiếu đang sửa `MAPN <> @Code`**), và chặn **giảm SL nhập gây âm kho** (`@TonHienTai < @OldSL - @SOLUONG`).
  - `SP_XoaCTPN`: chặn **xóa dòng nhập gây âm kho** (`@TonHienTai < @OldSL`).
  - **`SP_NhapToanBoTuDDH`** *(sao chép tự động theo tập hợp)*: gom toàn bộ mặt hàng còn thiếu (`SLConLai = SLDat - SLDaNhap > 0`) của đơn đặt hàng tương ứng vào biến bảng `@HangConThieu`, sau đó chạy `UPDATE CTPN` (cộng dồn dòng đã có) + `INSERT INTO CTPN ... SELECT` (thêm các dòng chưa có) trong **1 `TRANSACTION` duy nhất**. Kích hoạt Trigger đa dòng `TRG_CTPN_CapNhatTonKho` cộng tồn kho một lần cho cả 50–100 mặt hàng, trả về `SoMatHang, TongSoLuong` và hỗ trợ **Hoàn tác (Undo)**.

### C. Phiếu xuất kho (`PhieuXuat` – `CTPX`)
- **Truy vấn (3 SP):** `SP_DanhSachPhieuXuat`, `SP_ChiTietPhieuXuat`, `SP_DSChiTietPX`.
- **Ghi dữ liệu & Bắt lỗi (7 SP):**
  - `SP_ThemPhieuXuat`: chặn trùng `MAPX`, `HOTENKH` rỗng / `< 2` ký tự / không có chữ cái (chặn nhập toàn số `123456`) / chứa ký tự lạ, `NGAY > GETDATE()`, nhân viên nghỉ việc.
  - `SP_SuaPhieuXuat`: chặn phiếu không tồn tại, `HOTENKH` không hợp lệ (rỗng / toàn số / ký tự lạ), `NGAY > GETDATE()`.
  - `SP_XoaPhieuXuat`: chặn nếu phiếu **đang có mặt hàng chi tiết (`CTPX`)** — buộc phải xóa từng dòng `CTPX` trước (mỗi dòng xóa Trigger tự hoàn tồn kho), chỉ cho xóa khi phiếu đã rỗng.
  - `SP_ThemCTPX`: chặn phiếu/VT không tồn tại, `SOLUONG/DONGIA <= 0`, trùng `(MAPX, MAVT)`, **`SOLUONG > Vattu.Soluongton`**.
  - `SP_SuaCTPX`: chặn dòng không tồn tại, `SOLUONG/DONGIA <= 0`, **`SOLUONG > (Vattu.Soluongton + @OldSL)`**.
  - `SP_XoaCTPX`: chặn dòng không tồn tại; xóa `CTPX` trong 1 `TRANSACTION` (Trigger tự hoàn tồn).
  - **`SP_XuatNhieuMatHang`** *(xuất nhanh hàng loạt bằng `OPENJSON`)*: nhận danh sách nhiều mặt hàng dạng JSON (`@DanhSachJSON`), tách bằng `OPENJSON`, gộp mã vật tư trùng, kiểm tra hợp lệ và kiểm tra **toàn bộ tồn kho** trước khi chạy `UPDATE CTPX` + `INSERT INTO CTPX ... SELECT` trong **1 `TRANSACTION` duy nhất** (ACID: nếu 1 mặt hàng thiếu tồn thì `ROLLBACK` cả lô, không xuất nửa vời). Kích hoạt Trigger đa dòng `TRG_CTPX_CapNhatTonKho` và hỗ trợ **Hoàn tác (Undo)**.

---

## 4. Bộ 6 câu thầy hay hỏi xoáy & Cách trả lời ngắn gọn

1. **Hỏi: Một đơn đặt hàng có nhiều phiếu nhập, làm sao đảm bảo tổng số lượng nhập không vượt số lượng đặt?**
   - **Trả lời:** Khi thêm (`SP_ThemCTPN`), em tính tổng `SUM(CTPN.SOLUONG)` của tất cả các `PhieuNhap` có cùng `MasoDDH` cho vật tư đó, rồi so `SL nhập mới <= SL đặt - TongDaNhap`. Khi sửa (`SP_SuaCTPN`), em loại trừ chính phiếu đang sửa (`MAPN <> @Code`) để ra `@DaNhapKhac` rồi kiểm tra `SL mới <= SL đặt - @DaNhapKhac`. Ngoài ra Trigger `TRG_CTPN_CapNhatTonKho` cũng kiểm tra lại lần cuối.

2. **Hỏi: Khi nào được phép xóa Phiếu nhập / Phiếu xuất, và nếu hàng nhập vào rồi đem đi xuất hết thì sao?**
   - **Trả lời:** Em áp dụng quy tắc toàn vẹn cha–con chặt chẽ: **chỉ cho phép xóa đầu phiếu (`PhieuNhap`, `PhieuXuat`) khi phiếu đã rỗng (chưa có dòng `CTPN`/`CTPX`)** để tránh nhân viên bấm nhầm xóa cả phiếu lớn. Muốn xóa phiếu đã ghi hàng, nhân viên phải xóa hết từng dòng chi tiết trước:
     - Khi xóa/giảm dòng `CTPN` (`SP_XoaCTPN`, `SP_SuaCTPN`, Trigger `TRG_CTPN_CapNhatTonKho`), DB luôn kiểm tra `Soluongton >= lượng cần trừ lại`; nếu hàng đã đem đi xuất kho khiến tồn không đủ thì **chặn lại ngay** (không bao giờ để tồn kho âm).
     - Khi xóa dòng `CTPX` (`SP_XoaCTPX`, Trigger `TRG_CTPX_CapNhatTonKho`), tồn kho tự động cộng hoàn trả lại. Khi hết dòng chi tiết mới xóa được đầu phiếu.

3. **Hỏi: Tại sao trong Trigger lại dùng biến bảng `@BienDongTon` với `inserted` và `deleted` thay vì lấy 1 biến `@SL`?**
   - **Trả lời:** Vì trong SQL Server, 1 câu lệnh `UPDATE` hoặc `DELETE` (ví dụ `DELETE FROM CTPN WHERE MAPN = @MAPN` khi xóa cả phiếu) có thể tác động **nhiều dòng cùng lúc**. Dùng bảng ảo `inserted` / `deleted` gom nhóm theo `MAVT` đảm bảo Trigger xử lý đúng cho mọi trường hợp 1 dòng hay nhiều dòng.

4. **Hỏi: Tại sao khi xóa phiếu (`SP_XoaDonDatHang`, `SP_XoaPhieuNhap`, `SP_XoaPhieuXuat`) phải dùng `BEGIN TRANSACTION`?**
   - **Trả lời:** Vì xóa 1 phiếu gồm 2 bước (xóa bảng chi tiết trước, xóa bảng đầu phiếu sau). Nếu bước 1 thành công mà bước 2 lỗi thì sẽ bị mất chi tiết nhưng đầu phiếu vẫn còn. Bọc trong `BEGIN TRY ... BEGIN TRAN ... COMMIT / ROLLBACK` đảm bảo tính nguyên tử (ACID): thành công cả hai hoặc không thay đổi gì.

5. **Hỏi: Em đã áp dụng kỹ thuật tối ưu hóa truy vấn nào trong `05_giao_dich_kho.sql`?**
   - **Trả lời:** Em áp dụng đủ 5 cách của môn học:
     1. *Chọn/chiếu trước, kết sau* (lọc `WHERE` trên `DatHang`/`CTDDH`/`CTPN`/`CTPX` trong subquery trước khi `JOIN` `Vattu`/`Nhanvien`).
     2. *Khử phép kết* (trong `SP_ChiTietDonDatHang`, `SP_ChiTietPhieuNhap`, `SP_ChiTietPhieuXuat`, `SP_HanMucNhapVatTu`: tách lấy `@HoTenNV`, `@NhaCC`, `@TenVT` vào biến cục bộ).
     3. *Biến đổi tương đương* (`MasoDDH = @MasoDDH AND (@MAVT IS NULL OR MAVT = @MAVT)`).
     4. *Thứ tự điều kiện `AND`/`OR`* (`@Kw = N''` đặt đầu `OR`, điều kiện khóa chính đặt đầu `AND`).
     5. *Index sắp thứ tự trước + `WITH (INDEX = ...)`* (`PK_DatHang`, `IX_DatHang_NGAY`, `IX_PhieuNhap_MasoDDH`, `PK_CTPN`, `PK_CTPX`, `PK_Vattu`...).

6. **Hỏi: Nếu một đơn đặt hàng có 50–100 vật tư, sao chép tự động vào phiếu nhập hay xuất nhiều mặt hàng cùng lúc xử lý thế nào để nhanh và không bị lỗi giữa chừng?**
   - **Trả lời:** Em **không** chạy vòng lặp gọi 100 lệnh `INSERT` từ Python (sẽ gây 100 round-trip mạng và dễ bị ghi nửa vời nếu lỗi dòng thứ 50). Thay vào đó em xử lý **theo tập hợp (Set-based)** ngay trong SQL Server bằng 2 SP `SP_NhapToanBoTuDDH` (`INSERT INTO CTPN ... SELECT` từ hàng còn thiếu của `CTDDH`) và `SP_XuatNhieuMatHang` (truyền mảng JSON và bung bằng `OPENJSON`, rồi `INSERT/UPDATE` 1 lần). Toàn bộ nằm trong **1 `BEGIN TRANSACTION` duy nhất** (ACID — lỗi 1 dòng là `ROLLBACK` cả lô), và tận dụng luôn 2 Trigger đa dòng `@BienDongTon` để cập nhật tồn kho chính xác cho toàn bộ 50–100 vật tư chỉ trong 1 lần bắn Trigger.
