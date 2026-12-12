import Foundation

/// Decodificador del protocolo USB HID propietario de Creative Prodikeys PC-MIDI (041E:2801)
/// para paquetes recibidos directamente desde la Interface 1 por IOUSBHost (sin truncamiento
/// ni descarte de reportes cortos Report 3 por parte de AppleUserUSBHostHIDDevice).
final class ProdikeysParser {
    static let middleC: Int = 60

    struct NoteEvent {
        let isNoteOn: Bool
        let midiNote: UInt8
        let velocity: UInt8
        let rawNote: UInt8
    }

    var onNoteEvent: ((NoteEvent) -> Void)?
    var onOctaveChanged: ((Int) -> Void)?
    var onSustainChanged: ((Bool) -> Void)?
    var onMidiModeChanged: ((Bool) -> Void)?
    var onPitchBend: ((UInt16) -> Void)?
    var onConsumerMediaKey: ((UInt32) -> Void)?
    var onSendOutputCommand: ((UInt8) -> Void)?
    var onLog: ((String) -> Void)?

    private(set) var midiMode: Bool = true
    private(set) var fnLocked: Bool = false
    private(set) var sustainEnabled: Bool = false
    private(set) var octave: Int = 0 // -2 ... +2

    private var activePhysicalNotes: [UInt8: UInt8] = [:]
    private var lastReport4Mask: UInt32 = 0
    private var lastReport1Mask: UInt32 = 0

    func setOctave(_ newOctave: Int) {
        let clamped = max(-2, min(2, newOctave))
        if clamped != octave {
            octave = clamped
            onOctaveChanged?(octave)
        }
    }

    func setSustain(_ enabled: Bool) {
        if enabled != sustainEnabled {
            sustainEnabled = enabled
            onSustainChanged?(sustainEnabled)
        }
    }

    func releaseAllActiveNotes() {
        for (rawKey, midiNote) in activePhysicalNotes {
            onNoteEvent?(NoteEvent(isNoteOn: false, midiNote: midiNote, velocity: 0, rawNote: rawKey &+ 0x40))
        }
        activePhysicalNotes.removeAll()
    }

    func resetState() {
        releaseAllActiveNotes()
        lastReport4Mask = 0
        lastReport1Mask = 0
        midiMode = true
    }

    func parseInterface1Packet(_ bytes: [UInt8]) {
        guard !bytes.isEmpty else { return }
        let reportID = bytes[0]
        let payload = bytes.dropFirst()

        switch reportID {
        case 0x03:
            handleMusicalReport3(payload: payload)
        case 0x01:
            handleConsumerReport1(payload: payload)
        case 0x04:
            handleExtraKeysReport4(payload: payload)
        case 0x05:
            handleVendorReport5(payload: payload)
        default:
            let hex = bytes.map { String(format: "%02x", $0) }.joined(separator: " ")
            onLog?("Report 0x\(String(format: "%02x", reportID)) (\(bytes.count)B): \(hex)")
        }
    }

    /// Report ID 0x03: pares (nota, velocidad) del teclado musical de 37 teclas.
    private func handleMusicalReport3(payload: ArraySlice<UInt8>) {
        let data = Array(payload)
        let numPairs = data.count / 2

        for j in 0..<numPairs {
            let rawNote = data[j * 2]
            let rawVelocity = data[j * 2 + 1]
            if rawNote == 0x00 { continue }

            if rawNote < 0x81 {
                let computed = Int(rawNote) - 0x54 + Self.middleC + (octave * 12)
                guard computed >= 0 && computed <= 127 else {
                    onLog?("Report 3 NoteOn fuera de rango: raw=0x\(String(format: "%02x", rawNote)) vel=\(rawVelocity)")
                    continue
                }
                let midiNote = UInt8(computed)
                let velocity = UInt8(max(1, min(127, Int(rawVelocity))))
                activePhysicalNotes[rawNote] = midiNote
                onNoteEvent?(NoteEvent(isNoteOn: true, midiNote: midiNote, velocity: velocity, rawNote: rawNote))
            } else {
                let physicalKey = rawNote &- 0x40
                let midiNote: UInt8
                if let tracked = activePhysicalNotes.removeValue(forKey: physicalKey) {
                    midiNote = tracked
                } else {
                    let computed = Int(rawNote) - 0x94 + Self.middleC + (octave * 12)
                    guard computed >= 0 && computed <= 127 else {
                        onLog?("Report 3 NoteOff fuera de rango: raw=0x\(String(format: "%02x", rawNote)) vel=\(rawVelocity)")
                        continue
                    }
                    midiNote = UInt8(computed)
                }
                let velocity = UInt8(min(127, Int(rawVelocity)))
                onNoteEvent?(NoteEvent(isNoteOn: false, midiNote: midiNote, velocity: velocity, rawNote: rawNote))
            }
        }
    }

    /// Report ID 0x01: teclas multimedia/consumidor (Volumen, Octave- y Sustain en modo MIDI).
    private func handleConsumerReport1(payload: ArraySlice<UInt8>) {
        let data = Array(payload)
        guard data.count >= 3 else { return }
        let mask: UInt32 = (UInt32(data[0]) << 16) | (UInt32(data[1]) << 8) | UInt32(data[2])
        let pressed = mask & ~lastReport1Mask
        lastReport1Mask = mask
        guard pressed != 0 else { return }

        if midiMode && (pressed & 0x004000) != 0 {
            setOctave(octave - 1)
            onLog?("Botón Octave- (Report 1) -> octava \(octave)")
        } else if midiMode && (pressed & 0x000004) != 0 {
            setSustain(!sustainEnabled)
            onLog?("Botón Sustain (Report 1) -> \(sustainEnabled ? "ON" : "OFF")")
        } else {
            onConsumerMediaKey?(pressed)
        }
    }

    /// Report ID 0x04: ahora recibimos los 3 bytes completos (24 bits) sin truncamiento de macOS.
    private func handleExtraKeysReport4(payload: ArraySlice<UInt8>) {
        let data = Array(payload)
        guard data.count >= 3 else {
            let hex = data.map { String(format: "%02x", $0) }.joined(separator: " ")
            onLog?("Report 4 corto (\(data.count)B): \(hex)")
            return
        }

        let mask: UInt32 = (UInt32(data[0]) << 16) | (UInt32(data[1]) << 8) | UInt32(data[2])
        let pressed = mask & ~lastReport4Mask
        lastReport4Mask = mask
        guard pressed != 0 else { return }

        onLog?("Report 4 pressed: 0x\(String(format: "%06x", pressed))")

        if (pressed & 0x000010) != 0 {
            fnLocked.toggle()
            onSendOutputCommand?(fnLocked ? 0xc5 : 0xc6)
            onLog?("Fn Lock -> \(fnLocked ? "ON" : "OFF")")
        }
        if (pressed & 0x020000) != 0 {
            onSendOutputCommand?(0xc1)
            midiMode.toggle()
            onLog?("Botón MIDI Launcher -> modo MIDI \(midiMode ? "ON" : "OFF")")
            onMidiModeChanged?(midiMode)
        }
        if midiMode && (pressed & 0x100000) != 0 {
            setOctave(octave + 1)
            onLog?("Botón Octave+ -> octava \(octave)")
        }
        if midiMode && (pressed & 0x004000) != 0 {
            setOctave(octave - 1)
            onLog?("Botón Octave- -> octava \(octave)")
        }
        if midiMode && (pressed & 0x000004) != 0 {
            setSustain(!sustainEnabled)
            onLog?("Botón Sustain -> \(sustainEnabled ? "ON" : "OFF")")
        }
    }

    /// Report ID 0x05: reporte propietario de 5 bytes (p. ej. Pitch Bend si existe en esta revisión).
    private func handleVendorReport5(payload: ArraySlice<UInt8>) {
        let data = Array(payload)
        let hex = data.map { String(format: "%02x", $0) }.joined(separator: " ")
        onLog?("Report 5 (\(data.count)B): \(hex)")
    }
}
