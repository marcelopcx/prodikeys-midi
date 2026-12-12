import Foundation
import Darwin

/// Cliente UDP local que recibe paquetes USB en crudo desde `prodikeys-usb-helper`
/// (puerto 41901) y le envía comandos de control/LED/cierre (puerto 41902).
final class USBBridgeClient {
    static let listenPort: UInt16 = 41901
    static let commandPort: UInt16 = 41902

    var onConnectionChanged: ((Bool, UInt8) -> Void)?
    var onInterface1Packet: (([UInt8]) -> Void)?
    var onInterface0Packet: (([UInt8]) -> Void)?
    var onLog: ((String) -> Void)?

    private var rxSocket: Int32 = -1
    private var txSocket: Int32 = -1
    private var readSource: DispatchSourceRead?
    private let ioQueue = DispatchQueue(label: "me.marcelopcx.prodikeys.udp", qos: .userInteractive)
    private var watchdogTimer: DispatchSourceTimer?
    private var lastHeartbeat: Date = .distantPast

    private(set) var isConnected = false
    private(set) var captureMode: UInt8 = 0

    func start() {
        txSocket = socket(AF_INET, SOCK_DGRAM, 0)

        let sock = socket(AF_INET, SOCK_DGRAM, 0)
        guard sock >= 0 else {
            onLog?("Error creando socket UDP receptor")
            return
        }

        var yes: Int32 = 1
        setsockopt(sock, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        let flags = fcntl(sock, F_GETFL, 0)
        _ = fcntl(sock, F_SETFL, flags | O_NONBLOCK)

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = Self.listenPort.bigEndian
        addr.sin_addr = in_addr(s_addr: UInt32(INADDR_LOOPBACK).bigEndian)

        let bindResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                bind(sock, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0 else {
            onLog?("Error enlazando UDP 127.0.0.1:\(Self.listenPort) (errno=\(errno))")
            close(sock)
            return
        }

        rxSocket = sock
        let source = DispatchSource.makeReadSource(fileDescriptor: sock, queue: ioQueue)
        source.setEventHandler { [weak self] in
            self?.drainSocket()
        }
        source.setCancelHandler {
            close(sock)
        }
        source.resume()
        readSource = source

        let timer = DispatchSource.makeTimerSource(queue: ioQueue)
        timer.schedule(deadline: .now() + 2, repeating: 2)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            if self.isConnected && Date().timeIntervalSince(self.lastHeartbeat) > 6.0 {
                self.isConnected = false
                self.captureMode = 0
                self.onLog?("Se perdió la conexión con prodikeys-usb-helper")
                self.onConnectionChanged?(false, 0)
            }
        }
        timer.resume()
        watchdogTimer = timer

        onLog?("Escuchando paquetes USB en 127.0.0.1:\(Self.listenPort)")
    }

    func stop() {
        watchdogTimer?.cancel()
        watchdogTimer = nil
        readSource?.cancel()
        readSource = nil
        rxSocket = -1
        if txSocket >= 0 {
            close(txSocket)
            txSocket = -1
        }
        isConnected = false
        captureMode = 0
    }

    func sendOutputReport6(_ state: UInt8) {
        sendCommand([0x01, state])
    }

    func sendKeyboardLEDs(_ mask: UInt8) {
        sendCommand([0x02, mask])
    }

    func requestHelperShutdown() {
        sendCommand([0xFF])
    }

    private func sendCommand(_ bytes: [UInt8]) {
        guard txSocket >= 0, !bytes.isEmpty else { return }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = Self.commandPort.bigEndian
        addr.sin_addr = in_addr(s_addr: UInt32(INADDR_LOOPBACK).bigEndian)

        bytes.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            withUnsafePointer(to: &addr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    _ = sendto(txSocket, base, raw.count, 0, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
    }

    private func drainSocket() {
        var buffer = [UInt8](repeating: 0, count: 520)
        while true {
            let n = recv(rxSocket, &buffer, buffer.count, 0)
            if n <= 0 { break }
            let tag = buffer[0]
            let payload = n > 1 ? Array(buffer[1..<n]) : []

            switch tag {
            case 0xFE:
                lastHeartbeat = Date()
                let mode = payload.first ?? 2
                if !isConnected || captureMode != mode {
                    isConnected = true
                    captureMode = mode
                    onLog?("Helper USB conectado (modo \(mode == 1 ? "solo Interface 1" : "dispositivo completo"))")
                    onConnectionChanged?(true, mode)
                }
            case 0xFF:
                if isConnected {
                    isConnected = false
                    captureMode = 0
                    onLog?("Helper USB desconectado limpiamente")
                    onConnectionChanged?(false, 0)
                }
            case 0x01:
                lastHeartbeat = Date()
                if !isConnected {
                    isConnected = true
                    captureMode = 2
                    onConnectionChanged?(true, 2)
                }
                onInterface1Packet?(payload)
            case 0x00:
                lastHeartbeat = Date()
                onInterface0Packet?(payload)
            default:
                break
            }
        }
    }
}
