-- =============================================================================
-- FILE 05: STORED PROCEDURES & GIAO TÁC (TRANSACTIONS) KHO: ĐẶT HÀNG, NHẬP, XUẤT
-- Server: LAPTOP-M19TS03A | Database: QLVT
-- Áp dụng đầy đủ 5 kỹ thuật Tối ưu hóa truy vấn trên 1 CSDL:
--   - [Tối ưu - Cách 1]: Dùng phép chọn/chiếu trước, phép kết sau.
--   - [Tối ưu - Cách 2]: Khử phép kết (truy vấn riêng vào biến khi cột dữ liệu không đổi).
--   - [Tối ưu - Cách 3]: Biến đổi tương đương P1 ^ (P2 v P3) để điều kiện xuất hiện 1 lần.
--   - [Tối ưu - Cách 4]: Trong AND đặt điều kiện xác suất sai cao ở đầu; OR thì ngược lại.
--   - [Tối ưu - Cách 5]: Sử dụng chỉ mục sắp thứ tự trước với WITH (INDEX=ten_index).
-- =============================================================================

USE QLVT;
GO

-- Xóa các SP trùng lặp từ phiên bản cũ (đã gộp vào các SP danh sách / chi tiết)
IF OBJECT_ID('dbo.SP_ChiTietMotDongCTDDH', 'P') IS NOT NULL
    DROP PROCEDURE dbo.SP_ChiTietMotDongCTDDH;
IF OBJECT_ID('dbo.SP_ChiTietMotDongCTPN', 'P') IS NOT NULL
    DROP PROCEDURE dbo.SP_ChiTietMotDongCTPN;
IF OBJECT_ID('dbo.SP_ChiTietMotDongCTPX', 'P') IS NOT NULL
    DROP PROCEDURE dbo.SP_ChiTietMotDongCTPX;
IF OBJECT_ID('dbo.SP_KiemTraXoaDatHang', 'P') IS NOT NULL
    DROP PROCEDURE dbo.SP_KiemTraXoaDatHang;
IF OBJECT_ID('dbo.SP_KiemTraXoaPhieuXuat', 'P') IS NOT NULL
    DROP PROCEDURE dbo.SP_KiemTraXoaPhieuXuat;
IF OBJECT_ID('dbo.SP_DSDonHangConCanNhap', 'P') IS NOT NULL
    DROP PROCEDURE dbo.SP_DSDonHangConCanNhap;
IF OBJECT_ID('dbo.SP_LayVatTuConCanNhapTheoDDH', 'P') IS NOT NULL
    DROP PROCEDURE dbo.SP_LayVatTuConCanNhapTheoDDH;
GO

-- =============================================================================
-- PHẦN A: ĐƠN ĐẶT HÀNG & CHI TIẾT ĐƠN ĐẶT HÀNG (DatHang - CTDDH)
-- Ba trạng thái của Đơn đặt hàng:
--   - N'Chưa nhập'    : Chưa có phiếu nhập kho nào hoặc tổng SL đã nhập = 0.
--   - N'Nhập một phần': Đã có phiếu nhập nhưng vẫn còn mặt hàng chưa nhập đủ (0 < SLDaNhap < SLDat).
--   - N'Đã nhập đủ'   : Có mặt hàng và toàn bộ mặt hàng trong đơn đều đã nhập đủ (SLDaNhap >= SLDat).
-- =============================================================================

-- 1. Lấy danh sách đơn đặt hàng (hỗ trợ tìm kiếm theo MasoDDH hoặc NhaCC)
-- Kỹ thuật tối ưu áp dụng:
--   - [Tối ưu - Cách 1 (Chọn/chiếu trước, kết sau)]: Lọc đơn đặt hàng theo `@Kw` trên bảng
--     `DatHang` trước rồi mới thực hiện phép kết `JOIN` với bảng `Nhanvien`.
--   - [Tối ưu - Cách 3 & Cách 4]: Đặt `@Kw = N''` (xác suất đúng cao nhất) ở đầu mệnh đề OR.
--   - [Tối ưu - Cách 5]: Sử dụng `WITH (INDEX = IX_DatHang_NGAY)` và `WITH (INDEX = IX_PhieuNhap_MasoDDH)`.
CREATE OR ALTER PROCEDURE dbo.SP_DanhSachDonDatHang
    @TuKhoa NVARCHAR(100) = N''
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @Kw NVARCHAR(100) = LTRIM(RTRIM(ISNULL(@TuKhoa, N'')));
    DECLARE @Pattern NVARCHAR(102) = N'%' + @Kw + N'%';

    SELECT
        RTRIM(dh.MasoDDH) AS MasoDDH,
        dh.NGAY,
        dh.NhaCC,
        dh.MANV,
        nv.HoTenNV,
        tk.SoMatHang,
        tk.TongSLDat,
        tk.TongSLDaNhap,
        tk.DaCoPhieuNhap,
        tk.TongTriGia,
        CASE
            WHEN tk.DaCoPhieuNhap = 0 OR tk.TongSLDaNhap = 0 THEN N'Chưa nhập'
            WHEN tk.SoMatHang > 0 AND tk.SoDongChuaDu = 0 THEN N'Đã nhập đủ'
            ELSE N'Nhập một phần'
        END AS TrangThaiNhap,
        CASE
            WHEN tk.SoMatHang > 0 AND tk.DaCoPhieuNhap = 1 AND tk.SoDongChuaDu = 0 THEN 1
            ELSE 0
        END AS DaNhapDu
    FROM (
        SELECT MasoDDH, NGAY, NhaCC, MANV
        FROM dbo.DatHang WITH (INDEX = IX_DatHang_NGAY)
        -- [Tối ưu - Cách 3 & Cách 4]: Đặt `@Kw = N''` ở đầu mệnh đề OR
        WHERE @Kw = N'' OR (MasoDDH LIKE @Pattern OR NhaCC LIKE @Pattern)
    ) dh
    JOIN (
        SELECT MANV, HO + N' ' + TEN AS HoTenNV
        FROM dbo.Nhanvien WITH (INDEX = PK_Nhanvien)
    ) nv ON dh.MANV = nv.MANV
    CROSS APPLY (
        SELECT
            COUNT(1) AS SoMatHang,
            ISNULL(SUM(ct.SOLUONG), 0) AS TongSLDat,
            ISNULL(SUM(ISNULL(nhap.SLNhap, 0)), 0) AS TongSLDaNhap,
            ISNULL(SUM(ct.SOLUONG * ct.DONGIA), 0) AS TongTriGia,
            SUM(CASE WHEN ISNULL(nhap.SLNhap, 0) < ct.SOLUONG THEN 1 ELSE 0 END) AS SoDongChuaDu,
            CASE WHEN EXISTS (
                SELECT 1 FROM dbo.PhieuNhap pn WITH (INDEX = IX_PhieuNhap_MasoDDH)
                WHERE pn.MasoDDH = dh.MasoDDH
            ) THEN 1 ELSE 0 END AS DaCoPhieuNhap
        FROM dbo.CTDDH ct WITH (INDEX = PK_CTDDH)
        LEFT JOIN (
            SELECT ctpn.MAVT, SUM(ctpn.SOLUONG) AS SLNhap
            FROM dbo.PhieuNhap pn WITH (INDEX = IX_PhieuNhap_MasoDDH)
            JOIN dbo.CTPN ctpn WITH (INDEX = PK_CTPN) ON pn.MAPN = ctpn.MAPN
            WHERE pn.MasoDDH = dh.MasoDDH
            GROUP BY ctpn.MAVT
        ) nhap ON ct.MAVT = nhap.MAVT
        WHERE ct.MasoDDH = dh.MasoDDH
    ) tk
    ORDER BY dh.NGAY DESC, dh.MasoDDH DESC;
END;
GO

-- 2. Lấy thông tin đầu đơn đặt hàng theo MasoDDH
-- Kỹ thuật tối ưu áp dụng:
--   - [Tối ưu - Cách 2 (Khử phép kết)]: Truy vấn riêng họ tên nhân viên lập đơn vào biến `@HoTenNV`,
--     khử phép kết `JOIN Nhanvien`.
--   - [Tối ưu - Cách 5]: Sử dụng `WITH (INDEX = PK_DatHang)` và `WITH (INDEX = PK_Nhanvien)`.
CREATE OR ALTER PROCEDURE dbo.SP_ChiTietDonDatHang
    @MasoDDH NCHAR(8)
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @MaNV INT;
    DECLARE @HoTenNV NVARCHAR(60);
    DECLARE @NgayNhapSomNhat DATE;

    SELECT @MaNV = MANV
    FROM dbo.DatHang WITH (INDEX = PK_DatHang)
    WHERE MasoDDH = @MasoDDH;

    IF @MaNV IS NULL RETURN;

    -- [Tối ưu - Cách 2 (Khử phép kết)]: Truy vấn riêng tên nhân viên và ngày nhập sớm nhất vào biến
    SELECT @HoTenNV = HO + N' ' + TEN
    FROM dbo.Nhanvien WITH (INDEX = PK_Nhanvien)
    WHERE MANV = @MaNV;

    SELECT @NgayNhapSomNhat = MIN(NGAY)
    FROM dbo.PhieuNhap WITH (INDEX = IX_PhieuNhap_MasoDDH)
    WHERE MasoDDH = @MasoDDH;

    SELECT
        RTRIM(dh.MasoDDH) AS MasoDDH,
        dh.NGAY,
        dh.NhaCC,
        dh.MANV,
        @HoTenNV AS HoTenNV,
        @NgayNhapSomNhat AS NgayNhapSomNhat,
        tk.SoMatHang,
        tk.TongSLDat,
        tk.TongSLDaNhap,
        tk.DaCoPhieuNhap,
        tk.TongTriGia,
        CASE
            WHEN tk.DaCoPhieuNhap = 0 OR tk.TongSLDaNhap = 0 THEN N'Chưa nhập'
            WHEN tk.SoMatHang > 0 AND tk.SoDongChuaDu = 0 THEN N'Đã nhập đủ'
            ELSE N'Nhập một phần'
        END AS TrangThaiNhap,
        CASE
            WHEN tk.SoMatHang > 0 AND tk.DaCoPhieuNhap = 1 AND tk.SoDongChuaDu = 0 THEN 1
            ELSE 0
        END AS DaNhapDu
    FROM dbo.DatHang dh WITH (INDEX = PK_DatHang)
    CROSS APPLY (
        SELECT
            COUNT(1) AS SoMatHang,
            ISNULL(SUM(ct.SOLUONG), 0) AS TongSLDat,
            ISNULL(SUM(ISNULL(nhap.SLNhap, 0)), 0) AS TongSLDaNhap,
            ISNULL(SUM(ct.SOLUONG * ct.DONGIA), 0) AS TongTriGia,
            SUM(CASE WHEN ISNULL(nhap.SLNhap, 0) < ct.SOLUONG THEN 1 ELSE 0 END) AS SoDongChuaDu,
            CASE WHEN @NgayNhapSomNhat IS NOT NULL THEN 1 ELSE 0 END AS DaCoPhieuNhap
        FROM dbo.CTDDH ct WITH (INDEX = PK_CTDDH)
        LEFT JOIN (
            SELECT ctpn.MAVT, SUM(ctpn.SOLUONG) AS SLNhap
            FROM dbo.PhieuNhap pn WITH (INDEX = IX_PhieuNhap_MasoDDH)
            JOIN dbo.CTPN ctpn WITH (INDEX = PK_CTPN) ON pn.MAPN = ctpn.MAPN
            WHERE pn.MasoDDH = @MasoDDH
            GROUP BY ctpn.MAVT
        ) nhap ON ct.MAVT = nhap.MAVT
        WHERE ct.MasoDDH = @MasoDDH
    ) tk
    WHERE dh.MasoDDH = @MasoDDH;
END;
GO

-- 3. Lấy danh sách chi tiết đơn đặt hàng (hoặc 1 dòng cụ thể nếu truyền @MAVT)
--    Kèm số lượng đã nhập (SLDaNhap) và trạng thái từng mặt hàng (Chưa nhập / Nhập một phần / Đã nhập đủ)
-- Kỹ thuật tối ưu áp dụng:
--   - [Tối ưu - Cách 1 (Chọn/chiếu trước, kết sau)]: Chọn trước các dòng `CTDDH` của đơn `@MasoDDH`
--     và các dòng đã nhập của đơn `@MasoDDH` rồi mới kết với bảng `Vattu`.
--   - [Tối ưu - Cách 3 & Cách 4]: Đặt `MasoDDH = @MasoDDH` ở đầu mệnh đề AND,
--     sau đó kiểm tra `(@MAVT IS NULL OR MAVT = @MAVT)`.
--   - [Tối ưu - Cách 5]: Sử dụng `WITH (INDEX = PK_CTDDH)`, `WITH (INDEX = IX_PhieuNhap_MasoDDH)` và `WITH (INDEX = PK_Vattu)`.
CREATE OR ALTER PROCEDURE dbo.SP_DSChiTietDDH
    @MasoDDH NCHAR(8),
    @MAVT NCHAR(4) = NULL
AS
BEGIN
    SET NOCOUNT ON;

    -- [Tối ưu - Cách 1, 3, 4, 5]: Chọn/chiếu trước trên CTDDH và PhieuNhap theo @MasoDDH, kết Vattu sau
    SELECT
        RTRIM(ct.MasoDDH) AS MasoDDH,
        RTRIM(ct.MAVT) AS MAVT,
        vt.TENVT,
        vt.DVT,
        ct.SOLUONG,
        ct.DONGIA,
        (ct.SOLUONG * ct.DONGIA) AS ThanhTien,
        ISNULL(nhap.SLDaNhap, 0) AS SLDaNhap,
        (ct.SOLUONG - ISNULL(nhap.SLDaNhap, 0)) AS SLConLai,
        CASE
            WHEN ISNULL(nhap.SLDaNhap, 0) = 0 THEN N'Chưa nhập'
            WHEN ISNULL(nhap.SLDaNhap, 0) < ct.SOLUONG THEN N'Nhập một phần'
            ELSE N'Đã nhập đủ'
        END AS TrangThaiDong
    FROM (
        SELECT MasoDDH, MAVT, SOLUONG, DONGIA
        FROM dbo.CTDDH WITH (INDEX = PK_CTDDH)
        WHERE MasoDDH = @MasoDDH AND (@MAVT IS NULL OR MAVT = @MAVT)
    ) ct
    LEFT JOIN (
        SELECT ctpn.MAVT, SUM(ctpn.SOLUONG) AS SLDaNhap
        FROM (
            SELECT MAPN
            FROM dbo.PhieuNhap WITH (INDEX = IX_PhieuNhap_MasoDDH)
            WHERE MasoDDH = @MasoDDH
        ) pn
        JOIN (
            SELECT MAPN, MAVT, SOLUONG
            FROM dbo.CTPN WITH (INDEX = PK_CTPN)
        ) ctpn ON pn.MAPN = ctpn.MAPN
        GROUP BY ctpn.MAVT
    ) nhap ON ct.MAVT = nhap.MAVT
    JOIN (
        SELECT MAVT, TENVT, DVT
        FROM dbo.Vattu WITH (INDEX = PK_Vattu)
    ) vt ON ct.MAVT = vt.MAVT
    ORDER BY ct.MAVT ASC;
END;
GO

-- 4. Lập đầu đơn đặt hàng mới (Bắt lỗi nghiệp vụ đầy đủ + Giao tác)
CREATE OR ALTER PROCEDURE dbo.SP_ThemDonDatHang
    @MasoDDH NCHAR(8),
    @NGAY DATE,
    @NhaCC NVARCHAR(100),
    @MANV INT
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @Code NCHAR(8) = UPPER(LTRIM(RTRIM(ISNULL(@MasoDDH, N''))));
    DECLARE @NhaCCClean NVARCHAR(100) = LTRIM(RTRIM(ISNULL(@NhaCC, N'')));
    DECLARE @TrangThaiXoa BIT;

    -- Bắt lỗi 1: Mã đơn đặt hàng rỗng hoặc trùng khóa chính
    IF @Code = N''
    BEGIN
        RAISERROR(N'Mã đơn đặt hàng không được để trống!', 16, 1);
        RETURN;
    END;

    IF EXISTS (SELECT 1 FROM dbo.DatHang WITH (INDEX = PK_DatHang) WHERE MasoDDH = @Code)
    BEGIN
        RAISERROR(N'Đơn đặt hàng ''%s'' đã tồn tại!', 16, 1, @Code);
        RETURN;
    END;

    -- Bắt lỗi 2: Tên nhà cung cấp hợp lệ (không rỗng, >= 2 ký tự, phải có chữ cái, không chứa ký tự lạ)
    IF @NhaCCClean = N''
    BEGIN
        RAISERROR(N'Tên nhà cung cấp không được để trống!', 16, 1);
        RETURN;
    END;

    IF LEN(@NhaCCClean) < 2
    BEGIN
        RAISERROR(N'Tên nhà cung cấp phải có ít nhất 2 ký tự!', 16, 1);
        RETURN;
    END;

    IF @NhaCCClean COLLATE Vietnamese_CI_AI NOT LIKE N'%[a-z]%'
    BEGIN
        RAISERROR(N'Tên nhà cung cấp phải chứa ít nhất một chữ cái (không được chỉ nhập số hoặc ký tự đặc biệt)!', 16, 1);
        RETURN;
    END;

    IF @NhaCCClean COLLATE Vietnamese_CI_AI LIKE N'%[^a-z0-9 .,()&/-]%'
    BEGIN
        RAISERROR(N'Tên nhà cung cấp chứa ký tự không hợp lệ!', 16, 1);
        RETURN;
    END;

    -- Bắt lỗi 3: Ngày đặt hàng không hợp lệ hoặc lớn hơn ngày hiện tại
    IF @NGAY IS NULL OR @NGAY > CAST(GETDATE() AS DATE)
    BEGIN
        RAISERROR(N'Ngày đặt hàng không hợp lệ hoặc lớn hơn ngày hiện tại!', 16, 1);
        RETURN;
    END;

    -- Bắt lỗi 4: Nhân viên lập đơn phải tồn tại và đang làm việc (TrangThaiXoa = 0)
    SELECT @TrangThaiXoa = TrangThaiXoa
    FROM dbo.Nhanvien WITH (INDEX = PK_Nhanvien)
    WHERE MANV = @MANV;

    IF @TrangThaiXoa IS NULL
    BEGIN
        RAISERROR(N'Không tìm thấy nhân viên lập đơn đặt hàng!', 16, 1);
        RETURN;
    END;

    IF @TrangThaiXoa = 1
    BEGIN
        RAISERROR(N'Nhân viên đã nghỉ việc, không được phép lập đơn đặt hàng mới!', 16, 1);
        RETURN;
    END;

    BEGIN TRY
        BEGIN TRANSACTION;

        INSERT INTO dbo.DatHang (MasoDDH, NGAY, NhaCC, MANV)
        VALUES (@Code, @NGAY, @NhaCCClean, @MANV);

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END;
GO

-- 5. Cập nhật thông tin đầu đơn đặt hàng (Bắt lỗi nghiệp vụ đầy đủ + Giao tác)
CREATE OR ALTER PROCEDURE dbo.SP_SuaDonDatHang
    @MasoDDH NCHAR(8),
    @NGAY DATE,
    @NhaCC NVARCHAR(100),
    @MANV INT
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @Code NCHAR(8) = UPPER(LTRIM(RTRIM(ISNULL(@MasoDDH, N''))));
    DECLARE @NhaCCClean NVARCHAR(100) = LTRIM(RTRIM(ISNULL(@NhaCC, N'')));
    DECLARE @OldMANV INT;
    DECLARE @NgayNhapSomNhat DATE;
    DECLARE @SoMatHang INT = 0, @SoDongChuaDu INT = 0;
    DECLARE @TrangThaiXoa BIT;

    -- Bắt lỗi 1: Đơn đặt hàng phải tồn tại
    SELECT @OldMANV = MANV
    FROM dbo.DatHang WITH (INDEX = PK_DatHang)
    WHERE MasoDDH = @Code;

    IF @OldMANV IS NULL
    BEGIN
        RAISERROR(N'Không tìm thấy đơn đặt hàng ''%s'' để cập nhật!', 16, 1, @Code);
        RETURN;
    END;

    -- Bắt lỗi 2: Kiểm tra đơn hàng đã nhập đủ chưa (đã nhập đủ thì khóa chỉnh sửa)
    SELECT @NgayNhapSomNhat = MIN(NGAY)
    FROM dbo.PhieuNhap WITH (INDEX = IX_PhieuNhap_MasoDDH)
    WHERE MasoDDH = @Code;

    IF @NgayNhapSomNhat IS NOT NULL
    BEGIN
        SELECT
            @SoMatHang = COUNT(1),
            @SoDongChuaDu = SUM(CASE WHEN ISNULL(nhap.SLNhap, 0) < ct.SOLUONG THEN 1 ELSE 0 END)
        FROM dbo.CTDDH ct WITH (INDEX = PK_CTDDH)
        LEFT JOIN (
            SELECT ctpn.MAVT, SUM(ctpn.SOLUONG) AS SLNhap
            FROM dbo.PhieuNhap pn WITH (INDEX = IX_PhieuNhap_MasoDDH)
            JOIN dbo.CTPN ctpn WITH (INDEX = PK_CTPN) ON pn.MAPN = ctpn.MAPN
            WHERE pn.MasoDDH = @Code
            GROUP BY ctpn.MAVT
        ) nhap ON ct.MAVT = nhap.MAVT
        WHERE ct.MasoDDH = @Code;

        IF @SoMatHang > 0 AND @SoDongChuaDu = 0
        BEGIN
            RAISERROR(N'Đơn đặt hàng ''%s'' đã nhập đủ toàn bộ mặt hàng nên đã khóa chỉnh sửa!', 16, 1, @Code);
            RETURN;
        END;
    END;

    -- Bắt lỗi 3: Tên nhà cung cấp hợp lệ (không rỗng, >= 2 ký tự, phải có chữ cái, không chứa ký tự lạ)
    IF @NhaCCClean = N''
    BEGIN
        RAISERROR(N'Tên nhà cung cấp không được để trống!', 16, 1);
        RETURN;
    END;

    IF LEN(@NhaCCClean) < 2
    BEGIN
        RAISERROR(N'Tên nhà cung cấp phải có ít nhất 2 ký tự!', 16, 1);
        RETURN;
    END;

    IF @NhaCCClean COLLATE Vietnamese_CI_AI NOT LIKE N'%[a-z]%'
    BEGIN
        RAISERROR(N'Tên nhà cung cấp phải chứa ít nhất một chữ cái (không được chỉ nhập số hoặc ký tự đặc biệt)!', 16, 1);
        RETURN;
    END;

    IF @NhaCCClean COLLATE Vietnamese_CI_AI LIKE N'%[^a-z0-9 .,()&/-]%'
    BEGIN
        RAISERROR(N'Tên nhà cung cấp chứa ký tự không hợp lệ!', 16, 1);
        RETURN;
    END;

    -- Bắt lỗi 4: Ngày đặt không được lớn hơn ngày hiện tại
    IF @NGAY IS NULL OR @NGAY > CAST(GETDATE() AS DATE)
    BEGIN
        RAISERROR(N'Ngày đặt hàng không hợp lệ hoặc lớn hơn ngày hiện tại!', 16, 1);
        RETURN;
    END;

    -- Bắt lỗi 5: Nếu đã có phiếu nhập, ngày đặt mới không được lớn hơn ngày phiếu nhập sớm nhất
    IF @NgayNhapSomNhat IS NOT NULL AND @NGAY > @NgayNhapSomNhat
    BEGIN
        DECLARE @StrNgayNhap NVARCHAR(10) = CONVERT(NVARCHAR(10), @NgayNhapSomNhat, 23);
        RAISERROR(N'Đơn hàng đã nhập một phần ngày %s, ngày đặt hàng không được lớn hơn ngày nhập kho!', 16, 1, @StrNgayNhap);
        RETURN;
    END;

    -- Bắt lỗi 6: Kiểm tra nhân viên tồn tại (nếu đổi sang NV mới thì NV mới phải đang làm việc)
    SELECT @TrangThaiXoa = TrangThaiXoa
    FROM dbo.Nhanvien WITH (INDEX = PK_Nhanvien)
    WHERE MANV = @MANV;

    IF @TrangThaiXoa IS NULL
    BEGIN
        RAISERROR(N'Không tìm thấy nhân viên mã %d!', 16, 1, @MANV);
        RETURN;
    END;

    IF @MANV <> @OldMANV AND @TrangThaiXoa = 1
    BEGIN
        RAISERROR(N'Nhân viên được chọn đã nghỉ việc, không thể gán cho đơn đặt hàng!', 16, 1);
        RETURN;
    END;

    BEGIN TRY
        BEGIN TRANSACTION;

        UPDATE dbo.DatHang
        SET NGAY = @NGAY,
            NhaCC = @NhaCCClean,
            MANV = @MANV
        WHERE MasoDDH = @Code;

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END;
GO

-- 6. Xóa toàn bộ Đơn đặt hàng gồm cả chi tiết CTDDH và đầu đơn DatHang trong 1 Giao tác
CREATE OR ALTER PROCEDURE dbo.SP_XoaDonDatHang
    @MasoDDH NCHAR(8)
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @Code NCHAR(8) = UPPER(LTRIM(RTRIM(ISNULL(@MasoDDH, N''))));

    -- Bắt lỗi 1: Đơn đặt hàng phải tồn tại
    IF NOT EXISTS (SELECT 1 FROM dbo.DatHang WITH (INDEX = PK_DatHang) WHERE MasoDDH = @Code)
    BEGIN
        RAISERROR(N'Không tìm thấy đơn đặt hàng ''%s'' để xóa!', 16, 1, @Code);
        RETURN;
    END;

    -- Bắt lỗi 2: Chặn xóa nếu đơn đặt hàng đã phát sinh phiếu nhập kho
    IF EXISTS (SELECT 1 FROM dbo.PhieuNhap WITH (INDEX = IX_PhieuNhap_MasoDDH) WHERE MasoDDH = @Code)
    BEGIN
        RAISERROR(N'Không thể xóa vì Đơn đặt hàng ''%s'' đã phát sinh Phiếu nhập kho!', 16, 1, @Code);
        RETURN;
    END;

    BEGIN TRY
        BEGIN TRANSACTION;

        DELETE FROM dbo.CTDDH WHERE MasoDDH = @Code;
        DELETE FROM dbo.DatHang WHERE MasoDDH = @Code;

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END;
GO

-- 7. Thêm mặt hàng vào chi tiết đơn đặt hàng CTDDH (Bắt lỗi nghiệp vụ đầy đủ + Giao tác)
CREATE OR ALTER PROCEDURE dbo.SP_ThemCTDDH
    @MasoDDH NCHAR(8),
    @MAVT NCHAR(4),
    @SOLUONG INT,
    @DONGIA FLOAT
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @Code NCHAR(8) = UPPER(LTRIM(RTRIM(ISNULL(@MasoDDH, N''))));
    DECLARE @VT NCHAR(4) = UPPER(LTRIM(RTRIM(ISNULL(@MAVT, N''))));
    DECLARE @SoMatHang INT = 0, @SoDongChuaDu INT = 0;

    -- Bắt lỗi 1: Đơn đặt hàng phải tồn tại
    IF NOT EXISTS (SELECT 1 FROM dbo.DatHang WITH (INDEX = PK_DatHang) WHERE MasoDDH = @Code)
    BEGIN
        RAISERROR(N'Không tìm thấy đơn đặt hàng ''%s''!', 16, 1, @Code);
        RETURN;
    END;

    -- Bắt lỗi 2: Chặn thêm nếu đơn đặt hàng đã nhập đủ
    IF EXISTS (SELECT 1 FROM dbo.PhieuNhap WITH (INDEX = IX_PhieuNhap_MasoDDH) WHERE MasoDDH = @Code)
    BEGIN
        SELECT
            @SoMatHang = COUNT(1),
            @SoDongChuaDu = SUM(CASE WHEN ISNULL(nhap.SLNhap, 0) < ct.SOLUONG THEN 1 ELSE 0 END)
        FROM dbo.CTDDH ct WITH (INDEX = PK_CTDDH)
        LEFT JOIN (
            SELECT ctpn.MAVT, SUM(ctpn.SOLUONG) AS SLNhap
            FROM dbo.PhieuNhap pn WITH (INDEX = IX_PhieuNhap_MasoDDH)
            JOIN dbo.CTPN ctpn WITH (INDEX = PK_CTPN) ON pn.MAPN = ctpn.MAPN
            WHERE pn.MasoDDH = @Code
            GROUP BY ctpn.MAVT
        ) nhap ON ct.MAVT = nhap.MAVT
        WHERE ct.MasoDDH = @Code;

        IF @SoMatHang > 0 AND @SoDongChuaDu = 0
        BEGIN
            RAISERROR(N'Đơn đặt hàng ''%s'' đã nhập đủ toàn bộ mặt hàng, không thể thêm mới!', 16, 1, @Code);
            RETURN;
        END;
    END;

    -- Bắt lỗi 3: Vật tư phải tồn tại trong danh mục
    IF NOT EXISTS (SELECT 1 FROM dbo.Vattu WITH (INDEX = PK_Vattu) WHERE MAVT = @VT)
    BEGIN
        RAISERROR(N'Vật tư ''%s'' không tồn tại trong danh mục!', 16, 1, @VT);
        RETURN;
    END;

    -- Bắt lỗi 4: Số lượng > 0 và Đơn giá > 0
    IF @SOLUONG IS NULL OR @SOLUONG <= 0
    BEGIN
        RAISERROR(N'Số lượng đặt phải lớn hơn 0!', 16, 1);
        RETURN;
    END;

    IF @DONGIA IS NULL OR @DONGIA <= 0
    BEGIN
        RAISERROR(N'Đơn giá đặt phải lớn hơn 0!', 16, 1);
        RETURN;
    END;

    -- Bắt lỗi 5: Không thêm trùng vật tư trong cùng 1 đơn đặt hàng
    IF EXISTS (SELECT 1 FROM dbo.CTDDH WITH (INDEX = PK_CTDDH) WHERE MasoDDH = @Code AND MAVT = @VT)
    BEGIN
        RAISERROR(N'Vật tư ''%s'' đã tồn tại trong đơn đặt hàng ''%s''!', 16, 1, @VT, @Code);
        RETURN;
    END;

    BEGIN TRY
        BEGIN TRANSACTION;

        INSERT INTO dbo.CTDDH (MasoDDH, MAVT, SOLUONG, DONGIA)
        VALUES (@Code, @VT, @SOLUONG, @DONGIA);

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END;
GO

-- 8. Cập nhật dòng chi tiết đơn đặt hàng CTDDH (Bắt lỗi SL đặt >= SL đã nhập + Giao tác)
CREATE OR ALTER PROCEDURE dbo.SP_SuaCTDDH
    @MasoDDH NCHAR(8),
    @MAVT NCHAR(4),
    @SOLUONG INT,
    @DONGIA FLOAT
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @Code NCHAR(8) = UPPER(LTRIM(RTRIM(ISNULL(@MasoDDH, N''))));
    DECLARE @VT NCHAR(4) = UPPER(LTRIM(RTRIM(ISNULL(@MAVT, N''))));
    DECLARE @SLDaNhap INT = 0;
    DECLARE @SoMatHang INT = 0, @SoDongChuaDu INT = 0;

    -- Bắt lỗi 1: Dòng chi tiết phải tồn tại
    IF NOT EXISTS (SELECT 1 FROM dbo.CTDDH WITH (INDEX = PK_CTDDH) WHERE MasoDDH = @Code AND MAVT = @VT)
    BEGIN
        RAISERROR(N'Không tìm thấy vật tư ''%s'' trong đơn đặt hàng ''%s''!', 16, 1, @VT, @Code);
        RETURN;
    END;

    -- Bắt lỗi 2: Chặn sửa nếu đơn đã nhập đủ
    IF EXISTS (SELECT 1 FROM dbo.PhieuNhap WITH (INDEX = IX_PhieuNhap_MasoDDH) WHERE MasoDDH = @Code)
    BEGIN
        SELECT
            @SoMatHang = COUNT(1),
            @SoDongChuaDu = SUM(CASE WHEN ISNULL(nhap.SLNhap, 0) < ct.SOLUONG THEN 1 ELSE 0 END)
        FROM dbo.CTDDH ct WITH (INDEX = PK_CTDDH)
        LEFT JOIN (
            SELECT ctpn.MAVT, SUM(ctpn.SOLUONG) AS SLNhap
            FROM dbo.PhieuNhap pn WITH (INDEX = IX_PhieuNhap_MasoDDH)
            JOIN dbo.CTPN ctpn WITH (INDEX = PK_CTPN) ON pn.MAPN = ctpn.MAPN
            WHERE pn.MasoDDH = @Code
            GROUP BY ctpn.MAVT
        ) nhap ON ct.MAVT = nhap.MAVT
        WHERE ct.MasoDDH = @Code;

        IF @SoMatHang > 0 AND @SoDongChuaDu = 0
        BEGIN
            RAISERROR(N'Đơn đặt hàng ''%s'' đã nhập đủ toàn bộ mặt hàng nên đã khóa chỉnh sửa!', 16, 1, @Code);
            RETURN;
        END;
    END;

    -- Bắt lỗi 3: Số lượng > 0 và Đơn giá > 0
    IF @SOLUONG IS NULL OR @SOLUONG <= 0
    BEGIN
        RAISERROR(N'Số lượng đặt phải lớn hơn 0!', 16, 1);
        RETURN;
    END;

    IF @DONGIA IS NULL OR @DONGIA <= 0
    BEGIN
        RAISERROR(N'Đơn giá đặt phải lớn hơn 0!', 16, 1);
        RETURN;
    END;

    -- Bắt lỗi 4: Số lượng đặt mới phải >= tổng số lượng đã nhập kho của mặt hàng này
    SELECT @SLDaNhap = ISNULL(SUM(ctpn.SOLUONG), 0)
    FROM (
        SELECT MAPN FROM dbo.PhieuNhap WITH (INDEX = IX_PhieuNhap_MasoDDH)
        WHERE MasoDDH = @Code
    ) pn
    JOIN dbo.CTPN ctpn WITH (INDEX = PK_CTPN)
      ON pn.MAPN = ctpn.MAPN AND ctpn.MAVT = @VT;

    IF @SOLUONG < @SLDaNhap
    BEGIN
        RAISERROR(N'Mặt hàng ''%s'' đã nhập kho %d, số lượng đặt mới không được nhỏ hơn %d!', 16, 1, @VT, @SLDaNhap, @SLDaNhap);
        RETURN;
    END;

    BEGIN TRY
        BEGIN TRANSACTION;

        UPDATE dbo.CTDDH
        SET SOLUONG = @SOLUONG,
            DONGIA = @DONGIA
        WHERE MasoDDH = @Code AND MAVT = @VT;

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END;
GO

-- 9. Xóa 1 dòng mặt hàng khỏi chi tiết đơn đặt hàng CTDDH (Chặn xóa dòng đã nhập kho)
CREATE OR ALTER PROCEDURE dbo.SP_XoaCTDDH
    @MasoDDH NCHAR(8),
    @MAVT NCHAR(4)
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @Code NCHAR(8) = UPPER(LTRIM(RTRIM(ISNULL(@MasoDDH, N''))));
    DECLARE @VT NCHAR(4) = UPPER(LTRIM(RTRIM(ISNULL(@MAVT, N''))));
    DECLARE @SLDaNhap INT = 0;

    -- Bắt lỗi 1: Dòng chi tiết phải tồn tại
    IF NOT EXISTS (SELECT 1 FROM dbo.CTDDH WITH (INDEX = PK_CTDDH) WHERE MasoDDH = @Code AND MAVT = @VT)
    BEGIN
        RAISERROR(N'Không tìm thấy mặt hàng ''%s'' trong đơn đặt hàng ''%s'' để xóa!', 16, 1, @VT, @Code);
        RETURN;
    END;

    -- Bắt lỗi 2: Chặn xóa nếu mặt hàng này đã được nhập kho
    SELECT @SLDaNhap = ISNULL(SUM(ctpn.SOLUONG), 0)
    FROM (
        SELECT MAPN FROM dbo.PhieuNhap WITH (INDEX = IX_PhieuNhap_MasoDDH)
        WHERE MasoDDH = @Code
    ) pn
    JOIN dbo.CTPN ctpn WITH (INDEX = PK_CTPN)
      ON pn.MAPN = ctpn.MAPN AND ctpn.MAVT = @VT;

    IF @SLDaNhap > 0
    BEGIN
        RAISERROR(N'Không thể xóa mặt hàng ''%s'' khỏi đơn ''%s'' vì mặt hàng này đã được nhập kho (%d)!', 16, 1, @VT, @Code, @SLDaNhap);
        RETURN;
    END;

    BEGIN TRY
        BEGIN TRANSACTION;

        DELETE FROM dbo.CTDDH
        WHERE MasoDDH = @Code AND MAVT = @VT;

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END;
GO

-- =============================================================================
-- PHẦN B: PHIẾU NHẬP KHO & CHI TIẾT PHIẾU NHẬP (PhieuNhap - CTPN)
-- =============================================================================

-- 1. Lấy danh sách phiếu nhập kho (hỗ trợ tìm kiếm theo MAPN, MasoDDH, NhaCC)
--    Kèm số mặt hàng trong phiếu (SoMatHang), tổng trị giá và trạng thái nhập của Đơn đặt hàng (TrangThaiDDH)
-- Kỹ thuật tối ưu áp dụng:
--   - [Tối ưu - Cách 1 (Chọn/chiếu trước, kết sau)]: Chiếu các cột cần thiết từ `PhieuNhap`,
--     `DatHang` và `Nhanvien` trước khi kết.
--   - [Tối ưu - Cách 3 & Cách 4]: Đặt `@Kw = N''` (xác suất đúng cao nhất) ở đầu mệnh đề OR.
--   - [Tối ưu - Cách 5]: Sử dụng `WITH (INDEX = PK_CTPN)` khi tính tổng trị giá từng phiếu.
CREATE OR ALTER PROCEDURE dbo.SP_DanhSachPhieuNhap
    @TuKhoa NVARCHAR(100) = N''
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @Kw NVARCHAR(100) = LTRIM(RTRIM(ISNULL(@TuKhoa, N'')));
    DECLARE @Pattern NVARCHAR(102) = N'%' + @Kw + N'%';

    SELECT
        RTRIM(pn.MAPN) AS MAPN,
        pn.NGAY,
        RTRIM(pn.MasoDDH) AS MasoDDH,
        dh.NhaCC,
        pn.MANV,
        nv.HoTenNV,
        ct_pn.SoMatHang,
        ct_pn.TongTriGia,
        CASE
            WHEN ddh_tk.TongSLDaNhap = 0 THEN N'Chưa nhập'
            WHEN ddh_tk.SoDongChuaDu = 0 AND ddh_tk.SoMatHangDDH > 0 THEN N'Đã nhập đủ'
            ELSE N'Nhập một phần'
        END AS TrangThaiDDH
    FROM (
        SELECT MAPN, NGAY, MasoDDH, MANV
        FROM dbo.PhieuNhap WITH (INDEX = PK_PhieuNhap)
    ) pn
    JOIN (
        SELECT MasoDDH, NhaCC
        FROM dbo.DatHang WITH (INDEX = PK_DatHang)
    ) dh ON pn.MasoDDH = dh.MasoDDH
    JOIN (
        SELECT MANV, HO + N' ' + TEN AS HoTenNV
        FROM dbo.Nhanvien WITH (INDEX = PK_Nhanvien)
    ) nv ON pn.MANV = nv.MANV
    CROSS APPLY (
        SELECT
            COUNT(1) AS SoMatHang,
            ISNULL(SUM(ctpn.SOLUONG * ctpn.DONGIA), 0) AS TongTriGia
        FROM dbo.CTPN ctpn WITH (INDEX = PK_CTPN)
        WHERE ctpn.MAPN = pn.MAPN
    ) ct_pn
    CROSS APPLY (
        SELECT
            COUNT(1) AS SoMatHangDDH,
            ISNULL(SUM(ISNULL(nhap.SLNhap, 0)), 0) AS TongSLDaNhap,
            SUM(CASE WHEN ISNULL(nhap.SLNhap, 0) < ct.SOLUONG THEN 1 ELSE 0 END) AS SoDongChuaDu
        FROM dbo.CTDDH ct WITH (INDEX = PK_CTDDH)
        LEFT JOIN (
            SELECT c2.MAVT, SUM(c2.SOLUONG) AS SLNhap
            FROM dbo.PhieuNhap p2 WITH (INDEX = IX_PhieuNhap_MasoDDH)
            JOIN dbo.CTPN c2 WITH (INDEX = PK_CTPN) ON p2.MAPN = c2.MAPN
            WHERE p2.MasoDDH = pn.MasoDDH
            GROUP BY c2.MAVT
        ) nhap ON ct.MAVT = nhap.MAVT
        WHERE ct.MasoDDH = pn.MasoDDH
    ) ddh_tk
    WHERE @Kw = N''
       OR (pn.MAPN LIKE @Pattern OR pn.MasoDDH LIKE @Pattern OR dh.NhaCC LIKE @Pattern)
    ORDER BY pn.NGAY DESC, pn.MAPN DESC;
END;
GO

-- 2. Lấy thông tin đầu phiếu nhập kho theo MAPN kèm tiến độ nhập của đơn đặt hàng
-- Kỹ thuật tối ưu áp dụng:
--   - [Tối ưu - Cách 2 (Khử phép kết)]: Truy vấn riêng thông tin đơn đặt hàng (`@NhaCC`, `@NgayDatHang`)
--     và tên nhân viên (`@HoTenNV`) vào biến cục bộ, khử phép kết 3 bảng (`PhieuNhap - DatHang - Nhanvien`).
--   - [Tối ưu - Cách 5]: Sử dụng `WITH (INDEX = PK_PhieuNhap)`, `WITH (INDEX = PK_DatHang)`, `WITH (INDEX = PK_Nhanvien)`.
CREATE OR ALTER PROCEDURE dbo.SP_ChiTietPhieuNhap
    @MAPN NCHAR(8)
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @MasoDDH NCHAR(8), @MaNV INT;
    DECLARE @NhaCC NVARCHAR(100), @NgayDatHang DATE, @HoTenNV NVARCHAR(60);
    DECLARE @TongSLDatDDH INT = 0, @TongSLDaNhapDDH INT = 0, @SoDongChuaDu INT = 0, @SoMatHangDDH INT = 0;
    DECLARE @SoMatHang INT = 0;
    DECLARE @MatHangDaXuat NVARCHAR(60) = NULL;

    SELECT @MasoDDH = MasoDDH, @MaNV = MANV
    FROM dbo.PhieuNhap WITH (INDEX = PK_PhieuNhap)
    WHERE MAPN = @MAPN;

    IF @MasoDDH IS NULL RETURN;

    -- [Tối ưu - Cách 2 (Khử phép kết)]: Truy vấn riêng bảng DatHang và Nhanvien vào biến
    SELECT @NhaCC = NhaCC, @NgayDatHang = NGAY
    FROM dbo.DatHang WITH (INDEX = PK_DatHang)
    WHERE MasoDDH = @MasoDDH;

    SELECT @HoTenNV = HO + N' ' + TEN
    FROM dbo.Nhanvien WITH (INDEX = PK_Nhanvien)
    WHERE MANV = @MaNV;

    SELECT @SoMatHang = COUNT(1)
    FROM dbo.CTPN WITH (INDEX = PK_CTPN)
    WHERE MAPN = @MAPN;

    SELECT TOP 1 @MatHangDaXuat = vt.TENVT + N' (' + RTRIM(ctpn.MAVT) + N')'
    FROM dbo.CTPN ctpn WITH (INDEX = PK_CTPN)
    JOIN dbo.Vattu vt WITH (INDEX = PK_Vattu) ON ctpn.MAVT = vt.MAVT
    WHERE ctpn.MAPN = @MAPN AND vt.Soluongton < ctpn.SOLUONG;

    SELECT
        @SoMatHangDDH = COUNT(1),
        @TongSLDatDDH = ISNULL(SUM(ct.SOLUONG), 0),
        @TongSLDaNhapDDH = ISNULL(SUM(ISNULL(nhap.SLNhap, 0)), 0),
        @SoDongChuaDu = SUM(CASE WHEN ISNULL(nhap.SLNhap, 0) < ct.SOLUONG THEN 1 ELSE 0 END)
    FROM dbo.CTDDH ct WITH (INDEX = PK_CTDDH)
    LEFT JOIN (
        SELECT c2.MAVT, SUM(c2.SOLUONG) AS SLNhap
        FROM dbo.PhieuNhap p2 WITH (INDEX = IX_PhieuNhap_MasoDDH)
        JOIN dbo.CTPN c2 WITH (INDEX = PK_CTPN) ON p2.MAPN = c2.MAPN
        WHERE p2.MasoDDH = @MasoDDH
        GROUP BY c2.MAVT
    ) nhap ON ct.MAVT = nhap.MAVT
    WHERE ct.MasoDDH = @MasoDDH;

    SELECT
        RTRIM(MAPN) AS MAPN,
        NGAY,
        RTRIM(MasoDDH) AS MasoDDH,
        @NhaCC AS NhaCC,
        @NgayDatHang AS NgayDatHang,
        MANV,
        @HoTenNV AS HoTenNV,
        @TongSLDatDDH AS TongSLDatDDH,
        @TongSLDaNhapDDH AS TongSLDaNhapDDH,
        @SoMatHang AS SoMatHang,
        CASE WHEN @SoMatHang = 0 THEN 1 ELSE 0 END AS CoTheXoaPhieu,
        @MatHangDaXuat AS MatHangDaXuat,
        CASE
            WHEN @TongSLDaNhapDDH = 0 THEN N'Chưa nhập'
            WHEN @SoMatHangDDH > 0 AND @SoDongChuaDu = 0 THEN N'Đã nhập đủ'
            ELSE N'Nhập một phần'
        END AS TrangThaiDDH
    FROM dbo.PhieuNhap WITH (INDEX = PK_PhieuNhap)
    WHERE MAPN = @MAPN;
END;
GO

-- 3. Lấy danh sách chi tiết phiếu nhập (hoặc 1 dòng cụ thể nếu truyền @MAVT)
--    Kèm SLDat, SLDaNhap toàn đơn, SLToiThieuPhieuNay, SLToiDaPhieuNay, CoTheXoaDong và trạng thái dòng mặt hàng
-- Kỹ thuật tối ưu áp dụng:
--   - [Tối ưu - Cách 1 (Chọn/chiếu trước, kết sau)]: Chọn trước các dòng `CTPN` của phiếu `@MAPN`
--     rồi mới kết với bảng `Vattu` và `CTDDH`.
--   - [Tối ưu - Cách 3 & Cách 4]: Đặt `MAPN = @MAPN` ở đầu mệnh đề AND trước `(@MAVT IS NULL OR MAVT = @MAVT)`.
--   - [Tối ưu - Cách 5]: Sử dụng `WITH (INDEX = PK_CTPN)` và `WITH (INDEX = PK_Vattu)`.
CREATE OR ALTER PROCEDURE dbo.SP_DSChiTietPN
    @MAPN NCHAR(8),
    @MAVT NCHAR(4) = NULL
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @MasoDDH NCHAR(8);
    SELECT @MasoDDH = MasoDDH
    FROM dbo.PhieuNhap WITH (INDEX = PK_PhieuNhap)
    WHERE MAPN = @MAPN;

    -- [Tối ưu - Cách 1, 3, 4, 5]: Chọn/chiếu trước trên CTPN với WITH (INDEX=PK_CTPN), kết với Vattu & CTDDH sau
    SELECT
        RTRIM(ctpn.MAPN) AS MAPN,
        RTRIM(ctpn.MAVT) AS MAVT,
        vt.TENVT,
        vt.DVT,
        vt.Soluongton,
        ctpn.SOLUONG,
        ctpn.DONGIA,
        (ctpn.SOLUONG * ctpn.DONGIA) AS ThanhTien,
        ISNULL(ctddh.SOLUONG, ctpn.SOLUONG) AS SLDat,
        ISNULL(tongNhap.SLDaNhap, ctpn.SOLUONG) AS SLDaNhap,
        CASE
            WHEN ctpn.SOLUONG > vt.Soluongton THEN ctpn.SOLUONG - vt.Soluongton
            ELSE 1
        END AS SLToiThieuPhieuNay,
        ctpn.SOLUONG + ISNULL(ctddh.SOLUONG - ISNULL(tongNhap.SLDaNhap, 0), 0) AS SLToiDaPhieuNay,
        CASE
            WHEN vt.Soluongton >= ctpn.SOLUONG THEN 1
            ELSE 0
        END AS CoTheXoaDong,
        CASE
            WHEN ISNULL(tongNhap.SLDaNhap, 0) >= ISNULL(ctddh.SOLUONG, ctpn.SOLUONG) THEN N'Đã nhập đủ'
            ELSE N'Nhập một phần'
        END AS TrangThaiDong
    FROM (
        SELECT MAPN, MAVT, SOLUONG, DONGIA
        FROM dbo.CTPN WITH (INDEX = PK_CTPN)
        WHERE MAPN = @MAPN AND (@MAVT IS NULL OR MAVT = @MAVT)
    ) ctpn
    JOIN (
        SELECT MAVT, TENVT, DVT, Soluongton
        FROM dbo.Vattu WITH (INDEX = PK_Vattu)
    ) vt ON ctpn.MAVT = vt.MAVT
    LEFT JOIN (
        SELECT MAVT, SOLUONG
        FROM dbo.CTDDH WITH (INDEX = PK_CTDDH)
        WHERE MasoDDH = @MasoDDH
    ) ctddh ON ctpn.MAVT = ctddh.MAVT
    LEFT JOIN (
        SELECT c2.MAVT, SUM(c2.SOLUONG) AS SLDaNhap
        FROM dbo.PhieuNhap p2 WITH (INDEX = IX_PhieuNhap_MasoDDH)
        JOIN dbo.CTPN c2 WITH (INDEX = PK_CTPN) ON p2.MAPN = c2.MAPN
        WHERE p2.MasoDDH = @MasoDDH
        GROUP BY c2.MAVT
    ) tongNhap ON ctpn.MAVT = tongNhap.MAVT
    ORDER BY ctpn.MAVT ASC;
END;
GO

-- 4. Tính hạn mức số lượng còn được phép nhập của 1 mặt hàng trong đơn đặt hàng
-- Kỹ thuật tối ưu áp dụng:
--   - [Tối ưu - Cách 2 (Khử phép kết)]: Truy vấn riêng `@TenVT` từ bảng `Vattu` và tính riêng
--     `@DaNhap` vào biến cục bộ, khử phép kết giữa `CTDDH` và `Vattu`.
--   - [Tối ưu - Cách 3 & Cách 4]: Đặt `MasoDDH = @MasoDDH` xuất hiện 1 lần ở đầu mệnh đề AND,
--     sau đó mới kiểm tra `(@LoaiTruMAPN IS NULL OR MAPN <> @LoaiTruMAPN)`.
--   - [Tối ưu - Cách 5]: Sử dụng `WITH (INDEX = PK_CTDDH)`, `WITH (INDEX = IX_PhieuNhap_MasoDDH)`.
CREATE OR ALTER PROCEDURE dbo.SP_HanMucNhapVatTu
    @MasoDDH NCHAR(8),
    @MAVT NCHAR(4),
    @LoaiTruMAPN NCHAR(8) = NULL
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @TenVT NVARCHAR(30);
    DECLARE @DaNhap INT = 0;

    -- [Tối ưu - Cách 2 (Khử phép kết)]: Lấy riêng tên vật tư và tổng số đã nhập vào biến
    SELECT @TenVT = TENVT
    FROM dbo.Vattu WITH (INDEX = PK_Vattu)
    WHERE MAVT = @MAVT;

    -- [Tối ưu - Cách 1, 3, 4, 5]: Lọc PhieuNhap theo @MasoDDH trước khi kết với CTPN
    SELECT @DaNhap = ISNULL(SUM(ctpn.SOLUONG), 0)
    FROM (
        SELECT MAPN
        FROM dbo.PhieuNhap WITH (INDEX = IX_PhieuNhap_MasoDDH)
        WHERE MasoDDH = @MasoDDH
          AND (@LoaiTruMAPN IS NULL OR MAPN <> @LoaiTruMAPN)
    ) pn
    JOIN dbo.CTPN ctpn WITH (INDEX = PK_CTPN)
      ON pn.MAPN = ctpn.MAPN AND ctpn.MAVT = @MAVT;

    SELECT
        SOLUONG AS SLDat,
        DONGIA AS DonGiaDat,
        @TenVT AS TENVT,
        @DaNhap AS DaNhap
    FROM dbo.CTDDH WITH (INDEX = PK_CTDDH)
    WHERE MasoDDH = @MasoDDH AND MAVT = @MAVT;
END;
GO

-- 5. Lập đầu phiếu nhập kho mới (Bắt lỗi nghiệp vụ đầy đủ + Giao tác)
CREATE OR ALTER PROCEDURE dbo.SP_ThemPhieuNhap
    @MAPN NCHAR(8),
    @NGAY DATE,
    @MasoDDH NCHAR(8),
    @MANV INT
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @Code NCHAR(8) = UPPER(LTRIM(RTRIM(ISNULL(@MAPN, N''))));
    DECLARE @DDH NCHAR(8) = UPPER(LTRIM(RTRIM(ISNULL(@MasoDDH, N''))));
    DECLARE @NgayDatHang DATE;
    DECLARE @TrangThaiXoa BIT;
    DECLARE @SoMatHang INT = 0, @SoDongConThieu INT = 0;

    -- Bắt lỗi 1: Mã phiếu nhập rỗng hoặc trùng khóa chính
    IF @Code = N''
    BEGIN
        RAISERROR(N'Mã phiếu nhập không được để trống!', 16, 1);
        RETURN;
    END;

    IF EXISTS (SELECT 1 FROM dbo.PhieuNhap WITH (INDEX = PK_PhieuNhap) WHERE MAPN = @Code)
    BEGIN
        RAISERROR(N'Phiếu nhập ''%s'' đã tồn tại!', 16, 1, @Code);
        RETURN;
    END;

    -- Bắt lỗi 2: Đơn đặt hàng phải tồn tại
    IF @DDH = N''
    BEGIN
        RAISERROR(N'Vui lòng chọn Mã số đơn đặt hàng!', 16, 1);
        RETURN;
    END;

    SELECT @NgayDatHang = NGAY
    FROM dbo.DatHang WITH (INDEX = PK_DatHang)
    WHERE MasoDDH = @DDH;

    IF @NgayDatHang IS NULL
    BEGIN
        RAISERROR(N'Đơn đặt hàng ''%s'' không tồn tại!', 16, 1, @DDH);
        RETURN;
    END;

    -- Bắt lỗi 3: Đơn đặt hàng phải có chi tiết và vẫn còn mặt hàng chưa nhập đủ
    SELECT
        @SoMatHang = COUNT(1),
        @SoDongConThieu = SUM(CASE WHEN ISNULL(nhap.SLNhap, 0) < ct.SOLUONG THEN 1 ELSE 0 END)
    FROM dbo.CTDDH ct WITH (INDEX = PK_CTDDH)
    LEFT JOIN (
        SELECT ctpn.MAVT, SUM(ctpn.SOLUONG) AS SLNhap
        FROM dbo.PhieuNhap pn WITH (INDEX = IX_PhieuNhap_MasoDDH)
        JOIN dbo.CTPN ctpn WITH (INDEX = PK_CTPN) ON pn.MAPN = ctpn.MAPN
        WHERE pn.MasoDDH = @DDH
        GROUP BY ctpn.MAVT
    ) nhap ON ct.MAVT = nhap.MAVT
    WHERE ct.MasoDDH = @DDH;

    IF @SoMatHang = 0
    BEGIN
        RAISERROR(N'Đơn đặt hàng ''%s'' chưa có chi tiết đặt hàng nào để lập phiếu nhập!', 16, 1, @DDH);
        RETURN;
    END;

    IF @SoDongConThieu = 0
    BEGIN
        RAISERROR(N'Đơn đặt hàng ''%s'' đã được nhập đủ toàn bộ mặt hàng, không thể lập thêm phiếu nhập!', 16, 1, @DDH);
        RETURN;
    END;

    -- Bắt lỗi 4: Ngày nhập kho phải hợp lệ (NgayDatHang <= NGAY <= hôm nay)
    IF @NGAY IS NULL OR @NGAY > CAST(GETDATE() AS DATE)
    BEGIN
        RAISERROR(N'Ngày nhập kho không hợp lệ hoặc lớn hơn ngày hiện tại!', 16, 1);
        RETURN;
    END;

    IF @NGAY < @NgayDatHang
    BEGIN
        DECLARE @StrNgayPN NVARCHAR(10) = CONVERT(NVARCHAR(10), @NGAY, 23);
        DECLARE @StrNgayDH NVARCHAR(10) = CONVERT(NVARCHAR(10), @NgayDatHang, 23);
        RAISERROR(N'Ngày nhập kho (%s) không được nhỏ hơn ngày đặt hàng (%s) của đơn ''%s''!', 16, 1, @StrNgayPN, @StrNgayDH, @DDH);
        RETURN;
    END;

    -- Bắt lỗi 5: Nhân viên lập phiếu phải tồn tại và đang làm việc
    SELECT @TrangThaiXoa = TrangThaiXoa
    FROM dbo.Nhanvien WITH (INDEX = PK_Nhanvien)
    WHERE MANV = @MANV;

    IF @TrangThaiXoa IS NULL
    BEGIN
        RAISERROR(N'Không tìm thấy nhân viên lập phiếu nhập!', 16, 1);
        RETURN;
    END;

    IF @TrangThaiXoa = 1
    BEGIN
        RAISERROR(N'Nhân viên đã nghỉ việc, không được phép lập phiếu nhập kho mới!', 16, 1);
        RETURN;
    END;

    BEGIN TRY
        BEGIN TRANSACTION;

        INSERT INTO dbo.PhieuNhap (MAPN, NGAY, MasoDDH, MANV)
        VALUES (@Code, @NGAY, @DDH, @MANV);

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END;
GO

-- 6. Cập nhật ngày nhập kho của đầu phiếu nhập (Bắt lỗi NgayDatHang <= NGAY <= hôm nay)
CREATE OR ALTER PROCEDURE dbo.SP_SuaPhieuNhap
    @MAPN NCHAR(8),
    @NGAY DATE
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @Code NCHAR(8) = UPPER(LTRIM(RTRIM(ISNULL(@MAPN, N''))));
    DECLARE @DDH NCHAR(8);
    DECLARE @NgayDatHang DATE;

    -- Bắt lỗi 1: Phiếu nhập phải tồn tại
    SELECT @DDH = MasoDDH
    FROM dbo.PhieuNhap WITH (INDEX = PK_PhieuNhap)
    WHERE MAPN = @Code;

    IF @DDH IS NULL
    BEGIN
        RAISERROR(N'Phiếu nhập ''%s'' không tồn tại!', 16, 1, @Code);
        RETURN;
    END;

    -- Bắt lỗi 2: Ngày nhập không được lớn hơn ngày hiện tại
    IF @NGAY IS NULL OR @NGAY > CAST(GETDATE() AS DATE)
    BEGIN
        RAISERROR(N'Ngày nhập kho không hợp lệ hoặc lớn hơn ngày hiện tại!', 16, 1);
        RETURN;
    END;

    -- Bắt lỗi 3: Ngày nhập không được nhỏ hơn ngày lập đơn đặt hàng
    SELECT @NgayDatHang = NGAY
    FROM dbo.DatHang WITH (INDEX = PK_DatHang)
    WHERE MasoDDH = @DDH;

    IF @NGAY < @NgayDatHang
    BEGIN
        DECLARE @StrNgayPN NVARCHAR(10) = CONVERT(NVARCHAR(10), @NGAY, 23);
        DECLARE @StrNgayDH NVARCHAR(10) = CONVERT(NVARCHAR(10), @NgayDatHang, 23);
        RAISERROR(N'Ngày nhập kho (%s) không được nhỏ hơn ngày đặt hàng (%s) của đơn ''%s''!', 16, 1, @StrNgayPN, @StrNgayDH, @DDH);
        RETURN;
    END;

    BEGIN TRY
        BEGIN TRANSACTION;

        UPDATE dbo.PhieuNhap
        SET NGAY = @NGAY
        WHERE MAPN = @Code;

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END;
GO

-- 7. Xóa phiếu nhập kho (Chỉ cho xóa phiếu rỗng chưa có CTPN; nếu có chi tiết phải xóa từng dòng trước)
CREATE OR ALTER PROCEDURE dbo.SP_XoaPhieuNhap
    @MAPN NCHAR(8)
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @Code NCHAR(8) = UPPER(LTRIM(RTRIM(ISNULL(@MAPN, N''))));
    DECLARE @SoMatHang INT = 0;

    -- Bắt lỗi 1: Phiếu nhập phải tồn tại
    IF NOT EXISTS (SELECT 1 FROM dbo.PhieuNhap WITH (INDEX = PK_PhieuNhap) WHERE MAPN = @Code)
    BEGIN
        RAISERROR(N'Phiếu nhập ''%s'' không tồn tại!', 16, 1, @Code);
        RETURN;
    END;

    -- Bắt lỗi 2: Chỉ cho phép xóa phiếu nhập rỗng (phải xóa hết chi tiết CTPN trước)
    SELECT @SoMatHang = COUNT(1)
    FROM dbo.CTPN WITH (INDEX = PK_CTPN)
    WHERE MAPN = @Code;

    IF @SoMatHang > 0
    BEGIN
        DECLARE @CodeStrPN NVARCHAR(8) = RTRIM(@Code);
        RAISERROR(
            N'Không thể xóa phiếu nhập ''%s'' vì đang có %d mặt hàng chi tiết! Vui lòng xóa hết các dòng chi tiết trong phiếu trước khi xóa đầu phiếu.',
            16, 1, @CodeStrPN, @SoMatHang
        );
        RETURN;
    END;

    BEGIN TRY
        BEGIN TRANSACTION;

        DELETE FROM dbo.PhieuNhap WHERE MAPN = @Code;

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END;
GO

-- 8. Thêm mặt hàng vào chi tiết phiếu nhập CTPN (Bắt lỗi hạn mức ĐĐH + Giao tác + Trigger cộng tồn kho)
CREATE OR ALTER PROCEDURE dbo.SP_ThemCTPN
    @MAPN NCHAR(8),
    @MAVT NCHAR(4),
    @SOLUONG INT,
    @DONGIA FLOAT
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @Code NCHAR(8) = UPPER(LTRIM(RTRIM(ISNULL(@MAPN, N''))));
    DECLARE @VT NCHAR(4) = UPPER(LTRIM(RTRIM(ISNULL(@MAVT, N''))));
    DECLARE @DDH NCHAR(8);
    DECLARE @SLDat INT, @DaNhap INT = 0, @ConLai INT;
    DECLARE @TenVT NVARCHAR(30);

    -- Bắt lỗi 1: Phiếu nhập phải tồn tại
    SELECT @DDH = MasoDDH
    FROM dbo.PhieuNhap WITH (INDEX = PK_PhieuNhap)
    WHERE MAPN = @Code;

    IF @DDH IS NULL
    BEGIN
        RAISERROR(N'Phiếu nhập ''%s'' không tồn tại!', 16, 1, @Code);
        RETURN;
    END;

    -- Bắt lỗi 2: Số lượng > 0 và Đơn giá > 0
    IF @SOLUONG IS NULL OR @SOLUONG <= 0
    BEGIN
        RAISERROR(N'Số lượng nhập phải lớn hơn 0!', 16, 1);
        RETURN;
    END;

    IF @DONGIA IS NULL OR @DONGIA <= 0
    BEGIN
        RAISERROR(N'Đơn giá nhập phải lớn hơn 0!', 16, 1);
        RETURN;
    END;

    -- Bắt lỗi 3: Vật tư phải nằm trong chi tiết đơn đặt hàng tương ứng
    SELECT @SLDat = SOLUONG
    FROM dbo.CTDDH WITH (INDEX = PK_CTDDH)
    WHERE MasoDDH = @DDH AND MAVT = @VT;

    IF @SLDat IS NULL
    BEGIN
        RAISERROR(N'Vật tư ''%s'' không tồn tại trong Đơn đặt hàng ''%s''!', 16, 1, @VT, @DDH);
        RETURN;
    END;

    -- Bắt lỗi 4: Không thêm trùng vật tư trong cùng 1 phiếu nhập
    IF EXISTS (SELECT 1 FROM dbo.CTPN WITH (INDEX = PK_CTPN) WHERE MAPN = @Code AND MAVT = @VT)
    BEGIN
        RAISERROR(N'Vật tư ''%s'' đã tồn tại trong phiếu nhập ''%s''!', 16, 1, @VT, @Code);
        RETURN;
    END;

    -- Bắt lỗi 5: Tổng số lượng nhập qua tất cả phiếu nhập không được vượt số lượng đã đặt
    SELECT @TenVT = TENVT FROM dbo.Vattu WITH (INDEX = PK_Vattu) WHERE MAVT = @VT;

    SELECT @DaNhap = ISNULL(SUM(ctpn.SOLUONG), 0)
    FROM (
        SELECT MAPN FROM dbo.PhieuNhap WITH (INDEX = IX_PhieuNhap_MasoDDH)
        WHERE MasoDDH = @DDH
    ) pn
    JOIN dbo.CTPN ctpn WITH (INDEX = PK_CTPN)
      ON pn.MAPN = ctpn.MAPN AND ctpn.MAVT = @VT;

    SET @ConLai = @SLDat - @DaNhap;

    IF @SOLUONG > @ConLai
    BEGIN
        RAISERROR(
            N'Vật tư [%s - %s] đặt [%d], đã nhập [%d], chỉ còn được nhập tối đa [%d]!',
            16, 1, @VT, @TenVT, @SLDat, @DaNhap, @ConLai
        );
        RETURN;
    END;

    BEGIN TRY
        BEGIN TRANSACTION;

        INSERT INTO dbo.CTPN (MAPN, MAVT, SOLUONG, DONGIA)
        VALUES (@Code, @VT, @SOLUONG, @DONGIA);

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END;
GO

-- 9. Cập nhật dòng chi tiết phiếu nhập CTPN (Bắt lỗi hạn mức đặt + không âm kho + Giao tác)
CREATE OR ALTER PROCEDURE dbo.SP_SuaCTPN
    @MAPN NCHAR(8),
    @MAVT NCHAR(4),
    @SOLUONG INT,
    @DONGIA FLOAT
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @Code NCHAR(8) = UPPER(LTRIM(RTRIM(ISNULL(@MAPN, N''))));
    DECLARE @VT NCHAR(4) = UPPER(LTRIM(RTRIM(ISNULL(@MAVT, N''))));
    DECLARE @DDH NCHAR(8);
    DECLARE @OldSL INT, @SLDat INT, @DaNhapKhac INT = 0, @ConLai INT;
    DECLARE @TonHienTai INT, @TenVT NVARCHAR(30);

    -- Bắt lỗi 1: Dòng chi tiết phiếu nhập phải tồn tại
    SELECT @OldSL = SOLUONG
    FROM dbo.CTPN WITH (INDEX = PK_CTPN)
    WHERE MAPN = @Code AND MAVT = @VT;

    IF @OldSL IS NULL
    BEGIN
        RAISERROR(N'Không tìm thấy vật tư ''%s'' trong phiếu nhập ''%s''!', 16, 1, @VT, @Code);
        RETURN;
    END;

    -- Bắt lỗi 2: Số lượng > 0 và Đơn giá > 0
    IF @SOLUONG IS NULL OR @SOLUONG <= 0
    BEGIN
        RAISERROR(N'Số lượng nhập phải lớn hơn 0!', 16, 1);
        RETURN;
    END;

    IF @DONGIA IS NULL OR @DONGIA <= 0
    BEGIN
        RAISERROR(N'Đơn giá nhập phải lớn hơn 0!', 16, 1);
        RETURN;
    END;

    SELECT @DDH = MasoDDH FROM dbo.PhieuNhap WITH (INDEX = PK_PhieuNhap) WHERE MAPN = @Code;
    SELECT @TenVT = TENVT, @TonHienTai = Soluongton FROM dbo.Vattu WITH (INDEX = PK_Vattu) WHERE MAVT = @VT;
    SELECT @SLDat = SOLUONG FROM dbo.CTDDH WITH (INDEX = PK_CTDDH) WHERE MasoDDH = @DDH AND MAVT = @VT;

    -- Bắt lỗi 3: Số lượng nhập mới không được vượt hạn mức còn lại của đơn đặt hàng
    SELECT @DaNhapKhac = ISNULL(SUM(ctpn.SOLUONG), 0)
    FROM (
        SELECT MAPN FROM dbo.PhieuNhap WITH (INDEX = IX_PhieuNhap_MasoDDH)
        WHERE MasoDDH = @DDH AND MAPN <> @Code
    ) pn
    JOIN dbo.CTPN ctpn WITH (INDEX = PK_CTPN)
      ON pn.MAPN = ctpn.MAPN AND ctpn.MAVT = @VT;

    SET @ConLai = @SLDat - @DaNhapKhac;

    IF @SOLUONG > @ConLai
    BEGIN
        RAISERROR(
            N'Vật tư [%s - %s] đặt [%d], các phiếu khác đã nhập [%d], chỉ còn được nhập tối đa [%d]!',
            16, 1, @VT, @TenVT, @SLDat, @DaNhapKhac, @ConLai
        );
        RETURN;
    END;

    -- Bắt lỗi 4: Nếu giảm số lượng nhập, tồn kho hiện tại phải đủ để trừ phần giảm
    IF @SOLUONG < @OldSL
    BEGIN
        DECLARE @GiamDi INT = @OldSL - @SOLUONG;
        IF @TonHienTai < @GiamDi
        BEGIN
            DECLARE @MinAllow INT = @OldSL - @TonHienTai;
            RAISERROR(
                N'Không thể giảm số lượng nhập của ''%s'' xuống %d vì hàng đã xuất kho (Tồn hiện tại: %d, SL nhập tối thiểu phải >= %d)!',
                16, 1, @TenVT, @SOLUONG, @TonHienTai, @MinAllow
            );
            RETURN;
        END;
    END;

    BEGIN TRY
        BEGIN TRANSACTION;

        UPDATE dbo.CTPN
        SET SOLUONG = @SOLUONG,
            DONGIA = @DONGIA
        WHERE MAPN = @Code AND MAVT = @VT;

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END;
GO

-- 10. Xóa 1 dòng chi tiết phiếu nhập CTPN (Bắt lỗi không âm kho + Giao tác + Trigger trừ tồn kho)
CREATE OR ALTER PROCEDURE dbo.SP_XoaCTPN
    @MAPN NCHAR(8),
    @MAVT NCHAR(4)
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @Code NCHAR(8) = UPPER(LTRIM(RTRIM(ISNULL(@MAPN, N''))));
    DECLARE @VT NCHAR(4) = UPPER(LTRIM(RTRIM(ISNULL(@MAVT, N''))));
    DECLARE @OldSL INT, @TonHienTai INT;
    DECLARE @TenVT NVARCHAR(30);

    -- Bắt lỗi 1: Dòng chi tiết phiếu nhập phải tồn tại
    SELECT @OldSL = SOLUONG
    FROM dbo.CTPN WITH (INDEX = PK_CTPN)
    WHERE MAPN = @Code AND MAVT = @VT;

    IF @OldSL IS NULL
    BEGIN
        RAISERROR(N'Không tìm thấy mặt hàng ''%s'' trong phiếu nhập ''%s''!', 16, 1, @VT, @Code);
        RETURN;
    END;

    -- Bắt lỗi 2: Tồn kho hiện tại phải >= số lượng cần trừ lại
    SELECT @TenVT = TENVT, @TonHienTai = Soluongton
    FROM dbo.Vattu WITH (INDEX = PK_Vattu)
    WHERE MAVT = @VT;

    IF @TonHienTai < @OldSL
    BEGIN
        RAISERROR(
            N'Không thể xóa dòng ''%s'' khỏi phiếu nhập ''%s'' vì hàng đã xuất kho (Tồn hiện tại: %d, cần trừ lại: %d)!',
            16, 1, @TenVT, @Code, @TonHienTai, @OldSL
        );
        RETURN;
    END;

    BEGIN TRY
        BEGIN TRANSACTION;

        DELETE FROM dbo.CTPN
        WHERE MAPN = @Code AND MAVT = @VT;

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END;
GO

-- 11. Sao chép tự động toàn bộ hàng còn thiếu từ ĐĐH vào phiếu nhập (Set-based + Multi-row Trigger + 1 Giao tác)
CREATE OR ALTER PROCEDURE dbo.SP_NhapToanBoTuDDH
    @MAPN NCHAR(8)
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @Code NCHAR(8) = UPPER(LTRIM(RTRIM(ISNULL(@MAPN, N''))));
    DECLARE @DDH NCHAR(8);

    -- Bắt lỗi 1: Phiếu nhập phải tồn tại
    SELECT @DDH = MasoDDH
    FROM dbo.PhieuNhap WITH (INDEX = PK_PhieuNhap)
    WHERE MAPN = @Code;

    IF @DDH IS NULL
    BEGIN
        RAISERROR(N'Phiếu nhập ''%s'' không tồn tại!', 16, 1, @Code);
        RETURN;
    END;

    -- Gom toàn bộ các mặt hàng còn thiếu (SLConLai > 0) của đơn đặt hàng vào biến bảng
    DECLARE @HangConThieu TABLE (
        MAVT NCHAR(4) PRIMARY KEY,
        SLConLai INT NOT NULL,
        DonGiaDat FLOAT NOT NULL
    );

    INSERT INTO @HangConThieu (MAVT, SLConLai, DonGiaDat)
    SELECT
        ct.MAVT,
        ct.SOLUONG - ISNULL(nhap.SLDaNhap, 0) AS SLConLai,
        ct.DONGIA
    FROM (
        SELECT MAVT, SOLUONG, DONGIA
        FROM dbo.CTDDH WITH (INDEX = PK_CTDDH)
        WHERE MasoDDH = @DDH
    ) ct
    LEFT JOIN (
        SELECT ctpn.MAVT, SUM(ctpn.SOLUONG) AS SLDaNhap
        FROM (
            SELECT MAPN FROM dbo.PhieuNhap WITH (INDEX = IX_PhieuNhap_MasoDDH)
            WHERE MasoDDH = @DDH
        ) pn
        JOIN dbo.CTPN ctpn WITH (INDEX = PK_CTPN) ON pn.MAPN = ctpn.MAPN
        GROUP BY ctpn.MAVT
    ) nhap ON ct.MAVT = nhap.MAVT
    WHERE ct.SOLUONG - ISNULL(nhap.SLDaNhap, 0) > 0;

    -- Bắt lỗi 2: Đơn đặt hàng phải còn ít nhất 1 mặt hàng chưa nhập đủ
    IF NOT EXISTS (SELECT 1 FROM @HangConThieu)
    BEGIN
        RAISERROR(N'Đơn đặt hàng ''%s'' đã được nhập đủ toàn bộ mặt hàng, không còn hàng thiếu để sao chép!', 16, 1, @DDH);
        RETURN;
    END;

    BEGIN TRY
        BEGIN TRANSACTION;

        -- Bước 1: Cộng dồn phần còn thiếu cho các mặt hàng đã có sẵn trong phiếu nhập này
        UPDATE ctpn
        SET ctpn.SOLUONG = ctpn.SOLUONG + h.SLConLai
        FROM dbo.CTPN ctpn
        JOIN @HangConThieu h ON ctpn.MAVT = h.MAVT
        WHERE ctpn.MAPN = @Code;

        -- Bước 2: Chèn hàng loạt các mặt hàng chưa có trong phiếu nhập (kích hoạt Multi-row Trigger cộng tồn)
        INSERT INTO dbo.CTPN (MAPN, MAVT, SOLUONG, DONGIA)
        SELECT @Code, h.MAVT, h.SLConLai, h.DonGiaDat
        FROM @HangConThieu h
        WHERE NOT EXISTS (
            SELECT 1 FROM dbo.CTPN ctpn WITH (INDEX = PK_CTPN)
            WHERE ctpn.MAPN = @Code AND ctpn.MAVT = h.MAVT
        );

        COMMIT TRANSACTION;

        SELECT
            COUNT(1) AS SoMatHang,
            ISNULL(SUM(SLConLai), 0) AS TongSoLuong
        FROM @HangConThieu;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END;
GO

-- =============================================================================
-- PHẦN C: PHIẾU XUẤT KHO & CHI TIẾT PHIẾU XUẤT (PhieuXuat - CTPX)
-- =============================================================================

-- 1. Lấy danh sách phiếu xuất kho (hỗ trợ tìm kiếm theo MAPX hoặc HOTENKH)
-- Kỹ thuật tối ưu áp dụng:
--   - [Tối ưu - Cách 1 (Chọn/chiếu trước, kết sau)]: Chọn (lọc theo `@Kw`) trên bảng `PhieuXuat`
--     trước rồi mới kết `JOIN` với bảng `Nhanvien`.
--   - [Tối ưu - Cách 3 & Cách 4]: Đặt `@Kw = N''` (xác suất đúng cao nhất) ở đầu mệnh đề OR.
--   - [Tối ưu - Cách 5]: Sử dụng `WITH (INDEX = PK_CTPX)` khi đếm và tính tổng trị giá.
CREATE OR ALTER PROCEDURE dbo.SP_DanhSachPhieuXuat
    @TuKhoa NVARCHAR(100) = N''
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @Kw NVARCHAR(100) = LTRIM(RTRIM(ISNULL(@TuKhoa, N'')));
    DECLARE @Pattern NVARCHAR(102) = N'%' + @Kw + N'%';

    SELECT
        RTRIM(px.MAPX) AS MAPX,
        px.NGAY,
        px.HOTENKH,
        px.MANV,
        nv.HoTenNV,
        (SELECT COUNT(1) FROM dbo.CTPX ctpx WITH (INDEX = PK_CTPX) WHERE ctpx.MAPX = px.MAPX) AS SoMatHang,
        ISNULL((
            SELECT SUM(ctpx.SOLUONG * ctpx.DONGIA)
            FROM dbo.CTPX ctpx WITH (INDEX = PK_CTPX)
            WHERE ctpx.MAPX = px.MAPX
        ), 0) AS TongTriGia
    FROM (
        SELECT MAPX, NGAY, HOTENKH, MANV
        FROM dbo.PhieuXuat WITH (INDEX = PK_PhieuXuat)
        WHERE @Kw = N'' OR (MAPX LIKE @Pattern OR HOTENKH LIKE @Pattern)
    ) px
    JOIN (
        SELECT MANV, HO + N' ' + TEN AS HoTenNV
        FROM dbo.Nhanvien WITH (INDEX = PK_Nhanvien)
    ) nv ON px.MANV = nv.MANV
    ORDER BY px.NGAY DESC, px.MAPX DESC;
END;
GO

-- 2. Lấy thông tin đầu phiếu xuất kho theo MAPX
-- Kỹ thuật tối ưu áp dụng:
--   - [Tối ưu - Cách 2 (Khử phép kết)]: Truy vấn riêng họ tên nhân viên vào biến `@HoTenNV`,
--     khử phép kết giữa `PhieuXuat` và `Nhanvien`.
--   - [Tối ưu - Cách 5]: Sử dụng `WITH (INDEX = PK_PhieuXuat)` và `WITH (INDEX = PK_Nhanvien)`.
CREATE OR ALTER PROCEDURE dbo.SP_ChiTietPhieuXuat
    @MAPX NCHAR(8)
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @MaNV INT;
    DECLARE @HoTenNV NVARCHAR(60);
    DECLARE @SoMatHang INT = 0;

    SELECT @MaNV = MANV
    FROM dbo.PhieuXuat WITH (INDEX = PK_PhieuXuat)
    WHERE MAPX = @MAPX;

    IF @MaNV IS NULL RETURN;

    -- [Tối ưu - Cách 2 (Khử phép kết)]: Truy vấn riêng tên nhân viên vào biến @HoTenNV
    SELECT @HoTenNV = HO + N' ' + TEN
    FROM dbo.Nhanvien WITH (INDEX = PK_Nhanvien)
    WHERE MANV = @MaNV;

    SELECT @SoMatHang = COUNT(1)
    FROM dbo.CTPX WITH (INDEX = PK_CTPX)
    WHERE MAPX = @MAPX;

    SELECT
        RTRIM(MAPX) AS MAPX,
        NGAY,
        HOTENKH,
        MANV,
        @HoTenNV AS HoTenNV,
        @SoMatHang AS SoMatHang,
        CASE WHEN @SoMatHang = 0 THEN 1 ELSE 0 END AS CoTheXoaPhieu
    FROM dbo.PhieuXuat WITH (INDEX = PK_PhieuXuat)
    WHERE MAPX = @MAPX;
END;
GO

-- 3. Lấy danh sách chi tiết phiếu xuất (hoặc 1 dòng cụ thể nếu truyền @MAVT)
-- Kỹ thuật tối ưu áp dụng:
--   - [Tối ưu - Cách 1 (Chọn/chiếu trước, kết sau)]: Chọn trước các dòng `CTPX` của phiếu `@MAPX`
--     rồi mới kết với bảng `Vattu`.
--   - [Tối ưu - Cách 3 & Cách 4]: Đặt `MAPX = @MAPX` ở đầu mệnh đề AND trước `(@MAVT IS NULL OR MAVT = @MAVT)`.
--   - [Tối ưu - Cách 5]: Sử dụng `WITH (INDEX = PK_CTPX)` và `WITH (INDEX = PK_Vattu)`.
CREATE OR ALTER PROCEDURE dbo.SP_DSChiTietPX
    @MAPX NCHAR(8),
    @MAVT NCHAR(4) = NULL
AS
BEGIN
    SET NOCOUNT ON;

    SELECT
        RTRIM(ctpx.MAPX) AS MAPX,
        RTRIM(ctpx.MAVT) AS MAVT,
        vt.TENVT,
        vt.DVT,
        vt.Soluongton,
        ctpx.SOLUONG,
        (ctpx.SOLUONG + vt.Soluongton) AS SLToiDaPhieuNay,
        ctpx.DONGIA,
        (ctpx.SOLUONG * ctpx.DONGIA) AS ThanhTien
    FROM (
        SELECT MAPX, MAVT, SOLUONG, DONGIA
        FROM dbo.CTPX WITH (INDEX = PK_CTPX)
        WHERE MAPX = @MAPX AND (@MAVT IS NULL OR MAVT = @MAVT)
    ) ctpx
    JOIN (
        SELECT MAVT, TENVT, DVT, Soluongton
        FROM dbo.Vattu WITH (INDEX = PK_Vattu)
    ) vt ON ctpx.MAVT = vt.MAVT
    ORDER BY ctpx.MAVT ASC;
END;
GO

-- 4. Lập đầu phiếu xuất kho mới (Bắt lỗi nghiệp vụ đầy đủ + Giao tác)
CREATE OR ALTER PROCEDURE dbo.SP_ThemPhieuXuat
    @MAPX NCHAR(8),
    @NGAY DATE,
    @HOTENKH NVARCHAR(100),
    @MANV INT
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @Code NCHAR(8) = UPPER(LTRIM(RTRIM(ISNULL(@MAPX, N''))));
    DECLARE @KHClean NVARCHAR(100) = LTRIM(RTRIM(ISNULL(@HOTENKH, N'')));
    DECLARE @TrangThaiXoa BIT;

    -- Bắt lỗi 1: Mã phiếu xuất rỗng hoặc trùng khóa chính
    IF @Code = N''
    BEGIN
        RAISERROR(N'Mã phiếu xuất không được để trống!', 16, 1);
        RETURN;
    END;

    IF EXISTS (SELECT 1 FROM dbo.PhieuXuat WITH (INDEX = PK_PhieuXuat) WHERE MAPX = @Code)
    BEGIN
        RAISERROR(N'Phiếu xuất ''%s'' đã tồn tại!', 16, 1, @Code);
        RETURN;
    END;

    -- Bắt lỗi 2: Họ tên khách hàng / đơn vị nhận hợp lệ (không rỗng, >= 2 ký tự, phải có chữ cái, không chứa ký tự lạ)
    IF @KHClean = N''
    BEGIN
        RAISERROR(N'Họ tên khách hàng / đơn vị nhận không được để trống!', 16, 1);
        RETURN;
    END;

    IF LEN(@KHClean) < 2
    BEGIN
        RAISERROR(N'Họ tên khách hàng / đơn vị nhận phải có ít nhất 2 ký tự!', 16, 1);
        RETURN;
    END;

    IF @KHClean COLLATE Vietnamese_CI_AI NOT LIKE N'%[a-z]%'
    BEGIN
        RAISERROR(N'Họ tên khách hàng / đơn vị nhận phải chứa ít nhất một chữ cái (không được chỉ nhập số hoặc ký tự đặc biệt)!', 16, 1);
        RETURN;
    END;

    IF @KHClean COLLATE Vietnamese_CI_AI LIKE N'%[^a-z0-9 .,()&/-]%'
    BEGIN
        RAISERROR(N'Họ tên khách hàng / đơn vị nhận chứa ký tự không hợp lệ!', 16, 1);
        RETURN;
    END;

    -- Bắt lỗi 3: Ngày xuất kho không được lớn hơn ngày hiện tại
    IF @NGAY IS NULL OR @NGAY > CAST(GETDATE() AS DATE)
    BEGIN
        RAISERROR(N'Ngày xuất kho không hợp lệ hoặc lớn hơn ngày hiện tại!', 16, 1);
        RETURN;
    END;

    -- Bắt lỗi 4: Nhân viên lập phiếu phải tồn tại và đang làm việc (TrangThaiXoa = 0)
    SELECT @TrangThaiXoa = TrangThaiXoa
    FROM dbo.Nhanvien WITH (INDEX = PK_Nhanvien)
    WHERE MANV = @MANV;

    IF @TrangThaiXoa IS NULL
    BEGIN
        RAISERROR(N'Không tìm thấy nhân viên lập phiếu xuất!', 16, 1);
        RETURN;
    END;

    IF @TrangThaiXoa = 1
    BEGIN
        RAISERROR(N'Nhân viên đã nghỉ việc, không được phép lập phiếu xuất kho mới!', 16, 1);
        RETURN;
    END;

    BEGIN TRY
        BEGIN TRANSACTION;

        INSERT INTO dbo.PhieuXuat (MAPX, NGAY, HOTENKH, MANV)
        VALUES (@Code, @NGAY, @KHClean, @MANV);

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END;
GO

-- 5. Cập nhật thông tin đầu phiếu xuất kho (Bắt lỗi tồn tại, HOTENKH, ngày xuất <= hôm nay)
CREATE OR ALTER PROCEDURE dbo.SP_SuaPhieuXuat
    @MAPX NCHAR(8),
    @NGAY DATE,
    @HOTENKH NVARCHAR(100)
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @Code NCHAR(8) = UPPER(LTRIM(RTRIM(ISNULL(@MAPX, N''))));
    DECLARE @KHClean NVARCHAR(100) = LTRIM(RTRIM(ISNULL(@HOTENKH, N'')));

    -- Bắt lỗi 1: Phiếu xuất phải tồn tại
    IF NOT EXISTS (SELECT 1 FROM dbo.PhieuXuat WITH (INDEX = PK_PhieuXuat) WHERE MAPX = @Code)
    BEGIN
        RAISERROR(N'Phiếu xuất ''%s'' không tồn tại!', 16, 1, @Code);
        RETURN;
    END;

    -- Bắt lỗi 2: Họ tên khách hàng / đơn vị nhận hợp lệ (không rỗng, >= 2 ký tự, phải có chữ cái, không chứa ký tự lạ)
    IF @KHClean = N''
    BEGIN
        RAISERROR(N'Họ tên khách hàng / đơn vị nhận không được để trống!', 16, 1);
        RETURN;
    END;

    IF LEN(@KHClean) < 2
    BEGIN
        RAISERROR(N'Họ tên khách hàng / đơn vị nhận phải có ít nhất 2 ký tự!', 16, 1);
        RETURN;
    END;

    IF @KHClean COLLATE Vietnamese_CI_AI NOT LIKE N'%[a-z]%'
    BEGIN
        RAISERROR(N'Họ tên khách hàng / đơn vị nhận phải chứa ít nhất một chữ cái (không được chỉ nhập số hoặc ký tự đặc biệt)!', 16, 1);
        RETURN;
    END;

    IF @KHClean COLLATE Vietnamese_CI_AI LIKE N'%[^a-z0-9 .,()&/-]%'
    BEGIN
        RAISERROR(N'Họ tên khách hàng / đơn vị nhận chứa ký tự không hợp lệ!', 16, 1);
        RETURN;
    END;

    -- Bắt lỗi 3: Ngày xuất kho không được lớn hơn ngày hiện tại
    IF @NGAY IS NULL OR @NGAY > CAST(GETDATE() AS DATE)
    BEGIN
        RAISERROR(N'Ngày xuất kho không hợp lệ hoặc lớn hơn ngày hiện tại!', 16, 1);
        RETURN;
    END;

    BEGIN TRY
        BEGIN TRANSACTION;

        UPDATE dbo.PhieuXuat
        SET NGAY = @NGAY,
            HOTENKH = @KHClean
        WHERE MAPX = @Code;

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END;
GO

-- 6. Xóa phiếu xuất kho (Chỉ cho xóa phiếu rỗng chưa có CTPX; nếu có chi tiết phải xóa từng dòng trước)
CREATE OR ALTER PROCEDURE dbo.SP_XoaPhieuXuat
    @MAPX NCHAR(8)
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @Code NCHAR(8) = UPPER(LTRIM(RTRIM(ISNULL(@MAPX, N''))));
    DECLARE @SoMatHang INT = 0;

    -- Bắt lỗi 1: Phiếu xuất phải tồn tại
    IF NOT EXISTS (SELECT 1 FROM dbo.PhieuXuat WITH (INDEX = PK_PhieuXuat) WHERE MAPX = @Code)
    BEGIN
        RAISERROR(N'Phiếu xuất ''%s'' không tồn tại!', 16, 1, @Code);
        RETURN;
    END;

    -- Bắt lỗi 2: Chỉ cho phép xóa phiếu xuất rỗng (phải xóa hết chi tiết CTPX trước)
    SELECT @SoMatHang = COUNT(1)
    FROM dbo.CTPX WITH (INDEX = PK_CTPX)
    WHERE MAPX = @Code;

    IF @SoMatHang > 0
    BEGIN
        DECLARE @CodeStrPX NVARCHAR(8) = RTRIM(@Code);
        RAISERROR(
            N'Không thể xóa phiếu xuất ''%s'' vì đang có %d mặt hàng chi tiết! Vui lòng xóa hết các dòng chi tiết trong phiếu trước khi xóa đầu phiếu.',
            16, 1, @CodeStrPX, @SoMatHang
        );
        RETURN;
    END;

    BEGIN TRY
        BEGIN TRANSACTION;

        DELETE FROM dbo.PhieuXuat WHERE MAPX = @Code;

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END;
GO

-- 7. Thêm mặt hàng vào chi tiết phiếu xuất CTPX (Bắt lỗi đủ tồn kho + Giao tác + Trigger trừ tồn kho)
CREATE OR ALTER PROCEDURE dbo.SP_ThemCTPX
    @MAPX NCHAR(8),
    @MAVT NCHAR(4),
    @SOLUONG INT,
    @DONGIA FLOAT
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @Code NCHAR(8) = UPPER(LTRIM(RTRIM(ISNULL(@MAPX, N''))));
    DECLARE @VT NCHAR(4) = UPPER(LTRIM(RTRIM(ISNULL(@MAVT, N''))));
    DECLARE @TenVT NVARCHAR(30), @TonHienTai INT;

    -- Bắt lỗi 1: Phiếu xuất phải tồn tại
    IF NOT EXISTS (SELECT 1 FROM dbo.PhieuXuat WITH (INDEX = PK_PhieuXuat) WHERE MAPX = @Code)
    BEGIN
        RAISERROR(N'Phiếu xuất ''%s'' không tồn tại!', 16, 1, @Code);
        RETURN;
    END;

    -- Bắt lỗi 2: Số lượng > 0 và Đơn giá > 0
    IF @SOLUONG IS NULL OR @SOLUONG <= 0
    BEGIN
        RAISERROR(N'Số lượng xuất phải lớn hơn 0!', 16, 1);
        RETURN;
    END;

    IF @DONGIA IS NULL OR @DONGIA <= 0
    BEGIN
        RAISERROR(N'Đơn giá xuất phải lớn hơn 0!', 16, 1);
        RETURN;
    END;

    -- Bắt lỗi 3: Vật tư phải tồn tại trong danh mục
    SELECT @TenVT = TENVT, @TonHienTai = Soluongton
    FROM dbo.Vattu WITH (INDEX = PK_Vattu)
    WHERE MAVT = @VT;

    IF @TonHienTai IS NULL
    BEGIN
        RAISERROR(N'Vật tư ''%s'' không tồn tại trong danh mục!', 16, 1, @VT);
        RETURN;
    END;

    -- Bắt lỗi 4: Không thêm trùng vật tư trong cùng 1 phiếu xuất
    IF EXISTS (SELECT 1 FROM dbo.CTPX WITH (INDEX = PK_CTPX) WHERE MAPX = @Code AND MAVT = @VT)
    BEGIN
        RAISERROR(N'Vật tư ''%s'' đã có trong phiếu xuất ''%s''!', 16, 1, @VT, @Code);
        RETURN;
    END;

    -- Bắt lỗi 5: Kiểm tra đủ tồn kho để xuất (SOLUONG <= Soluongton)
    IF @TonHienTai = 0 OR @SOLUONG > @TonHienTai
    BEGIN
        RAISERROR(
            N'Số lượng tồn kho không đủ để xuất (Vật tư %s - %s hiện tồn: %d, yêu cầu xuất: %d)!',
            16, 1, @VT, @TenVT, @TonHienTai, @SOLUONG
        );
        RETURN;
    END;

    BEGIN TRY
        BEGIN TRANSACTION;

        INSERT INTO dbo.CTPX (MAPX, MAVT, SOLUONG, DONGIA)
        VALUES (@Code, @VT, @SOLUONG, @DONGIA);

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END;
GO

-- 8. Cập nhật dòng chi tiết phiếu xuất CTPX (Bắt lỗi SL mới <= Tồn + SL cũ + Giao tác)
CREATE OR ALTER PROCEDURE dbo.SP_SuaCTPX
    @MAPX NCHAR(8),
    @MAVT NCHAR(4),
    @SOLUONG INT,
    @DONGIA FLOAT
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @Code NCHAR(8) = UPPER(LTRIM(RTRIM(ISNULL(@MAPX, N''))));
    DECLARE @VT NCHAR(4) = UPPER(LTRIM(RTRIM(ISNULL(@MAVT, N''))));
    DECLARE @OldSL INT, @TonHienTai INT, @MaxAllow INT;
    DECLARE @TenVT NVARCHAR(30);

    -- Bắt lỗi 1: Dòng chi tiết phiếu xuất phải tồn tại
    SELECT @OldSL = SOLUONG
    FROM dbo.CTPX WITH (INDEX = PK_CTPX)
    WHERE MAPX = @Code AND MAVT = @VT;

    IF @OldSL IS NULL
    BEGIN
        RAISERROR(N'Không tìm thấy vật tư ''%s'' trong phiếu xuất ''%s''!', 16, 1, @VT, @Code);
        RETURN;
    END;

    -- Bắt lỗi 2: Số lượng > 0 và Đơn giá > 0
    IF @SOLUONG IS NULL OR @SOLUONG <= 0
    BEGIN
        RAISERROR(N'Số lượng xuất phải lớn hơn 0!', 16, 1);
        RETURN;
    END;

    IF @DONGIA IS NULL OR @DONGIA <= 0
    BEGIN
        RAISERROR(N'Đơn giá xuất phải lớn hơn 0!', 16, 1);
        RETURN;
    END;

    -- Bắt lỗi 3: Tổng số lượng tối đa có thể xuất = Soluongton hiện có + SL cũ của chính dòng này
    SELECT @TenVT = TENVT, @TonHienTai = Soluongton
    FROM dbo.Vattu WITH (INDEX = PK_Vattu)
    WHERE MAVT = @VT;

    SET @MaxAllow = @TonHienTai + @OldSL;

    IF @SOLUONG > @MaxAllow
    BEGIN
        RAISERROR(
            N'Số lượng tồn kho không đủ để xuất (Vật tư %s - %s tối đa có thể xuất: %d)!',
            16, 1, @VT, @TenVT, @MaxAllow
        );
        RETURN;
    END;

    BEGIN TRY
        BEGIN TRANSACTION;

        UPDATE dbo.CTPX
        SET SOLUONG = @SOLUONG,
            DONGIA = @DONGIA
        WHERE MAPX = @Code AND MAVT = @VT;

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END;
GO

-- 9. Xóa 1 dòng chi tiết phiếu xuất CTPX (Giao tác Xóa dòng xuất + Trigger hoàn trả tồn kho)
CREATE OR ALTER PROCEDURE dbo.SP_XoaCTPX
    @MAPX NCHAR(8),
    @MAVT NCHAR(4)
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @Code NCHAR(8) = UPPER(LTRIM(RTRIM(ISNULL(@MAPX, N''))));
    DECLARE @VT NCHAR(4) = UPPER(LTRIM(RTRIM(ISNULL(@MAVT, N''))));

    -- Bắt lỗi 1: Dòng chi tiết phiếu xuất phải tồn tại
    IF NOT EXISTS (SELECT 1 FROM dbo.CTPX WITH (INDEX = PK_CTPX) WHERE MAPX = @Code AND MAVT = @VT)
    BEGIN
        RAISERROR(N'Không tìm thấy mặt hàng ''%s'' trong phiếu xuất ''%s''!', 16, 1, @VT, @Code);
        RETURN;
    END;

    BEGIN TRY
        BEGIN TRANSACTION;

        DELETE FROM dbo.CTPX
        WHERE MAPX = @Code AND MAVT = @VT;

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END;
GO

-- 10. Xuất nhanh nhiều mặt hàng cùng lúc vào phiếu xuất (OPENJSON + Set-based + Multi-row Trigger + 1 Giao tác)
CREATE OR ALTER PROCEDURE dbo.SP_XuatNhieuMatHang
    @MAPX NCHAR(8),
    @DanhSachJSON NVARCHAR(MAX)
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @Code NCHAR(8) = UPPER(LTRIM(RTRIM(ISNULL(@MAPX, N''))));

    -- Bắt lỗi 1: Phiếu xuất phải tồn tại
    IF NOT EXISTS (SELECT 1 FROM dbo.PhieuXuat WITH (INDEX = PK_PhieuXuat) WHERE MAPX = @Code)
    BEGIN
        RAISERROR(N'Phiếu xuất ''%s'' không tồn tại!', 16, 1, @Code);
        RETURN;
    END;

    -- Bắt lỗi 2: Chuỗi JSON danh sách mặt hàng phải hợp lệ
    IF @DanhSachJSON IS NULL OR ISJSON(@DanhSachJSON) <> 1
    BEGIN
        RAISERROR(N'Danh sách mặt hàng xuất không hợp lệ!', 16, 1);
        RETURN;
    END;

    DECLARE @DSRaw TABLE (
        MAVT NCHAR(4) NOT NULL,
        SOLUONG INT NULL,
        DONGIA FLOAT NULL
    );

    INSERT INTO @DSRaw (MAVT, SOLUONG, DONGIA)
    SELECT
        UPPER(LTRIM(RTRIM(COALESCE(j.MAVT_U, j.MAVT_L, N'')))),
        COALESCE(j.SOLUONG_U, j.SOLUONG_L),
        COALESCE(j.DONGIA_U, j.DONGIA_L)
    FROM OPENJSON(@DanhSachJSON) WITH (
        MAVT_U NVARCHAR(10) '$.MAVT',
        MAVT_L NVARCHAR(10) '$.mavt',
        SOLUONG_U INT '$.SOLUONG',
        SOLUONG_L INT '$.soluong',
        DONGIA_U FLOAT '$.DONGIA',
        DONGIA_L FLOAT '$.dongia'
    ) j;

    -- Bắt lỗi 3: Phải có ít nhất 1 mặt hàng và mọi dòng có SOLUONG > 0, DONGIA > 0
    IF NOT EXISTS (SELECT 1 FROM @DSRaw)
    BEGIN
        RAISERROR(N'Vui lòng chọn ít nhất một mặt hàng để xuất kho!', 16, 1);
        RETURN;
    END;

    IF EXISTS (SELECT 1 FROM @DSRaw WHERE MAVT = N'' OR SOLUONG IS NULL OR SOLUONG <= 0 OR DONGIA IS NULL OR DONGIA <= 0)
    BEGIN
        RAISERROR(N'Tất cả mặt hàng được chọn phải có Mã vật tư, Số lượng > 0 và Đơn giá > 0!', 16, 1);
        RETURN;
    END;

    -- Gom nhóm trường hợp trùng MAVT trong cùng đợt xuất
    DECLARE @DSXuat TABLE (
        MAVT NCHAR(4) PRIMARY KEY,
        SOLUONG INT NOT NULL,
        DONGIA FLOAT NOT NULL
    );

    INSERT INTO @DSXuat (MAVT, SOLUONG, DONGIA)
    SELECT MAVT, SUM(SOLUONG), MAX(DONGIA)
    FROM @DSRaw
    GROUP BY MAVT;

    -- Bắt lỗi 4: Mọi mã vật tư phải tồn tại trong danh mục dbo.Vattu
    DECLARE @LoiMAVT NVARCHAR(10), @LoiTenVT NVARCHAR(30), @TonHienTai INT, @YeuCau INT;

    SELECT TOP 1 @LoiMAVT = RTRIM(ds.MAVT)
    FROM @DSXuat ds
    LEFT JOIN dbo.Vattu vt WITH (INDEX = PK_Vattu) ON ds.MAVT = vt.MAVT
    WHERE vt.MAVT IS NULL;

    IF @LoiMAVT IS NOT NULL
    BEGIN
        RAISERROR(N'Vật tư ''%s'' không tồn tại trong danh mục!', 16, 1, @LoiMAVT);
        RETURN;
    END;

    -- Bắt lỗi 5: Kiểm tra đủ tồn kho cho TẤT CẢ mặt hàng trước khi xuất
    SELECT TOP 1
        @LoiMAVT = RTRIM(ds.MAVT),
        @LoiTenVT = vt.TENVT,
        @TonHienTai = vt.Soluongton,
        @YeuCau = ds.SOLUONG
    FROM @DSXuat ds
    JOIN dbo.Vattu vt WITH (INDEX = PK_Vattu) ON ds.MAVT = vt.MAVT
    WHERE ds.SOLUONG > vt.Soluongton;

    IF @LoiMAVT IS NOT NULL
    BEGIN
        RAISERROR(
            N'Số lượng tồn kho không đủ để xuất (Vật tư %s - %s hiện tồn: %d, yêu cầu xuất: %d)!',
            16, 1, @LoiMAVT, @LoiTenVT, @TonHienTai, @YeuCau
        );
        RETURN;
    END;

    BEGIN TRY
        BEGIN TRANSACTION;

        -- Bước 1: Cộng dồn số lượng cho các mặt hàng đã có sẵn trong phiếu xuất này
        UPDATE ctpx
        SET ctpx.SOLUONG = ctpx.SOLUONG + ds.SOLUONG,
            ctpx.DONGIA = ds.DONGIA
        FROM dbo.CTPX ctpx
        JOIN @DSXuat ds ON ctpx.MAVT = ds.MAVT
        WHERE ctpx.MAPX = @Code;

        -- Bước 2: Chèn hàng loạt các mặt hàng mới vào CTPX (kích hoạt Multi-row Trigger trừ tồn)
        INSERT INTO dbo.CTPX (MAPX, MAVT, SOLUONG, DONGIA)
        SELECT @Code, ds.MAVT, ds.SOLUONG, ds.DONGIA
        FROM @DSXuat ds
        WHERE NOT EXISTS (
            SELECT 1 FROM dbo.CTPX ctpx WITH (INDEX = PK_CTPX)
            WHERE ctpx.MAPX = @Code AND ctpx.MAVT = ds.MAVT
        );

        COMMIT TRANSACTION;

        SELECT
            COUNT(1) AS SoMatHang,
            ISNULL(SUM(SOLUONG), 0) AS TongSoLuong
        FROM @DSXuat;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END;
GO
