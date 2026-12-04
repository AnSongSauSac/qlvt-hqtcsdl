-- =============================================================================
-- FILE 02: TRIGGERS BẢO VỆ TOÀN VẸN DỮ LIỆU & TỰ ĐỘNG CẬP NHẬT TỒN KHO
-- Database: QLVT
-- Mục đích:
--   Làm "chốt chặn cuối cùng" ở tầng bảng (kể cả khi thao tác trực tiếp trong SSMS
--   mà không đi qua Stored Procedure hoặc giao diện Web):
--     1. TRG_CTPN_CapNhatTonKho      : Kiểm tra VT thuộc ĐĐH, SL nhập <= SL đặt,
--                                      kiểm tra không âm kho TRƯỚC khi UPDATE, cộng/trừ tồn kho.
--     2. TRG_CTPX_CapNhatTonKho      : Kiểm tra SL xuất <= Soluongton hiện có, trừ/hoàn tồn kho.
--     3. TRG_CTDDH_KiemTraRangBuoc   : Chặn xóa dòng ĐĐH đã nhập kho & chặn giảm SL đặt < SL đã nhập.
--     4. TRG_PhieuNhap_KiemTraNgay   : Chặn ngày nhập < ngày đặt & chặn đổi MasoDDH khi đã có CTPN.
-- =============================================================================

USE QLVT;
GO

-- =============================================================================
-- 1. Trigger trên bảng CTPN (Nhập kho -> Kiểm tra ĐĐH, SL đặt, âm kho & Cập nhật tồn kho)
-- =============================================================================
CREATE OR ALTER TRIGGER dbo.TRG_CTPN_CapNhatTonKho
ON dbo.CTPN
AFTER INSERT, UPDATE, DELETE
AS
BEGIN
    SET NOCOUNT ON;

    -- Thoát sớm nếu câu lệnh không làm thay đổi dòng nào
    IF NOT EXISTS (SELECT 1 FROM inserted) AND NOT EXISTS (SELECT 1 FROM deleted)
        RETURN;

    -- Bước 1: Kiểm tra vật tư nhập phải tồn tại trong CTDDH của đơn đặt hàng tương ứng
    IF EXISTS (
        SELECT 1
        FROM inserted i
        JOIN dbo.PhieuNhap pn ON i.MAPN = pn.MAPN
        LEFT JOIN dbo.CTDDH ctddh ON pn.MasoDDH = ctddh.MasoDDH AND i.MAVT = ctddh.MAVT
        WHERE ctddh.MAVT IS NULL
    )
    BEGIN
        RAISERROR(N'Lỗi: Vật tư nhập không nằm trong chi tiết đơn đặt hàng của phiếu nhập này!', 16, 1);
        ROLLBACK TRANSACTION;
        RETURN;
    END;

    -- Bước 2: Kiểm tra tổng số lượng nhập qua tất cả phiếu nhập không vượt quá số lượng đặt
    IF EXISTS (
        SELECT 1
        FROM (
            SELECT DISTINCT pn.MasoDDH, i.MAVT
            FROM inserted i
            JOIN dbo.PhieuNhap pn ON i.MAPN = pn.MAPN
        ) changed
        JOIN dbo.CTDDH ctddh
          ON changed.MasoDDH = ctddh.MasoDDH AND changed.MAVT = ctddh.MAVT
        CROSS APPLY (
            SELECT ISNULL(SUM(ctpn.SOLUONG), 0) AS TongDaNhap
            FROM dbo.CTPN ctpn
            JOIN dbo.PhieuNhap pn2 ON ctpn.MAPN = pn2.MAPN
            WHERE pn2.MasoDDH = changed.MasoDDH AND ctpn.MAVT = changed.MAVT
        ) daNhap
        WHERE daNhap.TongDaNhap > ctddh.SOLUONG
    )
    BEGIN
        RAISERROR(N'Lỗi: Tổng số lượng nhập vượt quá số lượng đã đặt trong đơn hàng!', 16, 1);
        ROLLBACK TRANSACTION;
        RETURN;
    END;

    -- Bước 3: Gom tổng biến động tồn kho theo từng MAVT (Delta = SL mới - SL cũ)
    DECLARE @BienDongTon TABLE (
        MAVT NCHAR(4) PRIMARY KEY,
        TongDelta INT NOT NULL
    );

    INSERT INTO @BienDongTon (MAVT, TongDelta)
    SELECT MAVT, SUM(Delta)
    FROM (
        SELECT MAVT, SOLUONG AS Delta FROM inserted
        UNION ALL
        SELECT MAVT, -SOLUONG AS Delta FROM deleted
    ) t
    GROUP BY MAVT;

    -- Kiểm tra âm kho TRƯỚC khi UPDATE để báo đúng thông báo tiếng Việt (không bị nổ CHECK trước)
    IF EXISTS (
        SELECT 1
        FROM dbo.Vattu vt
        JOIN @BienDongTon bd ON vt.MAVT = bd.MAVT
        WHERE vt.Soluongton + bd.TongDelta < 0
    )
    BEGIN
        RAISERROR(N'Lỗi: Không thể giảm hoặc xóa chi tiết phiếu nhập vì hàng đã xuất kho (sẽ làm âm số lượng tồn kho)!', 16, 1);
        ROLLBACK TRANSACTION;
        RETURN;
    END;

    -- Bước 4: Cập nhật số lượng tồn kho trong dbo.Vattu
    UPDATE vt
    SET vt.Soluongton = vt.Soluongton + bd.TongDelta
    FROM dbo.Vattu vt
    JOIN @BienDongTon bd ON vt.MAVT = bd.MAVT;
END;
GO

-- =============================================================================
-- 2. Trigger trên bảng CTPX (Xuất kho -> Kiểm tra đủ tồn kho & Giảm/Hoàn tồn kho)
-- =============================================================================
CREATE OR ALTER TRIGGER dbo.TRG_CTPX_CapNhatTonKho
ON dbo.CTPX
AFTER INSERT, UPDATE, DELETE
AS
BEGIN
    SET NOCOUNT ON;

    -- Thoát sớm nếu câu lệnh không làm thay đổi dòng nào
    IF NOT EXISTS (SELECT 1 FROM inserted) AND NOT EXISTS (SELECT 1 FROM deleted)
        RETURN;

    -- Bước 1: Gom tổng biến động tồn kho theo từng MAVT (Delta = SL xuất cũ - SL xuất mới)
    DECLARE @BienDongTon TABLE (
        MAVT NCHAR(4) PRIMARY KEY,
        TongDelta INT NOT NULL
    );

    INSERT INTO @BienDongTon (MAVT, TongDelta)
    SELECT MAVT, SUM(Delta)
    FROM (
        SELECT MAVT, SOLUONG AS Delta FROM deleted
        UNION ALL
        SELECT MAVT, -SOLUONG AS Delta FROM inserted
    ) t
    GROUP BY MAVT;

    -- Kiểm tra đủ tồn kho TRƯỚC khi trừ
    IF EXISTS (
        SELECT 1
        FROM dbo.Vattu vt
        JOIN @BienDongTon bd ON vt.MAVT = bd.MAVT
        WHERE vt.Soluongton + bd.TongDelta < 0
    )
    BEGIN
        RAISERROR(N'Lỗi: Số lượng xuất vượt quá số lượng tồn kho hiện có!', 16, 1);
        ROLLBACK TRANSACTION;
        RETURN;
    END;

    -- Bước 2: Cập nhật số lượng tồn kho trong dbo.Vattu
    UPDATE vt
    SET vt.Soluongton = vt.Soluongton + bd.TongDelta
    FROM dbo.Vattu vt
    JOIN @BienDongTon bd ON vt.MAVT = bd.MAVT;
END;
GO

-- =============================================================================
-- 3. Trigger trên bảng CTDDH (Chặn xóa dòng đã nhập kho & chặn giảm SL đặt < SL đã nhập)
-- =============================================================================
CREATE OR ALTER TRIGGER dbo.TRG_CTDDH_KiemTraRangBuoc
ON dbo.CTDDH
AFTER UPDATE, DELETE
AS
BEGIN
    SET NOCOUNT ON;

    IF NOT EXISTS (SELECT 1 FROM inserted) AND NOT EXISTS (SELECT 1 FROM deleted)
        RETURN;

    -- Bước 1: Chặn xóa hoặc đổi (MasoDDH, MAVT) của mặt hàng đã có phiếu nhập kho
    IF EXISTS (
        SELECT 1
        FROM deleted d
        LEFT JOIN inserted i
          ON d.MasoDDH = i.MasoDDH AND d.MAVT = i.MAVT
        WHERE i.MAVT IS NULL
          AND EXISTS (
              SELECT 1
              FROM dbo.PhieuNhap pn
              JOIN dbo.CTPN ctpn ON pn.MAPN = ctpn.MAPN
              WHERE pn.MasoDDH = d.MasoDDH AND ctpn.MAVT = d.MAVT
          )
    )
    BEGIN
        RAISERROR(N'Lỗi: Không thể xóa hoặc đổi mặt hàng trong chi tiết đơn đặt hàng vì mặt hàng này đã được nhập kho!', 16, 1);
        ROLLBACK TRANSACTION;
        RETURN;
    END;

    -- Bước 2: Chặn sửa giảm SOLUONG đặt nhỏ hơn tổng số lượng đã nhập trong CTPN
    IF EXISTS (
        SELECT 1
        FROM inserted i
        CROSS APPLY (
            SELECT ISNULL(SUM(ctpn.SOLUONG), 0) AS TongDaNhap
            FROM dbo.PhieuNhap pn
            JOIN dbo.CTPN ctpn ON pn.MAPN = ctpn.MAPN
            WHERE pn.MasoDDH = i.MasoDDH AND ctpn.MAVT = i.MAVT
        ) daNhap
        WHERE i.SOLUONG < daNhap.TongDaNhap
    )
    BEGIN
        RAISERROR(N'Lỗi: Số lượng đặt mới không được nhỏ hơn tổng số lượng đã nhập kho của mặt hàng này!', 16, 1);
        ROLLBACK TRANSACTION;
        RETURN;
    END;
END;
GO

-- =============================================================================
-- 4. Trigger trên bảng PhieuNhap (Chặn ngày nhập < ngày đặt & chặn đổi ĐĐH khi đã có CTPN)
-- =============================================================================
CREATE OR ALTER TRIGGER dbo.TRG_PhieuNhap_KiemTraNgay
ON dbo.PhieuNhap
AFTER INSERT, UPDATE
AS
BEGIN
    SET NOCOUNT ON;

    IF NOT EXISTS (SELECT 1 FROM inserted)
        RETURN;

    -- Bước 1: Không cho phép đổi MasoDDH của phiếu nhập đã phát sinh chi tiết CTPN
    IF EXISTS (
        SELECT 1
        FROM inserted i
        JOIN deleted d ON i.MAPN = d.MAPN
        WHERE i.MasoDDH <> d.MasoDDH
          AND EXISTS (SELECT 1 FROM dbo.CTPN ctpn WHERE ctpn.MAPN = i.MAPN)
    )
    BEGIN
        RAISERROR(N'Lỗi: Không thể đổi đơn đặt hàng của phiếu nhập vì phiếu này đã có chi tiết nhập kho!', 16, 1);
        ROLLBACK TRANSACTION;
        RETURN;
    END;

    -- Bước 2: Ngày lập phiếu nhập phải >= Ngày lập đơn đặt hàng
    IF EXISTS (
        SELECT 1
        FROM inserted i
        JOIN dbo.DatHang dh ON i.MasoDDH = dh.MasoDDH
        WHERE i.NGAY < dh.NGAY
    )
    BEGIN
        RAISERROR(N'Lỗi: Ngày nhập kho không được nhỏ hơn ngày lập đơn đặt hàng!', 16, 1);
        ROLLBACK TRANSACTION;
        RETURN;
    END;
END;
GO
