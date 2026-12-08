"""
Xử lý nghiệp vụ Phiếu Nhập Kho (`dbo.PhieuNhap`) và Chi Tiết Phiếu Nhập (`dbo.CTPN`):
- Toàn bộ bắt lỗi nghiệp vụ dữ liệu (trùng MAPN, đơn đặt hàng còn thiếu hàng,
  ngày nhập >= ngày đặt, vật tư thuộc ĐĐH, tổng SL nhập <= SL đặt, không âm tồn kho
  khi sửa/xóa...) nằm trực tiếp trong Stored Procedures (`sql/05_giao_dich_kho.sql`)
  và Trigger (`sql/02_triggers.sql`).
- Tầng Python chỉ chuẩn hóa đầu vào, kiểm tra quyền người lập/Admin, gọi `EXEC dbo.SP_*`
  và quản lý ngăn xếp Hoàn tác (Undo).
"""

from datetime import date
from typing import Any, Dict, List, Optional, Tuple

from qlvt.database import db
from qlvt.services.common import (
    UndoAction,
    UndoMixin,
    ensure_active_employee,
    normalize_spaces,
    parse_money,
    parse_positive_int,
    parse_voucher_date,
    validate_voucher_code,
)


class PhieuNhapService(UndoMixin):
    """Dịch vụ quản lý Phiếu nhập kho (`PhieuNhap` - `CTPN`) gọi Stored Procedures từ SQL Server."""

    def __init__(self) -> None:
        self._init_undo()

    def list_receipts(self, keyword: str = "") -> List[Dict[str, Any]]:
        """Gọi `dbo.SP_DanhSachPhieuNhap` lấy danh sách phiếu nhập kho."""
        kw = normalize_spaces(keyword)
        return db.fetch_all("EXEC dbo.SP_DanhSachPhieuNhap @TuKhoa = ?", (kw,))

    def get_receipt(self, mapn: str) -> Optional[Dict[str, Any]]:
        """Gọi `dbo.SP_ChiTietPhieuNhap` lấy thông tin đầu phiếu nhập kho theo `MAPN`."""
        code = (mapn or "").strip().upper()
        return db.fetch_one("EXEC dbo.SP_ChiTietPhieuNhap @MAPN = ?", (code,))

    def list_details(self, mapn: str) -> List[Dict[str, Any]]:
        """Gọi `dbo.SP_DSChiTietPN` lấy danh sách các dòng mặt hàng chi tiết của một phiếu nhập."""
        code = (mapn or "").strip().upper()
        return db.fetch_all("EXEC dbo.SP_DSChiTietPN @MAPN = ?", (code,))

    def check_modify_permission(
        self,
        receipt_row: Dict[str, Any],
        current_manv: Optional[int | str] = None,
        is_admin: bool = True,
    ) -> Tuple[bool, Optional[str]]:
        """Kiểm tra quyền chỉnh sửa phiếu nhập trên giao diện (người lập phiếu hoặc Admin)."""
        if (
            not is_admin
            and current_manv is not None
            and str(current_manv).strip() != ""
            and int(receipt_row["MANV"]) != int(str(current_manv).strip())
        ):
            return (
                False,
                f"Chỉ người lập ({receipt_row['HoTenNV']}) hoặc Quản trị viên mới được chỉnh sửa",
            )
        return True, None

    def check_delete_permission(
        self,
        receipt_row: Dict[str, Any],
        current_manv: Optional[int | str] = None,
        is_admin: bool = True,
    ) -> Tuple[bool, Optional[str]]:
        """Kiểm tra nút xóa phiếu trên giao diện (quyền người lập/Admin và phiếu rỗng chưa có CTPN)."""
        can_mod, reason = self.check_modify_permission(
            receipt_row, current_manv=current_manv, is_admin=is_admin
        )
        if not can_mod:
            return False, reason
        so_mh = int(receipt_row.get("SoMatHang") or 0)
        if so_mh > 0 or int(receipt_row.get("CoTheXoaPhieu", 1)) == 0:
            return (
                False,
                f"Phiếu nhập đang có {so_mh} mặt hàng chi tiết — hãy xóa hết các dòng chi tiết trước khi xóa phiếu",
            )
        return True, None

    def ensure_modifiable(
        self,
        mapn: str,
        current_manv: Optional[int | str] = None,
        is_admin: bool = True,
    ) -> Dict[str, Any]:
        """Kiểm tra quyền người lập/Admin và lấy thông tin phiếu hiện tại phục vụ Undo."""
        code = (mapn or "").strip().upper()
        pn = self.get_receipt(code)
        if pn is None:
            raise ValueError(f"Phiếu nhập '{code}' không tồn tại!")
        can_mod, reason = self.check_modify_permission(
            pn, current_manv=current_manv, is_admin=is_admin
        )
        if not can_mod:
            raise ValueError(f"Không thể chỉnh sửa/xóa phiếu nhập '{code}': {reason}!")
        return pn

    def list_orders_available_for_import(self) -> List[Dict[str, Any]]:
        """Lấy danh sách Đơn đặt hàng đang còn mặt hàng chưa nhập đủ từ `dbo.SP_DanhSachDonDatHang`."""
        orders = db.fetch_all("EXEC dbo.SP_DanhSachDonDatHang @TuKhoa = N''")
        return [
            r
            for r in orders
            if int(r.get("SoMatHang") or 0) > 0 and int(r.get("DaNhapDu") or 0) == 0
        ]

    def list_available_items_for_order(self, maso_ddh: str) -> List[Dict[str, Any]]:
        """Lấy các vật tư còn thiếu (`SLConLai > 0`) của đơn đặt hàng từ `dbo.SP_DSChiTietDDH`."""
        code = (maso_ddh or "").strip().upper()
        items = db.fetch_all("EXEC dbo.SP_DSChiTietDDH @MasoDDH = ?", (code,))
        return [r for r in items if int(r.get("SLConLai") or 0) > 0]

    def get_import_quota(
        self,
        maso_ddh: str,
        mavt: str,
        exclude_mapn: Optional[str] = None,
    ) -> Tuple[int, int, int, str, float]:
        """Gọi `dbo.SP_HanMucNhapVatTu` tính hạn mức số lượng còn được phép nhập của vật tư."""
        ddh_code = (maso_ddh or "").strip().upper()
        vt_code = (mavt or "").strip().upper()
        excl = exclude_mapn.strip().upper() if exclude_mapn else None

        row = db.fetch_one(
            "EXEC dbo.SP_HanMucNhapVatTu @MasoDDH = ?, @MAVT = ?, @LoaiTruMAPN = ?",
            (ddh_code, vt_code, excl),
        )
        if row is None:
            raise ValueError(
                f"Vật tư '{vt_code}' không tồn tại trong Đơn đặt hàng '{ddh_code}'!"
            )

        sl_dat = int(row["SLDat"])
        da_nhap = int(row["DaNhap"])
        con_lai = sl_dat - da_nhap
        return sl_dat, da_nhap, con_lai, str(row["TENVT"]), float(row["DonGiaDat"])

    def create_receipt(
        self,
        mapn: str,
        ngay: str | date,
        maso_ddh: str,
        manv: int | str,
    ) -> None:
        """Gọi `dbo.SP_ThemPhieuNhap` lập đầu phiếu nhập mới (DB tự bắt lỗi nghiệp vụ)."""
        code = validate_voucher_code(mapn, "Mã phiếu nhập")
        ddh_code = (maso_ddh or "").strip().upper()
        receipt_date = parse_voucher_date(ngay, "Ngày nhập kho")
        manv_int = ensure_active_employee(manv)

        db.execute(
            "EXEC dbo.SP_ThemPhieuNhap @MAPN = ?, @NGAY = ?, @MasoDDH = ?, @MANV = ?",
            (code, receipt_date.isoformat(), ddh_code, manv_int),
        )

        self.undo_stack.append(
            UndoAction(
                sql="EXEC dbo.SP_XoaPhieuNhap @MAPN = ?",
                params=(code,),
                description=f"Hoàn tác lập phiếu nhập '{code}'",
                target_id=None,
            )
        )

    def update_receipt(
        self,
        mapn: str,
        ngay: str | date,
        current_manv: Optional[int | str] = None,
        is_admin: bool = True,
    ) -> None:
        """Gọi `dbo.SP_SuaPhieuNhap` cập nhật Ngày nhập kho (DB tự kiểm tra ngày hợp lệ)."""
        code = (mapn or "").strip().upper()
        old_pn = self.ensure_modifiable(code, current_manv=current_manv, is_admin=is_admin)
        receipt_date = parse_voucher_date(ngay, "Ngày nhập kho")

        db.execute(
            "EXEC dbo.SP_SuaPhieuNhap @MAPN = ?, @NGAY = ?",
            (code, receipt_date.isoformat()),
        )

        self.undo_stack.append(
            UndoAction(
                sql="EXEC dbo.SP_SuaPhieuNhap @MAPN = ?, @NGAY = ?",
                params=(code, old_pn["NGAY"]),
                description=f"Hoàn tác sửa ngày nhập của phiếu '{code}'",
                target_id=code,
            )
        )

    def delete_receipt(
        self,
        mapn: str,
        current_manv: Optional[int | str] = None,
        is_admin: bool = True,
    ) -> None:
        """Gọi `dbo.SP_XoaPhieuNhap` xóa đầu phiếu nhập rỗng (DB tự chặn nếu vẫn còn dòng CTPN)."""
        code = (mapn or "").strip().upper()
        old_pn = self.ensure_modifiable(code, current_manv=current_manv, is_admin=is_admin)

        db.execute("EXEC dbo.SP_XoaPhieuNhap @MAPN = ?", (code,))

        self.undo_stack.append(
            UndoAction(
                sql="EXEC dbo.SP_ThemPhieuNhap @MAPN = ?, @NGAY = ?, @MasoDDH = ?, @MANV = ?",
                params=(code, old_pn["NGAY"], old_pn["MasoDDH"], int(old_pn["MANV"])),
                description=f"Khôi phục phiếu nhập đã xóa '{code}'",
                target_id=code,
            )
        )

    def add_detail(
        self,
        mapn: str,
        mavt: str,
        soluong: int | str,
        dongia: float | str,
        current_manv: Optional[int | str] = None,
        is_admin: bool = True,
    ) -> Tuple[bool, int]:
        """Gọi `dbo.SP_ThemCTPN` (hoặc cộng dồn qua `dbo.SP_SuaCTPN`) — DB tự kiểm tra hạn mức và tăng tồn."""
        pn_code = (mapn or "").strip().upper()
        vt_code = (mavt or "").strip().upper()
        self.ensure_modifiable(pn_code, current_manv=current_manv, is_admin=is_admin)

        sl = parse_positive_int(soluong, "Số lượng nhập")
        dg = parse_money(dongia, "Đơn giá nhập")

        dup = db.fetch_one(
            "EXEC dbo.SP_DSChiTietPN @MAPN = ?, @MAVT = ?",
            (pn_code, vt_code),
        )
        if dup:
            old_sl = int(dup["SOLUONG"])
            old_dg = float(dup["DONGIA"])
            new_sl = old_sl + sl
            db.execute(
                "EXEC dbo.SP_SuaCTPN @MAPN = ?, @MAVT = ?, @SOLUONG = ?, @DONGIA = ?",
                (pn_code, vt_code, new_sl, dg),
            )
            self.undo_stack.append(
                UndoAction(
                    sql="EXEC dbo.SP_SuaCTPN @MAPN = ?, @MAVT = ?, @SOLUONG = ?, @DONGIA = ?",
                    params=(pn_code, vt_code, old_sl, old_dg),
                    description=f"Hoàn tác cộng dồn nhập mặt hàng '{dup['TENVT']}' ({vt_code}) trong phiếu '{pn_code}' (về {old_sl})",
                    target_id=pn_code,
                )
            )
            return True, new_sl

        db.execute(
            "EXEC dbo.SP_ThemCTPN @MAPN = ?, @MAVT = ?, @SOLUONG = ?, @DONGIA = ?",
            (pn_code, vt_code, sl, dg),
        )

        self.undo_stack.append(
            UndoAction(
                sql="EXEC dbo.SP_XoaCTPN @MAPN = ?, @MAVT = ?",
                params=(pn_code, vt_code),
                description=f"Hoàn tác nhập mặt hàng '{vt_code}' trong phiếu '{pn_code}'",
                target_id=pn_code,
            )
        )
        return False, sl

    def update_detail(
        self,
        mapn: str,
        mavt: str,
        soluong: int | str,
        dongia: float | str,
        current_manv: Optional[int | str] = None,
        is_admin: bool = True,
    ) -> None:
        """Gọi `dbo.SP_SuaCTPN` cập nhật dòng chi tiết phiếu nhập (DB tự kiểm tra hạn mức đặt & tồn kho)."""
        pn_code = (mapn or "").strip().upper()
        vt_code = (mavt or "").strip().upper()
        self.ensure_modifiable(pn_code, current_manv=current_manv, is_admin=is_admin)

        old_ct = db.fetch_one(
            "EXEC dbo.SP_DSChiTietPN @MAPN = ?, @MAVT = ?",
            (pn_code, vt_code),
        )
        sl = parse_positive_int(soluong, "Số lượng nhập")
        dg = parse_money(dongia, "Đơn giá nhập")

        db.execute(
            "EXEC dbo.SP_SuaCTPN @MAPN = ?, @MAVT = ?, @SOLUONG = ?, @DONGIA = ?",
            (pn_code, vt_code, sl, dg),
        )

        if old_ct:
            self.undo_stack.append(
                UndoAction(
                    sql="EXEC dbo.SP_SuaCTPN @MAPN = ?, @MAVT = ?, @SOLUONG = ?, @DONGIA = ?",
                    params=(pn_code, vt_code, int(old_ct["SOLUONG"]), float(old_ct["DONGIA"])),
                    description=f"Hoàn tác sửa mặt hàng '{old_ct['TENVT']}' ({vt_code}) trong phiếu '{pn_code}'",
                    target_id=pn_code,
                )
            )

    def delete_detail(
        self,
        mapn: str,
        mavt: str,
        current_manv: Optional[int | str] = None,
        is_admin: bool = True,
    ) -> None:
        """Gọi `dbo.SP_XoaCTPN` xóa 1 dòng mặt hàng khỏi phiếu nhập (DB tự kiểm tra không âm tồn kho)."""
        pn_code = (mapn or "").strip().upper()
        vt_code = (mavt or "").strip().upper()
        self.ensure_modifiable(pn_code, current_manv=current_manv, is_admin=is_admin)

        old_ct = db.fetch_one(
            "EXEC dbo.SP_DSChiTietPN @MAPN = ?, @MAVT = ?",
            (pn_code, vt_code),
        )

        db.execute(
            "EXEC dbo.SP_XoaCTPN @MAPN = ?, @MAVT = ?",
            (pn_code, vt_code),
        )

        if old_ct:
            self.undo_stack.append(
                UndoAction(
                    sql="EXEC dbo.SP_ThemCTPN @MAPN = ?, @MAVT = ?, @SOLUONG = ?, @DONGIA = ?",
                    params=(pn_code, vt_code, int(old_ct["SOLUONG"]), float(old_ct["DONGIA"])),
                    description=f"Khôi phục dòng '{old_ct['TENVT']}' ({vt_code}) vào phiếu nhập '{pn_code}'",
                    target_id=pn_code,
                )
            )

    def import_all_remaining(
        self,
        mapn: str,
        current_manv: Optional[int | str] = None,
        is_admin: bool = True,
    ) -> Tuple[int, int]:
        """
        Gọi `dbo.SP_NhapToanBoTuDDH` sao chép tự động toàn bộ hàng còn thiếu từ ĐĐH
        vào phiếu nhập trong 1 Giao tác duy nhất (kích hoạt Multi-row Trigger cộng tồn kho)
        và lưu 1 bước Hoàn tác (Undo) gom toàn bộ các dòng vừa sao chép.
        """
        pn_code = (mapn or "").strip().upper()
        receipt = self.ensure_modifiable(pn_code, current_manv=current_manv, is_admin=is_admin)

        old_details_map = {
            str(ct["MAVT"]).strip().upper(): ct for ct in self.list_details(pn_code)
        }
        remaining_items = self.list_available_items_for_order(receipt["MasoDDH"])

        with db.session(autocommit=False) as conn:
            cur = conn.cursor()
            cur.execute("EXEC dbo.SP_NhapToanBoTuDDH @MAPN = ?", (pn_code,))
            row = cur.fetchone()
            so_mat_hang = int(row[0]) if row else len(remaining_items)
            tong_so_luong = int(row[1]) if row else sum(int(i["SLConLai"]) for i in remaining_items)

        undo_steps: List[Tuple[str, Tuple[Any, ...]]] = []
        for item in remaining_items:
            vt_code = str(item["MAVT"]).strip().upper()
            if vt_code in old_details_map:
                old_ct = old_details_map[vt_code]
                undo_steps.append(
                    (
                        "EXEC dbo.SP_SuaCTPN @MAPN = ?, @MAVT = ?, @SOLUONG = ?, @DONGIA = ?",
                        (pn_code, vt_code, int(old_ct["SOLUONG"]), float(old_ct["DONGIA"])),
                    )
                )
            else:
                undo_steps.append(
                    (
                        "EXEC dbo.SP_XoaCTPN @MAPN = ?, @MAVT = ?",
                        (pn_code, vt_code),
                    )
                )

        if undo_steps:
            self.undo_stack.append(
                UndoAction(
                    description=f"Hoàn tác nhập nhanh toàn bộ {so_mat_hang} mặt hàng vào phiếu '{pn_code}'",
                    steps=undo_steps,
                    target_id=pn_code,
                )
            )

        return so_mat_hang, tong_so_luong


phieu_nhap_service = PhieuNhapService()
