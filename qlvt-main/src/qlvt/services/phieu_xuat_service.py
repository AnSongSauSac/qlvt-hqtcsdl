"""
Xử lý nghiệp vụ Phiếu Xuất Kho (`dbo.PhieuXuat`) và Chi Tiết Phiếu Xuất (`dbo.CTPX`):
- Toàn bộ bắt lỗi nghiệp vụ dữ liệu (trùng MAPX, khách hàng rỗng, ngày xuất <= hôm nay,
  nhân viên đang làm việc, đủ tồn kho trước khi xuất...) nằm trực tiếp trong
  Stored Procedures (`sql/05_giao_dich_kho.sql`) và Trigger (`sql/02_triggers.sql`).
- Tầng Python chỉ chuẩn hóa đầu vào, kiểm tra quyền người lập/Admin, gọi `EXEC dbo.SP_*`
  và quản lý ngăn xếp Hoàn tác (Undo).
"""

from datetime import date
import json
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


class PhieuXuatService(UndoMixin):
    """Dịch vụ quản lý Phiếu xuất kho (`PhieuXuat` - `CTPX`) gọi Stored Procedures từ SQL Server."""

    def __init__(self) -> None:
        self._init_undo()

    def list_exports(self, keyword: str = "") -> List[Dict[str, Any]]:
        """Gọi `dbo.SP_DanhSachPhieuXuat` lấy danh sách phiếu xuất kho."""
        kw = normalize_spaces(keyword)
        return db.fetch_all("EXEC dbo.SP_DanhSachPhieuXuat @TuKhoa = ?", (kw,))

    def get_export(self, mapx: str) -> Optional[Dict[str, Any]]:
        """Gọi `dbo.SP_ChiTietPhieuXuat` lấy thông tin đầu phiếu xuất kho theo `MAPX`."""
        code = (mapx or "").strip().upper()
        return db.fetch_one("EXEC dbo.SP_ChiTietPhieuXuat @MAPX = ?", (code,))

    def list_details(self, mapx: str) -> List[Dict[str, Any]]:
        """Gọi `dbo.SP_DSChiTietPX` lấy danh sách các dòng mặt hàng chi tiết của một phiếu xuất."""
        code = (mapx or "").strip().upper()
        return db.fetch_all("EXEC dbo.SP_DSChiTietPX @MAPX = ?", (code,))

    def check_modify_permission(
        self,
        export_row: Dict[str, Any],
        current_manv: Optional[int | str] = None,
        is_admin: bool = True,
    ) -> Tuple[bool, Optional[str]]:
        """Kiểm tra quyền chỉnh sửa trên giao diện (chỉ người lập phiếu hoặc Quản trị viên)."""
        if (
            not is_admin
            and current_manv is not None
            and str(current_manv).strip() != ""
            and int(export_row["MANV"]) != int(str(current_manv).strip())
        ):
            return (
                False,
                f"Chỉ người lập ({export_row['HoTenNV']}) hoặc Quản trị viên mới được chỉnh sửa",
            )
        return True, None

    def check_delete_permission(
        self,
        export_row: Dict[str, Any],
        current_manv: Optional[int | str] = None,
        is_admin: bool = True,
    ) -> Tuple[bool, Optional[str]]:
        """Kiểm tra nút xóa phiếu xuất trên giao diện (quyền người lập/Admin và phiếu rỗng chưa có CTPX)."""
        can_mod, reason = self.check_modify_permission(
            export_row, current_manv=current_manv, is_admin=is_admin
        )
        if not can_mod:
            return False, reason
        so_mh = int(export_row.get("SoMatHang") or 0)
        if so_mh > 0 or int(export_row.get("CoTheXoaPhieu", 1)) == 0:
            return (
                False,
                f"Phiếu xuất đang có {so_mh} mặt hàng chi tiết — hãy xóa hết các dòng chi tiết trước khi xóa phiếu",
            )
        return True, None

    def ensure_modifiable(
        self,
        mapx: str,
        current_manv: Optional[int | str] = None,
        is_admin: bool = True,
    ) -> Dict[str, Any]:
        """Kiểm tra quyền người lập/Admin và lấy thông tin phiếu hiện tại phục vụ Undo."""
        code = (mapx or "").strip().upper()
        px = self.get_export(code)
        if px is None:
            raise ValueError(f"Phiếu xuất '{code}' không tồn tại!")

        can_modify, reason = self.check_modify_permission(
            px, current_manv=current_manv, is_admin=is_admin
        )
        if not can_modify:
            raise ValueError(f"Không thể chỉnh sửa/xóa phiếu xuất '{code}': {reason}!")
        return px

    def create_export(
        self,
        mapx: str,
        ngay: str | date,
        hotenkh: str,
        manv: int | str,
    ) -> None:
        """Gọi `dbo.SP_ThemPhieuXuat` lập đầu phiếu xuất kho mới (DB tự bắt lỗi nghiệp vụ)."""
        code = validate_voucher_code(mapx, "Mã phiếu xuất")
        kh_clean = normalize_spaces(hotenkh)
        if len(kh_clean) > 100:
            raise ValueError("Họ tên khách hàng tối đa 100 ký tự!")
        export_date = parse_voucher_date(ngay, "Ngày xuất kho")
        manv_int = ensure_active_employee(manv)

        db.execute(
            "EXEC dbo.SP_ThemPhieuXuat @MAPX = ?, @NGAY = ?, @HOTENKH = ?, @MANV = ?",
            (code, export_date.isoformat(), kh_clean, manv_int),
        )

        self.undo_stack.append(
            UndoAction(
                sql="EXEC dbo.SP_XoaPhieuXuat @MAPX = ?",
                params=(code,),
                description=f"Hoàn tác lập phiếu xuất '{code}' ({kh_clean})",
                target_id=None,
            )
        )

    def update_export(
        self,
        mapx: str,
        ngay: str | date,
        hotenkh: str,
        current_manv: Optional[int | str] = None,
        is_admin: bool = True,
    ) -> None:
        """Gọi `dbo.SP_SuaPhieuXuat` cập nhật Ngày xuất kho và Họ tên khách hàng."""
        code = (mapx or "").strip().upper()
        old_px = self.ensure_modifiable(code, current_manv=current_manv, is_admin=is_admin)

        kh_clean = normalize_spaces(hotenkh)
        if len(kh_clean) > 100:
            raise ValueError("Họ tên khách hàng tối đa 100 ký tự!")
        export_date = parse_voucher_date(ngay, "Ngày xuất kho")

        db.execute(
            "EXEC dbo.SP_SuaPhieuXuat @MAPX = ?, @NGAY = ?, @HOTENKH = ?",
            (code, export_date.isoformat(), kh_clean),
        )

        self.undo_stack.append(
            UndoAction(
                sql="EXEC dbo.SP_SuaPhieuXuat @MAPX = ?, @NGAY = ?, @HOTENKH = ?",
                params=(code, old_px["NGAY"], old_px["HOTENKH"]),
                description=f"Hoàn tác sửa thông tin phiếu xuất '{code}'",
                target_id=code,
            )
        )

    def delete_export(
        self,
        mapx: str,
        current_manv: Optional[int | str] = None,
        is_admin: bool = True,
    ) -> None:
        """Gọi `dbo.SP_XoaPhieuXuat` xóa đầu phiếu xuất rỗng (DB tự chặn nếu vẫn còn dòng CTPX)."""
        code = (mapx or "").strip().upper()
        old_px = self.ensure_modifiable(code, current_manv=current_manv, is_admin=is_admin)

        db.execute("EXEC dbo.SP_XoaPhieuXuat @MAPX = ?", (code,))

        self.undo_stack.append(
            UndoAction(
                sql="EXEC dbo.SP_ThemPhieuXuat @MAPX = ?, @NGAY = ?, @HOTENKH = ?, @MANV = ?",
                params=(code, old_px["NGAY"], old_px["HOTENKH"], int(old_px["MANV"])),
                description=f"Khôi phục phiếu xuất đã xóa '{code}' ({old_px['HOTENKH']})",
                target_id=code,
            )
        )

    def add_detail(
        self,
        mapx: str,
        mavt: str,
        soluong: int | str,
        dongia: float | str,
        current_manv: Optional[int | str] = None,
        is_admin: bool = True,
    ) -> Tuple[bool, int]:
        """Gọi `dbo.SP_ThemCTPX` (hoặc cộng dồn qua `dbo.SP_SuaCTPX`) — DB tự kiểm tra tồn kho và trừ tồn."""
        px_code = (mapx or "").strip().upper()
        vt_code = (mavt or "").strip().upper()
        self.ensure_modifiable(px_code, current_manv=current_manv, is_admin=is_admin)

        sl = parse_positive_int(soluong, "Số lượng xuất")
        dg = parse_money(dongia, "Đơn giá xuất")

        dup = db.fetch_one(
            "EXEC dbo.SP_DSChiTietPX @MAPX = ?, @MAVT = ?",
            (px_code, vt_code),
        )
        if dup:
            old_sl = int(dup["SOLUONG"])
            old_dg = float(dup["DONGIA"])
            new_sl = old_sl + sl
            db.execute(
                "EXEC dbo.SP_SuaCTPX @MAPX = ?, @MAVT = ?, @SOLUONG = ?, @DONGIA = ?",
                (px_code, vt_code, new_sl, dg),
            )
            self.undo_stack.append(
                UndoAction(
                    sql="EXEC dbo.SP_SuaCTPX @MAPX = ?, @MAVT = ?, @SOLUONG = ?, @DONGIA = ?",
                    params=(px_code, vt_code, old_sl, old_dg),
                    description=f"Hoàn tác cộng dồn xuất mặt hàng '{dup['TENVT']}' ({vt_code}) trong phiếu '{px_code}' (về {old_sl})",
                    target_id=px_code,
                )
            )
            return True, new_sl

        db.execute(
            "EXEC dbo.SP_ThemCTPX @MAPX = ?, @MAVT = ?, @SOLUONG = ?, @DONGIA = ?",
            (px_code, vt_code, sl, dg),
        )

        self.undo_stack.append(
            UndoAction(
                sql="EXEC dbo.SP_XoaCTPX @MAPX = ?, @MAVT = ?",
                params=(px_code, vt_code),
                description=f"Hoàn tác xuất mặt hàng '{vt_code}' trong phiếu '{px_code}'",
                target_id=px_code,
            )
        )
        return False, sl

    def update_detail(
        self,
        mapx: str,
        mavt: str,
        soluong: int | str,
        dongia: float | str,
        current_manv: Optional[int | str] = None,
        is_admin: bool = True,
    ) -> None:
        """Gọi `dbo.SP_SuaCTPX` cập nhật dòng chi tiết phiếu xuất (DB tự kiểm tra tồn kho)."""
        px_code = (mapx or "").strip().upper()
        vt_code = (mavt or "").strip().upper()
        self.ensure_modifiable(px_code, current_manv=current_manv, is_admin=is_admin)

        old_ct = db.fetch_one(
            "EXEC dbo.SP_DSChiTietPX @MAPX = ?, @MAVT = ?",
            (px_code, vt_code),
        )
        sl = parse_positive_int(soluong, "Số lượng xuất")
        dg = parse_money(dongia, "Đơn giá xuất")

        db.execute(
            "EXEC dbo.SP_SuaCTPX @MAPX = ?, @MAVT = ?, @SOLUONG = ?, @DONGIA = ?",
            (px_code, vt_code, sl, dg),
        )

        if old_ct:
            self.undo_stack.append(
                UndoAction(
                    sql="EXEC dbo.SP_SuaCTPX @MAPX = ?, @MAVT = ?, @SOLUONG = ?, @DONGIA = ?",
                    params=(px_code, vt_code, int(old_ct["SOLUONG"]), float(old_ct["DONGIA"])),
                    description=f"Hoàn tác sửa mặt hàng '{old_ct['TENVT']}' ({vt_code}) trong phiếu '{px_code}'",
                    target_id=px_code,
                )
            )

    def delete_detail(
        self,
        mapx: str,
        mavt: str,
        current_manv: Optional[int | str] = None,
        is_admin: bool = True,
    ) -> None:
        """Gọi `dbo.SP_XoaCTPX` xóa 1 dòng mặt hàng khỏi phiếu xuất (Trigger tự hoàn trả tồn kho)."""
        px_code = (mapx or "").strip().upper()
        vt_code = (mavt or "").strip().upper()
        self.ensure_modifiable(px_code, current_manv=current_manv, is_admin=is_admin)

        old_ct = db.fetch_one(
            "EXEC dbo.SP_DSChiTietPX @MAPX = ?, @MAVT = ?",
            (px_code, vt_code),
        )

        db.execute(
            "EXEC dbo.SP_XoaCTPX @MAPX = ?, @MAVT = ?",
            (px_code, vt_code),
        )

        if old_ct:
            self.undo_stack.append(
                UndoAction(
                    sql="EXEC dbo.SP_ThemCTPX @MAPX = ?, @MAVT = ?, @SOLUONG = ?, @DONGIA = ?",
                    params=(px_code, vt_code, int(old_ct["SOLUONG"]), float(old_ct["DONGIA"])),
                    description=f"Khôi phục dòng '{old_ct['TENVT']}' ({vt_code}) vào phiếu xuất '{px_code}'",
                    target_id=px_code,
                )
            )

    def add_details_bulk(
        self,
        mapx: str,
        items: List[Dict[str, Any]],
        current_manv: Optional[int | str] = None,
        is_admin: bool = True,
    ) -> Tuple[int, int]:
        """
        Gọi `dbo.SP_XuatNhieuMatHang` ghi đồng loạt nhiều mặt hàng vào phiếu xuất
        trong 1 Giao tác duy nhất (OPENJSON + Multi-row Trigger trừ tồn kho)
        và lưu 1 bước Hoàn tác (Undo) cho toàn bộ lô xuất.
        """
        px_code = (mapx or "").strip().upper()
        self.ensure_modifiable(px_code, current_manv=current_manv, is_admin=is_admin)

        if not items:
            raise ValueError("Vui lòng chọn ít nhất một mặt hàng để xuất kho!")

        normalized_items: List[Dict[str, Any]] = []
        for raw in items:
            vt_code = str(raw.get("mavt") or "").strip().upper()
            sl = parse_positive_int(raw.get("soluong"), f"Số lượng xuất ({vt_code})")
            dg = parse_money(raw.get("dongia"), f"Đơn giá xuất ({vt_code})")
            normalized_items.append({"MAVT": vt_code, "SOLUONG": sl, "DONGIA": dg})

        old_details_map = {
            str(ct["MAVT"]).strip().upper(): ct for ct in self.list_details(px_code)
        }
        payload_json = json.dumps(normalized_items, ensure_ascii=False)

        with db.session(autocommit=False) as conn:
            cur = conn.cursor()
            cur.execute(
                "EXEC dbo.SP_XuatNhieuMatHang @MAPX = ?, @DanhSachJSON = ?",
                (px_code, payload_json),
            )
            row = cur.fetchone()
            so_mat_hang = int(row[0]) if row else len(normalized_items)
            tong_so_luong = int(row[1]) if row else sum(int(i["SOLUONG"]) for i in normalized_items)

        seen_vts = list(dict.fromkeys(i["MAVT"] for i in normalized_items))
        undo_steps: List[Tuple[str, Tuple[Any, ...]]] = []
        for vt_code in seen_vts:
            if vt_code in old_details_map:
                old_ct = old_details_map[vt_code]
                undo_steps.append(
                    (
                        "EXEC dbo.SP_SuaCTPX @MAPX = ?, @MAVT = ?, @SOLUONG = ?, @DONGIA = ?",
                        (px_code, vt_code, int(old_ct["SOLUONG"]), float(old_ct["DONGIA"])),
                    )
                )
            else:
                undo_steps.append(
                    (
                        "EXEC dbo.SP_XoaCTPX @MAPX = ?, @MAVT = ?",
                        (px_code, vt_code),
                    )
                )

        if undo_steps:
            self.undo_stack.append(
                UndoAction(
                    description=f"Hoàn tác xuất nhanh {so_mat_hang} mặt hàng trong phiếu '{px_code}'",
                    steps=undo_steps,
                    target_id=px_code,
                )
            )

        return so_mat_hang, tong_so_luong


phieu_xuat_service = PhieuXuatService()
