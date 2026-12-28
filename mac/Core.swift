import CryptoKit
import dnssd
import Foundation
import Network

enum VolumeKey { case up, down, mute }

/// Decodes the `data1` field of a macOS media-key event.
func decodeMediaKey(_ data1: Int) -> (key: VolumeKey, isDown: Bool, isRepeat: Bool)? {
    let isRepeat = data1 & 1 == 1
    let isDown = (data1 >> 8) & 0xFF == 0x0A
    switch (data1 >> 16) & 0xFFFF {
    case 0: return (.up, isDown, isRepeat)
    case 1: return (.down, isDown, isRepeat)
    case 7: return (.mute, isDown, isRepeat)
    default: return nil
    }
}

/// Tidies a typed pairing code, or returns nil if it cannot be one. See PairingCode.java.
func normalizePairingCode(_ typed: String) -> String? {
    let lookalikes: [Character: Character] = ["O": "0", "I": "1", "L": "1"]
    let code = String(typed.uppercased().filter { !$0.isWhitespace && $0 != "-" }.map { lookalikes[$0] ?? $0 })
    return code.count == 16 && code.allSatisfy("0123456789ABCDEFGHJKMNPQRSTVWXYZ".contains) ? code : nil
}

/// Decides which volume keys go to the R7. A press belongs to one side from key-down to key-up, even if the
/// sound output or the connection changes in between, so neither side sees half a press.
struct KeyRouter {
    private var toR7: [VolumeKey: Bool] = [:]

    mutating func reset() { toR7.removeAll() }

    /// `isRepeat` marks the key-downs macOS sends while a key is held.
    mutating func route(_ key: VolumeKey, isDown: Bool, isRepeat: Bool, r7Active: () -> Bool) -> Bool {
        guard isDown else { return toR7.removeValue(forKey: key) ?? false }
        if isRepeat, let owner = toR7[key] { return owner }
        let owner = r7Active()
        toR7[key] = owner
        return owner
    }
}

func pairingKey(_ code: String) -> SymmetricKey {
    SymmetricKey(data: SHA256.hash(data: Data("R7VOL1 \(code)".utf8)))
}

private func hex<Bytes: Sequence>(_ bytes: Bytes) -> String where Bytes.Element == UInt8 {
    bytes.map { String(format: "%02x", $0) }.joined()
}

func authenticate(_ message: String, _ key: SymmetricKey) -> String {
    hex(HMAC<SHA256>.authenticationCode(for: Data(message.utf8), using: key))
}

/// Finds the R7 helper on the local network, stays connected, and turns key presses into volume changes.
/// The protocol is described in VolumeServer.java. Use from the main queue only.
final class R7Session {
    enum State: Equatable {
        case unpaired
        case denied
        case searching
        case blocked
        case ready(level: Int, max: Int)
    }
    private static let maxStepsPerRequest = 10

    private(set) var state = State.unpaired { didSet { if state != oldValue { onState?(state) } } }
    var onState: ((State) -> Void)?
    /// Called after each key press has been applied, even if the level did not move.
    var onApplied: ((_ level: Int, _ max: Int) -> Void)?

    private var key: SymmetricKey?
    private let retryDelay: TimeInterval
    private let searches: Bool
    private var candidates: [NWEndpoint]
    private var candidate = 0
    private var refusals = 0
    private var searchBlocked = false
    private var browser: NWBrowser?
    private var connection: NWConnection?
    private var buffer = Data()
    private var nonces: String?
    private var sequence = 0
    private var handler: ((_ level: Int, _ max: Int) -> Void)?
    private enum Command { case adjust(Int), mute }
    private var pending: [Command] = []
    private var stopped = true

    /// Pass endpoints to use those instead of searching the network.
    init(endpoints: [NWEndpoint] = [], retryDelay: TimeInterval = 2) {
        searches = endpoints.isEmpty
        candidates = endpoints
        self.retryDelay = retryDelay
    }

    /// Starts, or starts over, with the key of a paired R7.
    func start(key: SymmetricKey) {
        self.key = key
        stopped = false
        refusals = 0
        state = idleState
        if let connection { disconnect(connection) } else { connect() }
        if searches, browser == nil { browse() }
    }

    func stop() {
        stopped = true
        browser?.cancel()
        browser = nil
        connection?.cancel()
    }

    func press(_ key: VolumeKey) {
        guard case .ready(_, let max) = state else { return }
        let step = Swift.max(1, Int((Double(max) / 60).rounded()))
        let limit = Self.maxStepsPerRequest
        switch (key, pending.last) {
        case (.mute, .mute): pending.removeLast()
        case (.mute, _): pending.append(.mute)
        case (_, let last):
            var steps = key == .up ? step : -step
            if case .adjust(let waiting) = last { steps += waiting; pending.removeLast() }
            pending.append(.adjust(Swift.min(limit, Swift.max(-limit, steps))))
        }
        flush()
    }

    private var idleState: State {
        if searchBlocked { return .blocked }
        return refusals > 0 && refusals >= candidates.count ? .denied : .searching
    }

    private func browse() {
        let b = NWBrowser(for: .bonjour(type: "_r7volume._tcp", domain: nil), using: .tcp)
        browser = b
        b.stateUpdateHandler = { [weak self] s in
            guard let self, self.browser === b else { return }
            switch s {
            case .waiting(let error):
                self.searchBlocked = error == .dns(DNSServiceErrorType(kDNSServiceErr_PolicyDenied))
                if self.connection == nil { self.state = self.idleState }
            case .ready:
                self.searchBlocked = false
                if self.connection == nil { self.state = self.idleState }
            case .failed:
                b.cancel()
                DispatchQueue.main.asyncAfter(deadline: .now() + self.retryDelay) { if !self.stopped { self.browse() } }
            default: break
            }
        }
        b.browseResultsChangedHandler = { [weak self] results, _ in
            guard let self, self.browser === b else { return }
            self.candidates = results.map(\.endpoint).sorted { $0.debugDescription < $1.debugDescription }
            self.refusals = 0
            self.connect()
        }
        b.start(queue: .main)
    }

    private func connect() {
        guard !stopped, connection == nil, !candidates.isEmpty else { return }
        let endpoint = candidates[candidate % candidates.count]
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.connectionTimeout = 5
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 10
        tcp.keepaliveInterval = 5
        tcp.keepaliveCount = 3
        let c = NWConnection(to: endpoint, using: NWParameters(tls: nil, tcp: tcp))
        connection = c
        c.stateUpdateHandler = { [weak self] s in
            switch s {
            case .waiting, .failed: self?.disconnect(c)
            default: break
            }
        }
        c.start(queue: .main)
        receive(on: c)
        expireUnlessAnswered(c, sequence: 0, after: 8)
    }

    private func disconnect(_ c: NWConnection, denied: Bool = false) {
        guard connection === c else { return }
        c.cancel()
        // Another R7 may be the paired one, so a failure moves on to the next.
        if case .ready = state {} else { candidate += 1 }
        if denied { refusals += 1 }
        connection = nil; handler = nil; nonces = nil
        buffer.removeAll()
        sequence = 0; pending = []
        state = idleState
        DispatchQueue.main.asyncAfter(deadline: .now() + retryDelay) { [weak self] in self?.connect() }
    }

    private func receive(on c: NWConnection) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] data, _, done, error in
            guard let self, self.connection === c else { return }
            if let data { self.buffer.append(data) }
            while self.connection === c, let nl = self.buffer.firstIndex(of: 0x0A) {
                let line = String(decoding: self.buffer[self.buffer.startIndex..<nl], as: UTF8.self)
                self.buffer.removeSubrange(self.buffer.startIndex...nl)
                self.handle(line, on: c)
            }
            if done || error != nil || self.buffer.count > 4096 { self.disconnect(c) } else { self.receive(on: c) }
        }
    }

    private func handle(_ line: String, on c: NWConnection) {
        let words = line.split(separator: " ")
        guard let nonces, let key else {
            guard words.count == 2, words[0] == "R7VOL1" else { return disconnect(c) }
            self.nonces = "\(words[1]) \(SymmetricKey(size: .bits128).withUnsafeBytes { hex($0) })"
            request("get") { [weak self] in
                self?.refusals = 0
                self?.state = .ready(level: $0, max: $1)
            }
            return
        }
        if words == ["denied"] { return disconnect(c, denied: true) }
        guard words.count == 4, words[1] == "ok", let level = Int(words[2]), let max = Int(words[3]), max > 0, (0...max).contains(level),
              authenticate("S \(nonces) \(sequence) ok \(level) \(max)", key) == words[0], let done = handler
        else { return disconnect(c) }
        handler = nil
        done(level, max)
        flush()
    }

    private func flush() {
        guard handler == nil, case .ready = state, !pending.isEmpty else { return }
        let command: String
        switch pending.removeFirst() {
        case .adjust(0): return flush()
        case .adjust(let steps): command = "adj \(steps)"
        case .mute: command = "mute"
        }
        request(command) { [weak self] level, max in
            self?.state = .ready(level: level, max: max)
            self?.onApplied?(level, max)
        }
    }

    private func request(_ command: String, then: @escaping (Int, Int) -> Void) {
        guard let c = connection, let nonces, let key else { return }
        sequence += 1
        handler = then
        let clientNonce = nonces.split(separator: " ")[1]
        let mac = authenticate("C \(nonces) \(sequence) \(command)", key)
        c.send(content: Data("\(mac) \(clientNonce) \(sequence) \(command)\n".utf8), completion: .idempotent)
        expireUnlessAnswered(c, sequence: sequence, after: 3)
    }

    private func expireUnlessAnswered(_ c: NWConnection, sequence id: Int, after delay: TimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.connection === c, self.sequence == id, self.nonces == nil || self.handler != nil else { return }
            self.disconnect(c)
        }
    }
}
