import CryptoKit
import Foundation
import Network

var failures = 0
func check(_ name: String, _ ok: Bool) { print(ok ? "PASS" : "FAIL", name); if !ok { failures += 1 } }
@discardableResult func wait(_ seconds: Double = 6, until done: () -> Bool) -> Bool {
    let end = Date().addingTimeInterval(seconds)
    while !done() && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
    return done()
}
let classes = CommandLine.arguments[1]
let goodCode = "7K3MQ9XTB2WHZ5RD"

final class Rig {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private(set) var port = 0
    private var server = Process()
    private var input = Pipe()
    var s: R7Session!
    init(vol: Int = 40, max: Int = 120, code: String = goodCode, decoys: [NWEndpoint] = []) {
        try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        set("vol", "\(vol)"); set("max", "\(max)")
        serve()
        s = R7Session(endpoints: decoys + [address], retryDelay: 0.1)
        s.start(key: pairingKey(code))
    }
    func serve() {
        server = Process(); input = Pipe()
        let out = Pipe()
        server.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        server.arguments = ["java", "-Xshare:auto", "-cp", classes, "io.github.myusuf3.r7volume.helper.TestServer", dir.path, goodCode, "\(port)"]
        server.standardInput = input; server.standardOutput = out
        try! server.run()
        port = Int(String(decoding: out.fileHandleForReading.availableData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))!
    }
    var address: NWEndpoint { .hostPort(host: "127.0.0.1", port: .init(rawValue: UInt16(port))!) }
    /// Stops the server but leaves its process running, as when Android ends the service.
    func stopServer() { input.fileHandleForWriting.write(Data("s".utf8)) }
    func kill() { server.terminate(); server.waitUntilExit() }
    func set(_ f: String, _ v: String) { try! (v + "\n").write(to: dir.appendingPathComponent(f), atomically: true, encoding: .utf8) }
    var vol: Int { (try? String(contentsOf: dir.appendingPathComponent("vol"), encoding: .utf8)).flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) } ?? -1 }
    var isReady: Bool { if case .ready = s.state { return true }; return false }
    /// Sends raw lines, substituting NONCE, and returns everything the server says before it closes or goes quiet.
    func raw(_ lines: (String) -> [String]) -> String {
        let c = NWConnection(host: "127.0.0.1", port: .init(rawValue: UInt16(port))!, using: .tcp)
        var got = "", closed = false
        func read() { c.receive(minimumIncompleteLength: 1, maximumLength: 4096) { d, _, done, e in
            if let d { got += String(decoding: d, as: UTF8.self) }
            if done || e != nil { closed = true } else { read() } } }
        c.start(queue: .main); read(); wait { got.contains("\n") }
        let nonce = got.split(whereSeparator: \.isWhitespace)[1]; got = ""
        for l in lines(String(nonce)) { c.send(content: Data((l + "\n").utf8), completion: .idempotent) }
        wait(1) { closed }; c.cancel()
        return got + (closed ? "[closed]" : "[open]")
    }
    deinit { s.stop(); kill(); try? FileManager.default.removeItem(at: dir) }
}
func signed(_ nonce: String, _ body: String) -> String {
    authenticate("C \(nonce) cc \(body)", pairingKey(goodCode)) + " cc " + body
}
/// A device that greets like a helper and then answers every request with `reply`.
final class Impostor {
    let listener = try! NWListener(using: .tcp, on: .any)
    var connections: [NWConnection] = []
    init(reply: String) {
        listener.newConnectionHandler = { [weak self] c in
            self?.connections.append(c)
            c.start(queue: .main)
            c.send(content: Data("R7VOL1 00\n".utf8), completion: .idempotent)
            func read() { c.receive(minimumIncompleteLength: 1, maximumLength: 4096) { d, _, done, e in
                if d != nil { c.send(content: Data((reply + "\n").utf8), completion: .idempotent) }
                if !done, e == nil { read() } } }
            read()
        }
        listener.start(queue: .main)
        wait { (self.listener.port?.rawValue ?? 0) != 0 }
    }
    var address: NWEndpoint { .hostPort(host: "127.0.0.1", port: listener.port!) }
    deinit { listener.cancel() }
}

// Each group runs in its own process so the slow ones overlap; build.sh passes the number.
let groups: [() -> Void] = [
    {
        check("decodes volume up press", decodeMediaKey(0x0000_0A00).map { $0.key == .up && $0.isDown } == true)
        check("decodes volume down release", decodeMediaKey(0x0001_0B00).map { $0.key == .down && !$0.isDown } == true)
        check("decodes mute", decodeMediaKey(0x0007_0A00)?.key == .mute)
        check("ignores play/pause", decodeMediaKey(0x0010_0A00) == nil)
        check("tells held keys apart", decodeMediaKey(0x0000_0A01)?.isRepeat == true && decodeMediaKey(0x0000_0A00)?.isRepeat == false)
        do {
            var k = KeyRouter()
            let started = k.route(.up, isDown: true, isRepeat: false) { true }
            let held = k.route(.up, isDown: true, isRepeat: true) { false }, released = k.route(.up, isDown: false, isRepeat: false) { false }
            check("a press that began on the R7 ends there", started && held && released)
            let other = k.route(.down, isDown: true, isRepeat: false) { false }
            let otherHeld = k.route(.down, isDown: true, isRepeat: true) { true }, otherUp = k.route(.down, isDown: false, isRepeat: false) { true }
            check("a press that began on the Mac ends there", !other && !otherHeld && !otherUp)
            check("a release with no press is left alone", !k.route(.mute, isDown: false, isRepeat: false) { true })
        }
        check("accepts a code typed loosely", normalizePairingCode(" 7k3m-q9xt b2wh-z5rd\n") == goodCode)
        check("reads lookalike letters as digits", normalizePairingCode("oil0-0000-0000-0000") == "0110000000000000")
        check("rejects an incomplete or impossible code", normalizePairingCode("7K3M") == nil && normalizePairingCode("UUUU-UUUU-UUUU-UUUU") == nil)
        check("does nothing before pairing", { let s = R7Session(); s.press(.up); return s.state == .unpaired }())
    },
    {
        let r = Rig()
        check("connects and reads the level", wait { r.s.state == .ready(level: 40, max: 120) })
        r.s.press(.up); check("up raises by one step (2 of 120)", wait { r.s.state == .ready(level: 42, max: 120) } && r.vol == 42)
        r.s.press(.down); check("down lowers by one step", wait { r.s.state == .ready(level: 40, max: 120) })
        r.s.press(.mute); check("mute", wait { r.s.state == .ready(level: 0, max: 120) })
        r.s.press(.mute); check("unmute restores the level", wait { r.s.state == .ready(level: 40, max: 120) })
        r.set("vol", "60"); r.s.press(.up); check("follows changes made on the R7 itself", wait { r.s.state == .ready(level: 62, max: 120) })
        var times: [Double] = []
        for _ in 0..<20 { let t = Date(); var done = false; r.s.onApplied = { _, _ in done = true }; r.s.press(.down); wait { done }; times.append(Date().timeIntervalSince(t)) }
        check("answers quickly (median \(Int(times.sorted()[10] * 1000)) ms on this Mac)", times.sorted()[10] < 0.05)
        r.kill(); check("notices the R7 going away", wait { r.s.state == .searching })
        r.serve(); check("reconnects by itself", wait { r.isReady })
        let v = r.vol; r.s.press(.up); check("works after reconnecting", wait { r.vol == v + 2 })
    },
    {
        let r = Rig(); wait { r.isReady }
        r.set("slow", ""); for _ in 0..<50 { r.s.press(.up) }
        wait { r.s.state == .ready(level: 52, max: 120) }; wait(0.5) { false }
        check("a fast spin is capped, not queued up", r.vol == 52)
        r.set("hang", ""); r.s.press(.down); check("drops a stalled connection", wait { r.s.state == .searching })
        check("recovers from the stall", wait(8) { r.isReady })
    },
    {
        let r = Rig(vol: 119); wait { r.isReady }
        r.s.press(.up); check("stops at maximum", wait { r.s.state == .ready(level: 120, max: 120) })
    },
    {
        let r = Rig(vol: 5, max: 15); wait { r.isReady }
        r.s.press(.up); check("coarse scale moves one at a time", wait { r.s.state == .ready(level: 6, max: 15) })
    },
    {
        let r = Rig(code: "0000000000000000")
        check("reports a wrong code", wait { r.s.state == .denied })
        r.s.press(.up); wait(0.5) { r.isReady }; check("a wrong code changes nothing", !r.isReady && r.vol == 40)
        r.s.start(key: pairingKey(goodCode)); check("connects once the code is corrected", wait { r.isReady })
        r.s.stop()
        check("unsigned commands are refused", r.raw { _ in ["0000 cc 1 adj 5"] } == "denied\n[closed]" && r.vol == 40)
        check("a replayed command is refused", r.raw { n in [signed(n, "1 adj 1"), signed(n, "1 adj 1")] } .hasSuffix(" ok 41 120\n[closed]") && r.vol == 41)
        check("a command from another connection is refused", r.raw { _ in [signed("00", "1 adj 1")] } == "denied\n[closed]" && r.vol == 41)
        check("oversized steps are refused", r.raw { n in [signed(n, "1 adj 99")] } == "[closed]" && r.vol == 41)
        check("overlong lines are refused", r.raw { _ in [String(repeating: "a", count: 500)] }.hasSuffix("[closed]"))
    },
    {
        let fake = Impostor(reply: "0000 ok 50 120"), r = Rig(decoys: [fake.address])
        check("ignores an impostor and finds the real R7", wait { r.s.state == .ready(level: 40, max: 120) })
        let alone = R7Session(endpoints: [fake.address], retryDelay: 0.1); alone.start(key: pairingKey(goodCode))
        wait(1) { if case .ready = alone.state { return true }; return false }
        check("never trusts an impostor", alone.state == .searching); alone.stop()
    },
    {
        let other = Impostor(reply: "denied"), r = Rig(decoys: [other.address])
        check("tries the next R7 when one refuses", wait { r.isReady })
    },
    {
        let r = Rig(); wait { r.isReady }
        r.set("slow", ""); r.s.press(.up); r.s.press(.up); r.s.press(.mute)
        wait { r.vol == 0 }; wait(0.5) { false }
        check("a mute after turning the dial stays muted", r.vol == 0)
    },
    {
        let r = Rig(); wait { r.isReady }
        var idle: [NWConnection] = []
        for _ in 0..<30 { let c = NWConnection(to: r.address, using: .tcp); c.start(queue: .main); idle.append(c) }
        wait(0.5) { false }
        r.s.press(.up); check("idle strangers do not disturb a paired Mac", wait { r.vol == 42 })
        let second = R7Session(endpoints: [r.address], retryDelay: 0.1); second.start(key: pairingKey(goodCode))
        check("idle strangers cannot block a new connection", wait { if case .ready = second.state { return true }; return false })
        second.stop(); idle.forEach { $0.cancel() }
        var closed = false
        let slow = NWConnection(to: r.address, using: .tcp); slow.start(queue: .main)
        func read() { slow.receive(minimumIncompleteLength: 1, maximumLength: 99) { _, _, done, e in if done || e != nil { closed = true } else { read() } } }
        read()
        let began = Date()
        while !closed, Date().timeIntervalSince(began) < 9 { slow.send(content: Data("a".utf8), completion: .idempotent); wait(0.4) { closed } }
        check("a stranger sending slowly is cut off", closed && Date().timeIntervalSince(began) < 7)
        r.stopServer(); check("stopping the helper ends open sessions", wait(2) { r.s.state != .ready(level: 42, max: 120) })
    },
]
if CommandLine.arguments[2] == "count" { print(groups.count); exit(0) }
groups[Int(CommandLine.arguments[2])!]()
exit(failures == 0 ? 0 : 1)
