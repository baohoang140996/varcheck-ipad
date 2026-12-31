import Foundation

/// Ghi mỗi lần nhìn của AI + mỗi lần đổi tỉ số, cùng định dạng file .rec của bản Android (auto/MatchRecorder.kt) → phát lại được
/// trong AutoTests và ReplayTest. Mỗi dòng 1 bản ghi, tách bằng TAB, đầu dòng là loại (H F M A R N C) rồi tới giờ (ms):
///  H giờ thật · F camera, phía, người (x,y,áo,tay,quần,cao,bóng) · M người sửa tỉ số · A bật/tắt tính điểm · R AI đổi tỉ số ·
///  N dấu hiệu hết ván · C camera góc.
struct MatchRecorder {
    /// Nhận từng dòng (chưa có ký tự xuống dòng).
    let line: (String) -> Void

    func event(_ kind: String, _ ms: Int, _ fields: String...) {
        line(([kind, "\(ms)"] + fields).joined(separator: "\t").replacingOccurrences(of: "\n", with: " "))
    }

    func frame(_ ms: Int, _ cam: String, nearSide: Int, _ dets: [CourtScorer.Det]) {
        func f(_ v: Float?, _ digits: Int) -> String { v.map { String(format: "%.\(digits)f", $0) } ?? "" }
        let people = dets.map { d -> String in
            let s = d.sig ?? []
            func c(_ i: Int) -> String { f(s.indices.contains(i) ? s[i] : nil, 0) }
            return [f(d.x, 2), f(d.y, 2), c(0), c(1), c(2), f(d.arm, 2), c(3), c(4), c(5), f(s.count >= 7 ? s[6] : nil, 2), f(d.ball, 2)].joined(separator: ",")
        }
        event("F", ms, Self.id(cam), "\(nearSide)", people.joined(separator: ";"))
    }

    static func id(_ cam: String) -> String { cam.replacingOccurrences(of: "\t", with: " ") }
}
