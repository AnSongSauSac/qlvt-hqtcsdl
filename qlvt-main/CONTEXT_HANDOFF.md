# CONTEXT HANDOFF — Đồ Án HQTCSDL (Đề 2: Quản Lý Nhập/Xuất Vật Tư — `QLVT`)

> **Hướng dẫn cho AI khi mở trên máy mới (Laptop):**
> Đọc file này trước để nắm trọn ngữ cảnh mà không cần lịch sử chat cũ.

---

## 1. Thông tin sinh viên & Cách làm việc
- **Đề tài:** Đề 2 – Quản lý Nhập/Xuất Vật tư (CSDL `QLVT`, 8 bảng, SQL Server).
- **Công nghệ:** Backend **Python (`Flask` + `pyodbc`)**, Frontend **HTML/CSS/JS thuần** (Jinja2 templates), Database **Microsoft SQL Server**.
- **Phần sinh viên phụ trách chính:** **Phân hệ Giao dịch kho** (`DatHang`/`CTDDH`, `PhieuNhap`/`CTPN`, `PhieuXuat`/`CTPX`).
- **Ưu tiên khi chấm đồ án:** Thầy chấm rất kỹ tầng **Database (Stored Procedures, Triggers, Constraints, bắt lỗi nghiệp vụ, giao tác `BEGIN TRAN`)**.
- **Phong cách hỗ trợ yêu cầu:**
  - Sinh viên còn yếu về code và DB → luôn giải thích ngắn gọn, dễ hiểu để sinh viên nắm bản chất và trình bày được với thầy.
  - Khi làm tính năng mới hoặc sửa lớn, làm **từng bước một**, sinh viên xác nhận rồi mới làm tiếp.

---

## 2. Toàn bộ công việc ĐÃ HOÀN THÀNH trên PC

### A. Tầng Database (`qlvt-main/sql/`)
1. **`01_tables_and_constraints.sql`**:
   - Giữ nguyên 8 bảng + 12 Index phục vụ 5 kỹ thuật tối ưu hóa truy vấn.
   - Đã bổ sung 2 ràng buộc `CHECK`: `CK_DatHang_NhaCC` và `CK_PhieuXuat_HoTenKH` (bắt buộc `>= 2` ký tự, có ít nhất 1 chữ cái tiếng Việt qua `COLLATE Vietnamese_CI_AI`, chặn nhập toàn số `123456` / ký tự lạ, vẫn cho phép tên công ty kèm số như `Dự án Q9`).
2. **`02_triggers.sql`** *(đã viết lại và test 9/9 PASS)*:
   - `TRG_CTPN_CapNhatTonKho`: kiểm tra VT thuộc ĐĐH, tổng SL nhập `<= SL đặt`, gom biến động vào `@BienDongTon` và **kiểm tra không âm kho TRƯỚC khi `UPDATE Vattu`** (sửa bug bản cũ bị nổ `CHECK` tiếng Anh), tự cộng/trừ `Soluongton`.
   - `TRG_CTPX_CapNhatTonKho`: kiểm tra đủ tồn kho trước khi trừ, tự trừ/hoàn `Soluongton`.
   - `TRG_CTDDH_KiemTraRangBuoc` *(mới)*: chặn xóa/đổi `MAVT` dòng đã nhập kho và chặn sửa giảm `SOLUONG` đặt `<` tổng đã nhập.
   - `TRG_PhieuNhap_KiemTraNgay` *(mới)*: chặn đổi `MasoDDH` khi phiếu đã có `CTPN` và chặn `PhieuNhap.NGAY < DatHang.NGAY`.
3. **`05_giao_dich_kho.sql`** *(đã viết lại toàn bộ 18 SP ghi dữ liệu + bổ sung 2 SP xử lý hàng loạt theo tập hợp)*:
   - Giữ nguyên các SP truy vấn + 5 kỹ thuật tối ưu (`WITH (INDEX = ...)`, chọn/chiếu trước kết sau, khử phép kết, biến đổi tương đương, thứ tự `AND/OR`).
   - Đưa toàn bộ **bắt lỗi nghiệp vụ tiếng Việt (`RAISERROR(..., 16, 1)`) + `BEGIN TRY ... BEGIN TRAN ... COMMIT / ROLLBACK`** vào tất cả SP:
     - **Đơn đặt hàng:** `SP_ThemDonDatHang`, `SP_SuaDonDatHang`, `SP_XoaDonDatHang`, `SP_ThemCTDDH`, `SP_SuaCTDDH`, `SP_XoaCTDDH`.
     - **Phiếu nhập:** `SP_ThemPhieuNhap`, `SP_SuaPhieuNhap`, `SP_XoaPhieuNhap` *(chỉ cho xóa phiếu rỗng chưa có `CTPN`)*, `SP_ThemCTPN`, `SP_SuaCTPN`, `SP_XoaCTPN`, **`SP_NhapToanBoTuDDH`** *(sao chép tự động toàn bộ hàng còn thiếu từ ĐĐH bằng `INSERT...SELECT` trong 1 Transaction)*.
     - **Phiếu xuất:** `SP_ThemPhieuXuat`, `SP_SuaPhieuXuat`, `SP_XoaPhieuXuat` *(chỉ cho xóa phiếu rỗng chưa có `CTPX`)*, `SP_ThemCTPX`, `SP_SuaCTPX`, `SP_XoaCTPX`, **`SP_XuatNhieuMatHang`** *(xuất nhanh nhiều mặt hàng bằng `OPENJSON` + `INSERT...SELECT` trong 1 Transaction)*.

### B. Tầng Backend Python (`qlvt-main/src/qlvt/`)
- **`services/common.py`**: thêm `format_db_error(exc)` để trích đúng câu thông báo tiếng Việt từ `RAISERROR` của SQL Server (bỏ tiền tố ODBC kỹ thuật).
- **`services/dat_hang_service.py`, `phieu_nhap_service.py`, `phieu_xuat_service.py`**: đã tinh gọn — chuyển logic bắt lỗi nghiệp vụ về SQL Server, giữ nguyên chuẩn hóa input, phân quyền người lập/Admin và cơ chế Hoàn tác (Undo).
- **`web/routes_kho.py`**: dùng `format_db_error(exc)` khi `flash(...)` lỗi.

### C. Tầng Frontend (`qlvt-main/src/qlvt/web/templates/`)
- Đã xóa sạch toàn bộ nút **`Đóng`** thừa ở góc trên tất cả các modal trên toàn hệ thống (`dat_hang.html`, `phieu_nhap.html`, `phieu_xuat.html`, `accounts.html`, `nhan_vien.html`, `vat_tu.html`, `base.html`), chỉ giữ nút **`Hủy`**.
- **`dat_hang.html` & `phieu_xuat.html`**: đồng bộ kiểm tra tên Nhà cung cấp / Khách hàng bằng JS ngay trong modal (không bị đóng form mất dữ liệu khi nhập sai như `123456`).
- **`base.html`, `dat_hang.html`, `phieu_nhap.html`**: thiết kế lại cột **Tiến độ nhập / Lũy kế đơn** và phần tiến độ trên header đẹp hơn (`.pill` không xuống dòng, có thanh progress bar theo màu trạng thái, **không hiển thị chữ `%`** theo ý sinh viên).
- **`phieu_nhap.html` & `phieu_xuat.html`** *(mới)*: bổ sung nút **⚡ Nhập tất cả hàng còn thiếu** (`POST /phieu-nhap/<mapn>/import-all`) và hộp thoại **⚡ Xuất nhiều mặt hàng** (`POST /phieu-xuat/<mapx>/add-details-bulk`) có tìm kiếm nhanh, chọn hàng loạt, bắt lỗi inline không đóng modal và hỗ trợ **Hoàn tác (Undo)** nguyên tử.

### D. Tài liệu & Tiện ích đã tạo
- **`qlvt-main/HUONG_DAN_BAO_VE_GIAO_DICH_KHO.md`**: tài liệu ôn vấn đáp (3 lớp bảo vệ, bảng tra cứu 4 Trigger & 28 SP, 5 câu thầy hay hỏi xoáy).
- **`c:\HQTCSDL\CHAY_DO_AN.bat`**: file 1-click chạy nhanh đồ án (tự kill tiến trình cũ chiếm cổng 5000, chạy `.venv`, tự mở trình duyệt `http://127.0.0.1:5000`).

---

## 3. Các việc CÒN MỞ / Có thể làm tiếp trên Laptop
1. **Mục 3.2 (Backup & Restore theo thời điểm):**
   - Nhóm mới làm xong phần **Backup** (`SP_SaoLuuCSDL`, `backup.html`).
   - **Chưa có** bảng liệt kê các bản sao lưu theo thời điểm (`RESTORE HEADERONLY`) và chức năng **Restore** (`RESTORE DATABASE [QLVT] ... WITH FILE = @Position, REPLACE`) + quyền `dbcreator` cho `Admin`.
2. Luyện demo & ôn câu hỏi vấn đáp trước khi bảo vệ.

---

## 4. Lưu ý thiết lập khi mới chép sang Laptop
1. **Không copy** thư mục `qlvt-main\.venv` và file `qlvt-main\.env` từ PC sang Laptop (vì `.venv` gắn đường dẫn máy PC, còn `.env` đang trỏ `localhost\SQLEXPRESS` của PC).
2. Trên Laptop, đảm bảo **SQL Server đã bật Mixed Mode (SQL Server and Windows Authentication mode)** và đã Restart service SQL Server.
3. Chạy **`qlvt-main\run.bat`** 1 lần đầu trên Laptop để tự dò SQL Server, tạo `.env`, nạp 7 file `sql\01..07` tạo CSDL `QLVT` và tạo `.venv`.
4. Từ lần thứ 2 trở đi, chỉ cần nhấp đúp **`CHAY_DO_AN.bat`** để chạy nhanh.
5. Tài khoản mẫu: `admin / 123456` (Admin), `nhanvien / 123456` (NhanVien).
