import Foundation
import AppKit
import CoreGraphics
import ApplicationServices

/// Reenvía pulsaciones QWERTY de la Interface 0 (reporte HID Boot Keyboard de 8 bytes)
/// y teclas multimedia de Report 1 hacia macOS mediante CGEvent, incluyendo repetición
/// automática de teclas (mantener Borrar/flechas) y LED de Bloq Mayús, para que el
/// teclado convencional y el piano MIDI funcionen a la vez.
final class QWERTYForwarder {
    var enabled: Bool = true
    var onLog: ((String) -> Void)?
    var onKeyboardLEDsChanged: ((UInt8) -> Void)?

    private let queue = DispatchQueue(label: "me.marcelopcx.prodikeys.qwerty", qos: .userInteractive)
    private var lastModifiers: UInt8 = 0
    private var lastKeys: Set<UInt8> = []
    private var capsLockOn: Bool = false
    private var warnedAccessibility = false
    private var repeatTimer: DispatchSourceTimer?
    private var repeatingHIDCode: UInt8?
    private let eventSource = CGEventSource(stateID: .hidSystemState)

    var hasAccessibilityPermission: Bool {
        AXIsProcessTrusted()
    }

    func requestAccessibilityPermission() {
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(opts)
    }

    func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    func handleBootKeyboardReport(_ report: [UInt8]) {
        queue.async { [weak self] in
            self?.processBootReport(report)
        }
    }

    private func processBootReport(_ report: [UInt8]) {
        guard enabled, report.count >= 8 else { return }
        guard AXIsProcessTrusted() else {
            if !warnedAccessibility {
                warnedAccessibility = true
                onLog?("QWERTY: falta permiso de Accesibilidad para escribir simultáneamente.")
            }
            return
        }
        warnedAccessibility = false

        // Procesar en bloques de 8 bytes por robustez
        var offset = 0
        while offset + 8 <= report.count {
            let slice = Array(report[offset..<(offset + 8)])
            processSingle8ByteReport(slice)
            offset += 8
        }
    }

    private func processSingle8ByteReport(_ report: [UInt8]) {
        // Ignorar rollover error (0x01)
        if report[2] == 0x01 { return }

        let mods = report[0]
        let keys = Set(report[2..<8].filter { $0 >= 0x04 })

        let cgFlags = modifierFlags(from: mods)

        // Modificadores (bits 0..7)
        let modMap: [(UInt8, CGKeyCode)] = [
            (0x01, 59), // Left Control
            (0x02, 56), // Left Shift
            (0x04, 58), // Left Option/Alt
            (0x08, 55), // Left Command/Win
            (0x10, 62), // Right Control
            (0x20, 60), // Right Shift
            (0x40, 61), // Right Option/AltGr
            (0x80, 54), // Right Command/Win
        ]

        let changedMods = mods ^ lastModifiers
        if changedMods != 0 {
            for (bit, vk) in modMap where (changedMods & bit) != 0 {
                let isDown = (mods & bit) != 0
                if let ev = CGEvent(keyboardEventSource: eventSource, virtualKey: vk, keyDown: isDown) {
                    ev.type = .flagsChanged
                    ev.flags = cgFlags
                    ev.post(tap: .cghidEventTap)
                }
            }
            lastModifiers = mods
        }

        // Teclas soltadas
        let released = lastKeys.subtracting(keys)
        for hidCode in released {
            if hidCode == repeatingHIDCode {
                stopKeyRepeat()
            }
            if hidCode == 0x39 { continue } // CapsLock manejado al pulsar
            if let vk = Self.hidToMacKeyCode[hidCode] {
                postKey(vk, keyDown: false, flags: cgFlags, autorepeat: false)
            }
        }

        // Teclas presionadas
        let pressed = keys.subtracting(lastKeys)
        for hidCode in pressed {
            if hidCode == 0x39 {
                capsLockOn.toggle()
                let updatedFlags = modifierFlags(from: mods)
                if let ev = CGEvent(keyboardEventSource: eventSource, virtualKey: 0x39, keyDown: capsLockOn) {
                    ev.type = .flagsChanged
                    ev.flags = updatedFlags
                    ev.post(tap: .cghidEventTap)
                }
                onKeyboardLEDsChanged?(capsLockOn ? 0x02 : 0x00)
                continue
            }

            if let vk = Self.hidToMacKeyCode[hidCode] {
                postKey(vk, keyDown: true, flags: cgFlags, autorepeat: false)
                startKeyRepeat(hidCode: hidCode, vk: vk)
            }
        }

        if keys.isEmpty {
            stopKeyRepeat()
        }

        lastKeys = keys
    }

    private func startKeyRepeat(hidCode: UInt8, vk: CGKeyCode) {
        stopKeyRepeat()
        repeatingHIDCode = hidCode
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + .milliseconds(350), repeating: .milliseconds(45))
        timer.setEventHandler { [weak self] in
            guard let self, self.enabled, self.repeatingHIDCode == hidCode, self.lastKeys.contains(hidCode) else {
                self?.stopKeyRepeat()
                return
            }
            let flags = self.modifierFlags(from: self.lastModifiers)
            self.postKey(vk, keyDown: true, flags: flags, autorepeat: true)
        }
        timer.resume()
        repeatTimer = timer
    }

    private func stopKeyRepeat() {
        repeatTimer?.cancel()
        repeatTimer = nil
        repeatingHIDCode = nil
    }

    func handleConsumerMediaKey(_ mask: UInt32) {
        guard enabled else { return }
        if (mask & 0x800000) != 0 { postMediaKey(0) }      // Volume Up
        else if (mask & 0x000100) != 0 { postMediaKey(1) } // Volume Down
        else if (mask & 0x100000) != 0 { postMediaKey(7) } // Mute
        else if (mask & 0x080000) != 0 { postMediaKey(16) } // Play/Pause
        else if (mask & 0x010000) != 0 { postMediaKey(17) } // Next
        else if (mask & 0x020000) != 0 { postMediaKey(18) } // Prev
    }

    func resetState() {
        queue.async { [weak self] in
            guard let self else { return }
            self.stopKeyRepeat()
            self.lastModifiers = 0
            self.lastKeys.removeAll()
        }
    }

    private func postKey(_ vk: CGKeyCode, keyDown: Bool, flags: CGEventFlags, autorepeat: Bool) {
        guard let ev = CGEvent(keyboardEventSource: eventSource, virtualKey: vk, keyDown: keyDown) else { return }
        ev.flags = flags
        if autorepeat {
            ev.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
        }
        ev.post(tap: .cghidEventTap)
    }

    private func postMediaKey(_ keyType: Int) {
        func send(isDown: Bool) {
            let flags = NSEvent.ModifierFlags(rawValue: isDown ? 0xA00 : 0xB00)
            let data1 = (keyType << 16) | ((isDown ? 0xA : 0xB) << 8)
            if let ev = NSEvent.otherEvent(
                with: .systemDefined,
                location: .zero,
                modifierFlags: flags,
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                subtype: 8,
                data1: data1,
                data2: -1
            ) {
                ev.cgEvent?.post(tap: .cghidEventTap)
            }
        }
        send(isDown: true)
        send(isDown: false)
    }

    private func modifierFlags(from mods: UInt8) -> CGEventFlags {
        var flags: CGEventFlags = []
        if (mods & 0x11) != 0 { flags.insert(.maskControl) }
        if (mods & 0x22) != 0 { flags.insert(.maskShift) }
        if (mods & 0x44) != 0 { flags.insert(.maskAlternate) }
        if (mods & 0x88) != 0 { flags.insert(.maskCommand) }
        if capsLockOn { flags.insert(.maskAlphaShift) }
        return flags
    }

    /// Tabla USB HID Usage Page 0x07 -> macOS virtual keycode (independiente del idioma;
    /// macOS aplica automáticamente la distribución española/latinoamericana/US activa).
    private static let hidToMacKeyCode: [UInt8: CGKeyCode] = [
        0x04: 0x00, // A
        0x05: 0x0B, // B
        0x06: 0x08, // C
        0x07: 0x02, // D
        0x08: 0x0E, // E
        0x09: 0x03, // F
        0x0A: 0x05, // G
        0x0B: 0x04, // H
        0x0C: 0x22, // I
        0x0D: 0x26, // J
        0x0E: 0x28, // K
        0x0F: 0x25, // L
        0x10: 0x2E, // M
        0x11: 0x2D, // N
        0x12: 0x1F, // O
        0x13: 0x23, // P
        0x14: 0x0C, // Q
        0x15: 0x0F, // R
        0x16: 0x01, // S
        0x17: 0x11, // T
        0x18: 0x20, // U
        0x19: 0x09, // V
        0x1A: 0x0D, // W
        0x1B: 0x07, // X
        0x1C: 0x10, // Y
        0x1D: 0x06, // Z
        0x1E: 0x12, // 1
        0x1F: 0x13, // 2
        0x20: 0x14, // 3
        0x21: 0x15, // 4
        0x22: 0x17, // 5
        0x23: 0x16, // 6
        0x24: 0x1A, // 7
        0x25: 0x1C, // 8
        0x26: 0x19, // 9
        0x27: 0x1D, // 0
        0x28: 0x24, // Return
        0x29: 0x35, // Escape
        0x2A: 0x33, // Backspace
        0x2B: 0x30, // Tab
        0x2C: 0x31, // Space
        0x2D: 0x1B, // Minus
        0x2E: 0x18, // Equal
        0x2F: 0x21, // LeftBracket
        0x30: 0x1E, // RightBracket
        0x31: 0x2A, // Backslash
        0x32: 0x2A, // Non-US #/~
        0x33: 0x29, // Semicolon / Ñ
        0x34: 0x27, // Quote
        0x35: 0x32, // Grave / º
        0x36: 0x2B, // Comma
        0x37: 0x2F, // Period
        0x38: 0x2C, // Slash
        0x39: 0x39, // CapsLock
        0x3A: 0x7A, // F1
        0x3B: 0x78, // F2
        0x3C: 0x63, // F3
        0x3D: 0x76, // F4
        0x3E: 0x60, // F5
        0x3F: 0x61, // F6
        0x40: 0x62, // F7
        0x41: 0x64, // F8
        0x42: 0x65, // F9
        0x43: 0x6D, // F10
        0x44: 0x67, // F11
        0x45: 0x6F, // F12
        0x46: 0x69, // PrintScreen / F13
        0x47: 0x6B, // ScrollLock / F14
        0x48: 0x71, // Pause / F15
        0x49: 0x72, // Insert/Help
        0x4A: 0x73, // Home
        0x4B: 0x74, // PageUp
        0x4C: 0x75, // ForwardDelete
        0x4D: 0x77, // End
        0x4E: 0x79, // PageDown
        0x4F: 0x7C, // RightArrow
        0x50: 0x7B, // LeftArrow
        0x51: 0x7D, // DownArrow
        0x52: 0x7E, // UpArrow
        0x53: 0x47, // NumLock / Clear
        0x54: 0x4B, // Keypad /
        0x55: 0x43, // Keypad *
        0x56: 0x4E, // Keypad -
        0x57: 0x45, // Keypad +
        0x58: 0x4C, // Keypad Enter
        0x59: 0x53, // Keypad 1
        0x5A: 0x54, // Keypad 2
        0x5B: 0x55, // Keypad 3
        0x5C: 0x56, // Keypad 4
        0x5D: 0x57, // Keypad 5
        0x5E: 0x58, // Keypad 6
        0x5F: 0x59, // Keypad 7
        0x60: 0x5B, // Keypad 8
        0x61: 0x5C, // Keypad 9
        0x62: 0x52, // Keypad 0
        0x63: 0x41, // Keypad .
        0x64: 0x0A, // ISO Section (< >)
    ]
}
