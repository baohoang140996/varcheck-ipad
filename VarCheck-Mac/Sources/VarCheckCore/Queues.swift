import Foundation

/// Các khung đã giải mã của 1 camera, xếp theo giờ. Chỉ dùng trong 1 luồng hoặc có khoá bên ngoài.
public struct FrameQueue<T> {
    public struct Item {
        public let t: Int64
        public let v: T
    }
    private var items = [Item]()
    private var current: Item?
    private let cap: Int
    /// Biên chống nhấp nháy: khung nằm sát mốc không bị lúc lấy lúc bỏ khi giờ rung vài ms.
    private let slackUs: Int64 = 4_000
    private var late = 0

    public init(cap: Int) { self.cap = cap }
    public var count: Int { items.count }

    public mutating func push(_ v: T, at t: Int64) {
        if let l = items.last?.t ?? current?.t, t <= l {
            // Nối lại camera, giờ lùi hẳn: bỏ phần cũ để không kẹt
            guard l - t > 500_000 else { return }
            items.removeAll()
            current = nil
        }
        items.append(Item(t: t, v: v))
        if items.count > cap { items.removeFirst(items.count - cap) }
    }

    /// Khung phải hiện ở mốc [target]; giữ khung cũ khi chưa có khung mới.
    public mutating func pick(_ target: Int64) -> Item? {
        var n = 0
        while n < items.count {
            let limit = n == 0 ? target + slackUs : target - slackUs
            guard items[n].t <= limit else { break }
            n += 1
        }
        if n > 0 {
            if target - items[n - 1].t > 50_000 { late += 1 }
            current = items[n - 1]
            items.removeFirst(n)
        }
        return current
    }

    /// Số lần khung tới quá muộn từ lần hỏi trước.
    public mutating func takeLate() -> Int {
        let l = late
        late = 0
        return l
    }
    public mutating func clear() { items.removeAll(); current = nil }
}

/// Tiếng cho live: gửi gói AAC theo đúng thứ tự giờ, chỗ nào camera mất tiếng thì chèn gói im lặng
/// (Facebook/YouTube cần tiếng liên tục).
public struct AudioGate {
    public struct Item {
        public let t: Int64
        public let d: [UInt8]
    }
    public let frameUs: Int64
    private let silence: [UInt8]
    private var q = [Item]()
    private var lastT: Int64?
    /// Chờ gói thật thêm chừng này rồi mới chèn im lặng.
    private let patienceUs: Int64 = 150_000

    public init(rate: Int, silence: [UInt8]) {
        frameUs = 1_024_000_000 / Int64(rate)
        self.silence = silence
    }

    public mutating func push(_ d: [UInt8], at t: Int64) {
        q.append(Item(t: t, d: d))
        if q.count > 300 { q.removeFirst(q.count - 300) }
    }

    public mutating func pull(_ target: Int64) -> [Item] {
        var out = [Item]()
        var last = lastT ?? (target - frameUs)
        if lastT == nil { q.removeAll { $0.t < target } }
        while true {
            let next = last + frameUs
            while let f = q.first, f.t < next - frameUs / 2 { q.removeFirst() }
            if let f = q.first, f.t <= target, f.t - next < frameUs {
                // Gói liền mạch: giữ nhịp đều, chỉ nghiêng nhẹ theo giờ thật của gói
                last = next + max(-2_000, min(2_000, f.t - next))
                out.append(Item(t: last, d: f.d))
                q.removeFirst()
            } else if next <= target - patienceUs {
                if !silence.isEmpty { out.append(Item(t: next, d: silence)) }
                last = next
            } else {
                break
            }
        }
        lastT = last
        return out
    }
}

/// Hàng đợi gửi live. Mạng chậm thì bỏ cả đoạn tồn và đi tiếp từ khung khoá mới, không để live trễ dần rồi đứng.
public struct SendQueue {
    public struct Item {
        public let bytes: [UInt8]
        public let tsMs: UInt32
        public let video: Bool
        public let key: Bool
        public init(bytes: [UInt8], tsMs: UInt32, video: Bool, key: Bool) {
            self.bytes = bytes; self.tsMs = tsMs; self.video = video; self.key = key
        }
    }
    private var items = [Item]()
    private let maxMs: UInt32
    private var waitKey = true
    public private(set) var drops = 0

    public init(maxMs: UInt32) { self.maxMs = maxMs }
    public var count: Int { items.count }

    /// Trả về true khi cần bộ mã hoá làm ngay 1 khung khoá.
    public mutating func push(_ i: Item) -> Bool {
        if waitKey {
            guard i.video && i.key else { return false }
            waitKey = false
        }
        items.append(i)
        if let f = items.first, i.tsMs > f.tsMs, i.tsMs - f.tsMs > maxMs {
            items.removeAll()
            waitKey = true
            drops += 1
            return true
        }
        return false
    }
    public mutating func pop() -> Item? { items.isEmpty ? nil : items.removeFirst() }
    public mutating func reset() { items.removeAll(); waitKey = true }
}

/// Độ trễ chung của PROGRAM: Wi-Fi làm khung tới muộn thì chờ lâu hơn, sạch 3 phút thì rút bớt.
public struct DelayControl {
    public private(set) var delayUs: Int64 = 300_000
    private var clean = 0
    public init() {}
    /// Gọi mỗi 5 giây với số khung tới muộn.
    public mutating func step(late: Int) {
        if late > 6 {
            delayUs = min(700_000, delayUs + 100_000); clean = 0
        } else {
            clean += 1
            if clean >= 36 { delayUs = max(300_000, delayUs - 50_000); clean = 0 }
        }
    }
}
