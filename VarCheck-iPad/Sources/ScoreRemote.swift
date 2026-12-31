import Foundation
import Network

/// Trang bấm điểm trên điện thoại (như Tab): điện thoại cùng Wi-Fi vào http://<IP iPad>:8090, không cần cài app.
///  - GET /        → trang bấm điểm
///  - GET /state   → tỉ số (JSON)
///  - POST /act?a= → serve | recv | undo | game
final class ScoreRemote {
    static let port: UInt16 = 8090
    private var listener: NWListener?
    private let q = DispatchQueue(label: "score.remote")
    /// Chạy trên main.
    var state: (() -> [String: Any])?
    var act: ((String) -> String?)?

    func start() {
        guard listener == nil, let p = NWEndpoint.Port(rawValue: Self.port), let l = try? NWListener(using: .tcp, on: p) else { return }
        l.newConnectionHandler = { [weak self] c in self?.serve(c) }
        l.stateUpdateHandler = { s in if case .failed(let e) = s { Log.write("bấm điểm", "trang dừng: \(e)") } }
        l.start(queue: q)
        listener = l
    }

    /// Địa chỉ trang trong mạng (nil = chưa nối Wi-Fi).
    static func url() -> String? { ip().map { "http://\($0):\(port)" } }

    static func ip() -> String? {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0, let start = first else { return nil }
        defer { freeifaddrs(first) }
        var best: String?
        for p in sequence(first: start, next: { $0.pointee.ifa_next }) {
            let a = p.pointee
            guard let sa = a.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET), a.ifa_flags & UInt32(IFF_UP) != 0,
                  a.ifa_flags & UInt32(IFF_LOOPBACK) == 0 else { continue }
            let name = String(cString: a.ifa_name)
            var h = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(sa, socklen_t(sa.pointee.sa_len), &h, socklen_t(h.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let ip = String(cString: h)
            if name.hasPrefix("en") { return ip }
            if best == nil, !name.hasPrefix("pdp_ip"), !name.hasPrefix("utun") { best = ip }
        }
        return best
    }

    private func onMain<T>(_ f: @escaping () -> T?) -> T? {
        let sem = DispatchSemaphore(value: 0)
        var r: T?
        DispatchQueue.main.async { r = f(); sem.signal() }
        _ = sem.wait(timeout: .now() + 2)
        return r
    }

    private func serve(_ c: NWConnection) {
        c.start(queue: q)
        c.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] d, _, _, _ in
            guard let self, let d, let req = String(data: d, encoding: .utf8), let line = req.split(separator: "\r\n").first else { c.cancel(); return }
            let parts = line.split(separator: " ")
            let method = parts.count > 0 ? String(parts[0]) : ""
            let path = parts.count > 1 ? String(parts[1]) : "/"
            var code = 200, type = "application/json; charset=utf-8", body = Data()
            func json(_ o: [String: Any]) -> Data { (try? JSONSerialization.data(withJSONObject: o)) ?? Data("{}".utf8) }
            if path == "/" || path.hasPrefix("/?") {
                type = "text/html; charset=utf-8"
                body = Data(Self.page.utf8)
            } else if path == "/state" {
                body = json(self.onMain { self.state?() } ?? [:])
            } else if path.hasPrefix("/act"), method == "POST" {
                let a = path.components(separatedBy: "a=").dropFirst().first?.components(separatedBy: "&").first ?? ""
                let err: String?? = self.onMain { self.act?(a) }
                var st = self.onMain { self.state?() } ?? [:]
                if let e = err ?? nil { st["msg"] = e }
                body = json(st)
            } else {
                code = 404
                type = "text/plain; charset=utf-8"
                body = Data("không có".utf8)
            }
            var out = Data("HTTP/1.1 \(code) OK\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n".utf8)
            out.append(body)
            c.send(content: out, completion: .contentProcessed { _ in c.cancel() })
        }
    }

    private static let page = #"""
<!DOCTYPE html><html lang="vi"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=1,user-scalable=no">
<meta name="apple-mobile-web-app-capable" content="yes"><title>Bấm điểm</title>
<style>
*{box-sizing:border-box;-webkit-tap-highlight-color:transparent;user-select:none;-webkit-user-select:none}
body{margin:0;background:#0A0D12;color:#fff;font-family:-apple-system,system-ui,Roboto,sans-serif;display:flex;flex-direction:column;min-height:100vh;min-height:100dvh;padding:12px;gap:10px}
.call{text-align:center;font-size:56px;font-weight:800;letter-spacing:2px;line-height:1.05}
.sub{text-align:center;color:#9AA4B2;font-size:15px}
.teams{display:flex;gap:8px}
.team{flex:1;border-radius:14px;padding:10px;border:2px solid #333;text-align:center}
.team .n{font-size:15px;font-weight:700;min-height:2.4em}
.team .s{font-size:40px;font-weight:800}
.team.on{background:rgba(242,201,76,.14)}
.team .tag{font-size:12px;color:#F2C94C;font-weight:700;min-height:1.2em}
button{border:0;border-radius:16px;color:#fff;font-weight:800;font-family:inherit}
.big{flex:1;font-size:26px;min-height:110px;padding:8px}
.win{background:#27AE60}.lose{background:#D9483B}
.big small{display:block;font-size:14px;font-weight:600;opacity:.9;margin-top:4px}
.row{display:flex;gap:10px}
.sm{flex:1;font-size:17px;padding:14px;background:#262B33}
.hint{display:none;background:#5B3A00;border:1px solid #F2C94C;border-radius:12px;padding:10px;font-size:15px}
.msg{text-align:center;color:#F2C94C;min-height:1.2em;font-size:14px}
.off{opacity:.45}
</style></head><body>
<div class="sub" id="names"></div>
<div class="call" id="call">–</div>
<div class="sub" id="who"></div>
<div class="teams"><div class="team" id="t0"><div class="tag"></div><div class="n"></div><div class="s"></div></div>
<div class="team" id="t1"><div class="tag"></div><div class="n"></div><div class="s"></div></div></div>
<div class="hint" id="hint"></div>
<div class="row" style="flex:1"><button class="big win" onclick="go('serve')">ĐỘI GIAO<br>THẮNG PHA<small id="ws">+1 điểm</small></button>
<button class="big lose" onclick="go('recv')">ĐỘI NHẬN<br>THẮNG PHA<small id="ls">đổi giao</small></button></div>
<div class="row"><button class="sm" onclick="go('undo')">↶ Hoàn tác</button><button class="sm" id="ng" onclick="go('game')">▶ Ván mới</button></div>
<div class="msg" id="msg"></div>
<script>
const C=['#27AE60','#D9483B'];let busy=false,st=null;
function $(i){return document.getElementById(i)}
function show(s){if(!s.names)return;if(s.gameWinner==null||s.gameWinner<0)s.gameWinner=null;st=s;
 $('call').textContent=s.call;$('names').textContent='Ván '+(s.games[0]+s.games[1]+(s.gameWinner==null?1:0))+' · thắng ván '+s.games[0]+'–'+s.games[1]+' · tới '+s.target;
 $('who').textContent=s.gameWinner!=null?('🏆 '+s.names[s.gameWinner]+' thắng ván'):('🏓 '+(s.serverName||s.names[s.serving])+' giao · ô '+(s.serverOnRight?'phải':'trái'));
 for(let t=0;t<2;t++){const e=$('t'+t);e.style.borderColor=C[t];e.classList.toggle('on',s.serving==t&&s.gameWinner==null);
  e.querySelector('.n').textContent=s.names[t];e.querySelector('.s').textContent=s.scores[t];
  e.querySelector('.tag').textContent=s.serving==t?('ĐANG GIAO · người '+s.server):''}
 const done=s.gameWinner!=null;document.querySelectorAll('.big').forEach(b=>b.classList.toggle('off',done));
 $('ls').textContent=(s.server==1&&!s.firstServe)?'sang người giao 2':'đổi giao sang đội kia';
 $('ng').classList.toggle('off',!done);
 const h=$('hint');if(s.aiHint){h.style.display='block';h.textContent='🤖 AI nghĩ tỉ số là '+s.aiHint+' — kiểm tra lại'}else h.style.display='none';
 if(s.msg)$('msg').textContent=s.msg}
async function go(a){if(busy)return;if((a=='serve'||a=='recv')&&st&&st.gameWinner!=null)return;
 if(a=='game'&&!(st&&st.gameWinner!=null)&&!confirm('Ván chưa xong — vẫn bắt đầu ván mới?'))return;
 busy=true;$('msg').textContent='';try{const r=await fetch('/act?a='+a,{method:'POST'});show(await r.json());if(navigator.vibrate)navigator.vibrate(30)}
 catch(e){$('msg').textContent='⚠ Không nối được iPad — kiểm tra Wi-Fi'}busy=false}
async function poll(){try{const r=await fetch('/state');show(await r.json());if($('msg').textContent.startsWith('⚠'))$('msg').textContent=''}
 catch(e){$('msg').textContent='⚠ Không nối được iPad — kiểm tra Wi-Fi'}}
poll();setInterval(poll,1500);
</script></body></html>
"""#
}
