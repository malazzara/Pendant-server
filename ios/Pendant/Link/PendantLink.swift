@preconcurrency import CoreBluetooth
import CryptoKit
import Foundation
import Network
import UIKit

/// The Bluetooth link to the pendant. The phone is the pendant's way to the internet: it finds
/// the pendant, both sides prove they know the device token, and then the pendant's requests
/// come through here, encrypted, and go on to the server over HTTPS. While linked, the pendant
/// turns its Wi-Fi off to save battery. Protocol: docs/BLUETOOTH.md.
///
/// Everything here runs on one serial queue; `LinkStatus` mirrors the state for the UI.
final class PendantLink: NSObject, @unchecked Sendable {
    static let shared = PendantLink()

    nonisolated(unsafe) static let serviceID = CBUUID(string: "7a3c0001-5e8b-4e0c-9d3b-2f1a6c4d8e10")
    nonisolated(unsafe) static let rxID = CBUUID(string: "7a3c0002-5e8b-4e0c-9d3b-2f1a6c4d8e10")   // we write here
    nonisolated(unsafe) static let txID = CBUUID(string: "7a3c0003-5e8b-4e0c-9d3b-2f1a6c4d8e10")   // the pendant notifies here
    private static let knownKey = "pendantPeripheralID"
    static let enabledKey = "bluetoothLinkEnabled"

    private let queue = DispatchQueue(label: "com.lazzara.pendant.link")
    private var central: CBCentralManager?
    private var pairing: Pairing?
    private var enabled = false            // false after stop(): don't reconnect
    private var peripheral: CBPeripheral?
    private var rx: CBCharacteristic?
    private var rejected: Set<UUID> = []   // pendants that don't know our token (someone else's)
    private var strikes: [UUID: Int] = [:] // failed proofs, so one glitch doesn't reject our own pendant

    // handshake + encryption
    private var nonceA = Data()
    private var key: SymmetricKey?
    private var linked = false
    private var helloAt: DispatchTime?
    private var txCounter: UInt64 = 0
    private var rxCounter: UInt64 = 0
    private var outbox: [Data] = []

    // the tunnels: connections to the server for the pendant (a check-in and a question can
    // run at the same time)
    private final class Tunnel: @unchecked Sendable {   // only touched on `queue`
        let id: UInt8
        let conn: NWConnection
        var downstream = Data()       // from the server, waiting to go to the pendant
        var sentBytes: UInt32 = 0     // sent to the pendant
        var ackedBytes: UInt32 = 0    // the pendant says it has read this many
        var serverDone = false
        var receiving = false
        init(id: UInt8, conn: NWConnection) { self.id = id; self.conn = conn }
    }
    private var tunnels: [UInt8: Tunnel] = [:]
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    private static let window: UInt32 = 32 * 1024

    // MARK: start and stop

    /// Call at launch (including when iOS relaunches the app for Bluetooth) once paired.
    func start(pairing: Pairing) {
        queue.async {
            let newToken = self.pairing?.token != pairing.token
            self.pairing = pairing
            guard UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true else { return }
            self.enabled = true
            if newToken {   // paired again: everything we knew about pendants may be wrong now
                self.rejected = []
                self.strikes = [:]
                if let p = self.peripheral, self.linked || p.state != .disconnected {
                    self.central?.cancelPeripheralConnection(p)   // reconnects and says hello with the new token
                }
            }
            if self.central == nil {
                self.central = CBCentralManager(delegate: self, queue: self.queue, options: [
                    CBCentralManagerOptionRestoreIdentifierKey: "pendant-central",
                    CBCentralManagerOptionShowPowerAlertKey: false,
                ])
            } else if self.central?.state == .poweredOn {
                self.findPendant()
            }
        }
    }

    func stop() {
        queue.async { self.stopNow() }
    }

    /// Forget the pendant (after unpairing): stop and drop the remembered device.
    func forget() {
        queue.async {
            self.stopNow()
            self.pairing = nil
            UserDefaults.standard.removeObject(forKey: Self.knownKey)
        }
    }

    private func stopNow() {
        enabled = false
        closeAllTunnels()
        if let p = peripheral { central?.cancelPeripheralConnection(p) }
        central?.stopScan()
        reset()
        peripheral = nil
        publish(.off)
    }

    /// Tell the pendant something changed (a timer was set, find my pendant...) so it checks now
    /// instead of at its next check-in.
    func nudge() {
        queue.async { if self.linked { self.sendSealed(Data([UInt8(ascii: "n")])) } }
    }

    // MARK: finding and connecting

    private func findPendant() {
        guard enabled, pairing != nil, let central, central.state == .poweredOn, peripheral == nil else { return }
        if let id = UserDefaults.standard.string(forKey: Self.knownKey).flatMap(UUID.init), !rejected.contains(id),
           let known = central.retrievePeripherals(withIdentifiers: [id]).first {
            connect(known)   // a pending connect never times out: iOS links as soon as it's in range
            return
        }
        if let connected = central.retrieveConnectedPeripherals(withServices: [Self.serviceID])
            .first(where: { !rejected.contains($0.identifier) }) {
            connect(connected)
            return
        }
        publish(.searching)
        central.scanForPeripherals(withServices: [Self.serviceID])
    }

    private func connect(_ p: CBPeripheral) {
        peripheral = p
        p.delegate = self
        publish(.connecting)
        central?.connect(p)
    }

    private func reset() {
        rx = nil
        key = nil
        linked = false
        helloAt = nil
        txCounter = 0
        rxCounter = 0
        outbox = []
    }

    // MARK: handshake

    private func sayHello(_ p: CBPeripheral) {
        var n = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, 16, &n)
        nonceA = Data(n)
        key = nil
        linked = false
        writeRaw(Data([0x00, UInt8(ascii: "h")]) + nonceA)
        // If the pendant doesn't finish the handshake in time, hang up and try again.
        let started = DispatchTime.now()
        helloAt = started
        queue.asyncAfter(deadline: started + 12) { [weak self, weak p] in
            guard let self, let p, p === self.peripheral, self.helloAt == started, !self.linked else { return }
            self.central?.cancelPeripheralConnection(p)
        }
    }

    private func mac(_ label: String, nonceB: Data) -> Data? {
        guard let token = pairing?.token else { return nil }
        let code = HMAC<SHA256>.authenticationCode(for: Data(label.utf8) + nonceA + nonceB,
                                                   using: SymmetricKey(data: Data(token.utf8)))
        return Data(code)
    }

    private func handlePlain(_ m: Data) {
        // 'H' + the pendant's random number (16) + its proof (32)
        guard m.count == 49, m.first == UInt8(ascii: "H"), let p = peripheral, helloAt != nil, key == nil else { return }
        let nonceB = m.subdata(in: 1..<17)
        let proof = m.subdata(in: 17..<49)
        guard let want = mac("pendant-ble-1 P", nonceB: nonceB), want == proof else {
            // Not our pendant (or a different token). Our own pendant gets a second chance.
            let known = UserDefaults.standard.string(forKey: Self.knownKey) == p.identifier.uuidString
            strikes[p.identifier, default: 0] += 1
            if !known || strikes[p.identifier, default: 0] >= 2 {
                rejected.insert(p.identifier)
                if known { UserDefaults.standard.removeObject(forKey: Self.knownKey) }
            }
            central?.cancelPeripheralConnection(p)
            return
        }
        guard let mine = mac("pendant-ble-1 A", nonceB: nonceB),
              let k = mac("pendant-ble-1 K", nonceB: nonceB) else { return }
        strikes[p.identifier] = nil
        key = SymmetricKey(data: k)
        txCounter = 0
        rxCounter = 0
        writeRaw(Data([0x00, UInt8(ascii: "a")]) + mine)
        // linked once the pendant's sealed welcome ('W') arrives
    }

    // MARK: encryption

    private func nonce(_ dir: UInt8, _ counter: UInt64) -> AES.GCM.Nonce {
        var b = [UInt8](repeating: 0, count: 12)
        b[0] = dir   // 1 = phone to pendant, 2 = pendant to phone
        for i in 0..<8 { b[4 + i] = UInt8(truncatingIfNeeded: counter >> (8 * UInt64(i))) }
        return try! AES.GCM.Nonce(data: b)
    }

    private func sendSealed(_ inner: Data) {
        guard let key else { return }
        guard let box = try? AES.GCM.seal(inner, using: key, nonce: nonce(1, txCounter)) else { return }
        txCounter += 1
        writeRaw(Data([0x01]) + box.ciphertext + box.tag)
    }

    private func open(_ wire: Data) -> Data? {
        guard let key, wire.count > 17 else { return nil }
        let body = wire.subdata(in: 1..<(wire.count - 16))
        let tag = wire.subdata(in: (wire.count - 16)..<wire.count)
        guard let box = try? AES.GCM.SealedBox(nonce: nonce(2, rxCounter), ciphertext: body, tag: tag),
              let inner = try? AES.GCM.open(box, using: key) else { return nil }
        rxCounter += 1
        return inner
    }

    // MARK: writing (queued, so we never outrun the radio)

    private var innerMax: Int {
        guard let p = peripheral else { return 0 }
        return p.maximumWriteValueLength(for: .withoutResponse) - 1 - 16
    }

    private func writeRaw(_ wire: Data) {
        outbox.append(wire)
        drain()
    }

    private func drain() {
        guard let p = peripheral, let rx else { return }
        while !outbox.isEmpty && p.canSendWriteWithoutResponse {
            p.writeValue(outbox.removeFirst(), for: rx, type: .withoutResponse)
        }
    }

    // MARK: messages from the pendant

    private func handleInner(_ m: Data) {
        guard let type = m.first else { return }
        let id = m.count > 1 ? m[m.startIndex + 1] : 0
        switch type {
        case UInt8(ascii: "W"):   // welcome: linked
            linked = true
            helloAt = nil
            if let p = peripheral { UserDefaults.standard.set(p.identifier.uuidString, forKey: Self.knownKey) }
            let build = String(decoding: m.dropFirst(), as: UTF8.self)
            publish(.linked(build: build))
        case UInt8(ascii: "O"):   // open a connection to the server
            openTunnel(id)
        case UInt8(ascii: "D"):   // bytes for the server
            guard let t = tunnels[id] else { return }
            t.conn.send(content: m.dropFirst(2), completion: .contentProcessed { _ in })
        case UInt8(ascii: "C"):   // the pendant is done with this connection
            closeTunnel(id)
        case UInt8(ascii: "K"):   // the pendant has read this many bytes: send more
            guard let t = tunnels[id], m.count >= 6 else { return }
            let b = [UInt8](m.dropFirst(2).prefix(4))
            t.ackedBytes = UInt32(b[0]) | UInt32(b[1]) << 8 | UInt32(b[2]) << 16 | UInt32(b[3]) << 24
            pump()
        default:
            break
        }
    }

    // MARK: the tunnels

    private func openTunnel(_ id: UInt8) {
        closeTunnel(id)
        guard let url = pairing?.url, let host = url.host() else {
            sendSealed(Data([UInt8(ascii: "o"), id, 0]))
            return
        }
        let secure = url.scheme != "http"
        let port = NWEndpoint.Port(rawValue: UInt16(url.port ?? (secure ? 443 : 80))) ?? .https
        let c = NWConnection(host: NWEndpoint.Host(host), port: port, using: secure ? .tls : .tcp)
        let t = Tunnel(id: id, conn: c)
        tunnels[id] = t
        beginBackgroundTime()
        c.stateUpdateHandler = { [weak self, weak t] state in
            guard let self, let t, self.tunnels[t.id] === t else { return }
            switch state {
            case .ready:
                self.sendSealed(Data([UInt8(ascii: "o"), id, 1]))
                self.receive(t)
            case .failed, .cancelled:
                t.serverDone = true
                self.pump()
            case .waiting:
                // No internet right now. Give up rather than leave the pendant hanging.
                self.sendSealed(Data([UInt8(ascii: "o"), id, 0]))
                self.closeTunnel(id)
            default:
                break
            }
        }
        c.start(queue: queue)
    }

    private func receive(_ t: Tunnel) {
        guard !t.receiving, !t.serverDone, t.downstream.count < 64 * 1024, tunnels[t.id] === t else { return }
        t.receiving = true
        t.conn.receive(minimumIncompleteLength: 1, maximumLength: 16 * 1024) { [weak self, weak t] data, _, complete, error in
            guard let self, let t, self.tunnels[t.id] === t else { return }
            t.receiving = false
            if let data, !data.isEmpty { t.downstream.append(data) }
            if complete || error != nil { t.serverDone = true }
            self.pump()
        }
    }

    /// Send what the server sent, as fast as the pendant has room for it (it gives credits).
    private func pump() {
        guard linked else { return }
        let chunk = innerMax - 2
        guard chunk > 0 else { return }
        for t in tunnels.values.sorted(by: { $0.id < $1.id }) {
            while !t.downstream.isEmpty && t.sentBytes &- t.ackedBytes < Self.window && outbox.count < 8 {
                let n = min(chunk, t.downstream.count)
                sendSealed(Data([UInt8(ascii: "d"), t.id]) + t.downstream.prefix(n))
                t.downstream.removeFirst(n)
                t.sentBytes &+= UInt32(n)
            }
            if t.downstream.isEmpty && t.serverDone {
                sendSealed(Data([UInt8(ascii: "c"), t.id]))   // after the last 'd': the outbox keeps the order
                closeTunnel(t.id)
            } else {
                receive(t)
            }
        }
    }

    private func closeTunnel(_ id: UInt8) {
        guard let t = tunnels.removeValue(forKey: id) else { return }
        t.conn.stateUpdateHandler = nil
        t.conn.cancel()
        if tunnels.isEmpty { endBackgroundTime() }
    }

    private func closeAllTunnels() {
        for id in Array(tunnels.keys) { closeTunnel(id) }
    }

    // A request can take a while (the server thinks, then speaks). Ask iOS for time to finish
    // it if the app is in the background.
    private func beginBackgroundTime() {
        DispatchQueue.main.async {
            guard self.backgroundTask == .invalid else { return }
            self.backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "pendant-request") { [weak self] in
                // Out of time: end now (iOS requires it here), and drop what's in flight.
                guard let self else { return }
                UIApplication.shared.endBackgroundTask(self.backgroundTask)
                self.backgroundTask = .invalid
                self.queue.async { self.closeAllTunnels() }
            }
        }
    }

    private func endBackgroundTime() {
        DispatchQueue.main.async {
            guard self.backgroundTask != .invalid else { return }
            UIApplication.shared.endBackgroundTask(self.backgroundTask)
            self.backgroundTask = .invalid
        }
    }

    // MARK: status for the UI

    private func publish(_ state: LinkStatus.State) {
        Task { @MainActor in LinkStatus.shared.state = state }
    }
}

// MARK: - Bluetooth callbacks (all on `queue`)

extension PendantLink: CBCentralManagerDelegate, CBPeripheralDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            if let p = peripheral, enabled {   // restored by iOS: carry on with it
                if p.state == .connected { reset(); p.discoverServices([Self.serviceID]) } else { connect(p) }
            } else {
                findPendant()
            }
        case .poweredOff:
            closeAllTunnels()
            reset()
            peripheral = nil
            publish(.bluetoothOff)
        case .unauthorized: publish(.notAllowed)
        default: break
        }
    }

    func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        // iOS relaunched the app for the pendant: pick the connection back up.
        if let p = (dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral])?.first {
            peripheral = p
            p.delegate = self
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover p: CBPeripheral,
                        advertisementData: [String: Any], rssi: NSNumber) {
        guard enabled, peripheral == nil, !rejected.contains(p.identifier) else { return }
        central.stopScan()
        connect(p)
    }

    func centralManager(_ central: CBCentralManager, didConnect p: CBPeripheral) {
        guard enabled, p === peripheral else { central.cancelPeripheralConnection(p); return }
        reset()
        publish(.connecting)
        p.discoverServices([Self.serviceID])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) {
        guard enabled, p === peripheral else { return }
        queue.asyncAfter(deadline: .now() + 2) { [weak self] in   // try again; iOS waits until it's in range
            guard let self, self.enabled, p === self.peripheral else { return }
            central.connect(p)
        }
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) {
        guard p === peripheral else { return }
        closeAllTunnels()
        reset()
        guard enabled else { return }
        if rejected.contains(p.identifier) {
            peripheral = nil
            findPendant()
            return
        }
        publish(.connecting)
        central.connect(p)   // reconnect when it comes back in range, even in the background
    }

    func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        guard let svc = p.services?.first(where: { $0.uuid == Self.serviceID }) else { return }
        p.discoverCharacteristics([Self.rxID, Self.txID], for: svc)
    }

    func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor svc: CBService, error: Error?) {
        rx = svc.characteristics?.first { $0.uuid == Self.rxID }
        if let tx = svc.characteristics?.first(where: { $0.uuid == Self.txID }) {
            if tx.isNotifying { sayHello(p) } else { p.setNotifyValue(true, for: tx) }
        }
    }

    func peripheral(_ p: CBPeripheral, didUpdateNotificationStateFor c: CBCharacteristic, error: Error?) {
        if c.uuid == Self.txID, c.isNotifying { sayHello(p) }
    }

    func peripheral(_ p: CBPeripheral, didUpdateValueFor c: CBCharacteristic, error: Error?) {
        guard c.uuid == Self.txID, let wire = c.value, let kind = wire.first else { return }
        if kind == 0x00 {
            handlePlain(Data(wire.dropFirst()))
        } else if kind == 0x01 {
            guard key != nil else { return }   // left over from before our hello: ignore
            guard let inner = open(wire) else {
                central?.cancelPeripheralConnection(p)   // failed its check: start over
                return
            }
            handleInner(inner)
        }
    }

    func peripheralIsReady(toSendWriteWithoutResponse p: CBPeripheral) {
        drain()
        pump()
    }
}

/// The link's state for the screens.
@MainActor @Observable
final class LinkStatus {
    static let shared = LinkStatus()

    enum State: Equatable {
        case off, searching, connecting, bluetoothOff, notAllowed
        case linked(build: String)
    }

    var state: State = .off

    var isLinked: Bool { if case .linked = state { true } else { false } }

    var title: String {
        switch state {
        case .off: "Off"
        case .searching: "Looking for the pendant"
        case .connecting: "Connecting"
        case .bluetoothOff: "Bluetooth is off"
        case .notAllowed: "Not allowed"
        case .linked: "Connected"
        }
    }
}
