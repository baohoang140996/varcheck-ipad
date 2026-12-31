import Foundation

/// Tỉ số pickleball đôi, luật truyền thống: chỉ đội giao được điểm, mỗi đội 2 người giao, lượt đầu ván chỉ 1 người.
/// Cùng luật với ScoreState của bản Android.
public struct ScoreState: Codable, Equatable {
    /// Ô trống trong tên đội "— / CÔNG" (mới xếp 1 người).
    public static let empty = "—"

    public var names = ["ĐỘI 1", "ĐỘI 2"]
    public var scores = [0, 0]
    public var serving = 0
    public var server = 2
    public var firstServe = true
    public var games = [0, 0]
    public var target = 11
    public var bestOf = 1
    public var gameWinner: Int?
    /// Đội 1 đang ở nửa sân bên trái? Đổi sân thì lật.
    public var team0OnLeft = true
    /// Điểm của đội giao lúc giành quyền giao: ô đứng của người giao tính từ số điểm ghi được trong lượt giao này.
    public var sideOutAt = 0

    public init() {}

    /// Đọc được cả dữ liệu lưu từ bản cũ (thiếu trường mới thì lấy mặc định).
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func get<T: Decodable>(_ k: CodingKeys, _ d: T) throws -> T { try c.decodeIfPresent(T.self, forKey: k) ?? d }
        names = try get(.names, names)
        scores = try get(.scores, scores)
        serving = try get(.serving, serving)
        server = try get(.server, server)
        firstServe = try get(.firstServe, firstServe)
        games = try get(.games, games)
        target = try get(.target, target)
        bestOf = try get(.bestOf, bestOf)
        gameWinner = try c.decodeIfPresent(Int.self, forKey: .gameWinner)
        team0OnLeft = try get(.team0OnLeft, team0OnLeft)
        sideOutAt = try get(.sideOutAt, sideOutAt)
        guard names.count == 2, scores.count == 2, games.count == 2, (0...1).contains(serving) else {
            throw DecodingError.dataCorruptedError(forKey: .names, in: c, debugDescription: "tỉ số hỏng")
        }
    }

    public var receiving: Int { 1 - serving }
    /// "5 – 3 – 2": điểm đội giao – điểm đội nhận – người giao.
    public var call: String { "\(scores[serving]) – \(scores[receiving]) – \(server)" }
    public var matchWinner: Int? { (0...1).first { games[$0] >= bestOf / 2 + 1 } }

    /// Đội [winner] thắng pha bóng.
    public mutating func rallyWon(_ winner: Int) {
        guard gameWinner == nil else { return }
        if winner == serving {
            scores[winner] += 1
            checkWin(winner)
        } else if server == 1 && !firstServe {
            server = 2
        } else {
            serving = receiving
            server = 1
            firstServe = false
            sideOutAt = scores[serving]
        }
    }

    private mutating func checkWin(_ t: Int) {
        if gameWinner == nil, scores[t] >= target, scores[t] - scores[1 - t] >= 2 {
            gameWinner = t
            games[t] += 1
        }
    }

    /// Sửa điểm bằng tay (+1 / −1), không đổi lượt giao.
    public mutating func adjust(_ team: Int, _ d: Int) {
        if let w = gameWinner {
            games[w] = max(0, games[w] - 1)
            gameWinner = nil
        }
        scores[team] = max(0, scores[team] + d)
        checkWin(0)
        checkWin(1)
    }

    /// [first] = lượt đầu ván (0-0-2).
    public mutating func setServe(_ team: Int, _ n: Int, first: Bool = false) {
        serving = team
        server = n
        firstServe = first
        sideOutAt = first ? 0 : scores[team]
    }

    /// Ván mới: 0-0-2, đổi sân, đội thua ván trước giao trước.
    public mutating func newGame() {
        serving = gameWinner.map { 1 - $0 } ?? serving
        scores = [0, 0]
        server = 2
        firstServe = true
        sideOutAt = 0
        team0OnLeft.toggle()
        gameWinner = nil
    }

    public mutating func newMatch() {
        var s = ScoreState()
        s.names = names
        s.target = target
        s.bestOf = bestOf
        self = s
    }

    // MARK: - Ai đứng ở đâu

    /// Đầu trận: 0-0, chưa ai thắng ván.
    public var atStart: Bool { scores == [0, 0] && games == [0, 0] }
    /// Người giao đứng ô phải (Ô 1)?
    public var serverOnRight: Bool { ((scores[serving] - sideOutAt) % 2 == 0) != (server == 2 && !firstServe) }
    public func team(onLeft: Bool) -> Int { onLeft == team0OnLeft ? 0 : 1 }

    /// Hai người của đội (người bắt đầu ở Ô 2 trước), nil nếu tên đội không phải "A / B".
    public func players(_ t: Int) -> [String]? {
        let p = names[t].split(separator: "/").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return p.count == 2 ? p : nil
    }
    /// Chỉ số trong "A / B" của người đang đứng ô [box] (1 phải, 2 trái). Đội ghi điểm lẻ thì 2 người đã đổi ô.
    public func playerIndex(_ t: Int, box: Int) -> Int { (box == 1) == (scores[t] % 2 == 0) ? 1 : 0 }

    /// Tên người đang giao và ô đang đứng. Chưa xếp người thì trả tên đội.
    public var currentServer: (name: String, box: Int) {
        let box = serverOnRight ? 1 : 2
        guard let p = players(serving) else { return (names[serving], box) }
        let n = p[playerIndex(serving, box: box)]
        return (n == ScoreState.empty ? names[serving] : n, box)
    }

    /// Đặt người chơi vào chỗ [i] của đội [t]; người đó đang ở chỗ khác thì đổi chỗ cho nhau.
    public mutating func place(_ name: String, team t: Int, index i: Int) {
        var sl = (0...1).map { (players($0) ?? ["", ""]).map { $0 == ScoreState.empty ? "" : $0 } }
        var from: (Int, Int)?
        for k in 0...1 { for j in 0...1 where sl[k][j] == name { from = (k, j) } }
        if let f = from, f == (t, i) { return }
        let old = sl[t][i]
        sl[t][i] = name
        if let f = from { sl[f.0][f.1] = old }
        for k in 0...1 where k == t || k == from?.0 {
            names[k] = sl[k].allSatisfy(\.isEmpty) ? "ĐỘI \(k + 1)" : sl[k].map { $0.isEmpty ? ScoreState.empty : $0 }.joined(separator: " / ")
        }
    }

    /// Đổi ô 2 người của đội.
    public mutating func swapPlayers(_ t: Int) {
        guard let p = players(t) else { return }
        names[t] = "\(p[1]) / \(p[0])"
    }
}
