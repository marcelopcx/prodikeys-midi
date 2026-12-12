import Foundation
import CoreMIDI

/// Expone el teclado como una fuente CoreMIDI virtual nativa (`Creative Prodikeys PC-MIDI`)
/// compatible con GarageBand, Logic Pro, Ableton Live, FL Studio, Reaper, MuseScore y Web MIDI.
/// Opcionalmente permite reenviar también a un destino CoreMIDI existente (p. ej. Driver IAC).
final class MIDIBridge {
    static let endpointName = "Creative Prodikeys PC-MIDI"
    static let manufacturer = "Creative Technology"
    static let model = "Prodikeys PC-MIDI"
    static let uniqueID: Int32 = 0x041E2801

    struct DestinationInfo {
        let endpoint: MIDIEndpointRef
        let name: String
    }

    private var client = MIDIClientRef()
    private var source = MIDIEndpointRef()
    private var outputPort = MIDIPortRef()
    private(set) var isReady = false

    var channel: UInt8 = 0 // 0..15 (Canal MIDI 1..16)
    var mirrorDestination: MIDIEndpointRef = 0
    var onLog: ((String) -> Void)?

    func start() -> Bool {
        let clientStatus = MIDIClientCreate("ProdikeysMIDI" as CFString, nil, nil, &client)
        guard clientStatus == noErr else {
            onLog?("Error creando MIDIClient: \(clientStatus)")
            return false
        }

        let srcStatus = MIDISourceCreate(client, Self.endpointName as CFString, &source)
        guard srcStatus == noErr else {
            onLog?("Error creando MIDISource: \(srcStatus)")
            MIDIClientDispose(client)
            client = 0
            return false
        }

        MIDIObjectSetStringProperty(source, kMIDIPropertyDisplayName, Self.endpointName as CFString)
        MIDIObjectSetStringProperty(source, kMIDIPropertyManufacturer, Self.manufacturer as CFString)
        MIDIObjectSetStringProperty(source, kMIDIPropertyModel, Self.model as CFString)
        MIDIObjectSetIntegerProperty(source, kMIDIPropertyUniqueID, Self.uniqueID)
        MIDIObjectSetIntegerProperty(source, kMIDIPropertyOffline, 0)

        _ = MIDIOutputPortCreate(client, "ProdikeysMirrorOut" as CFString, &outputPort)

        isReady = true
        onLog?("Puerto virtual CoreMIDI activo: \"\(Self.endpointName)\"")
        return true
    }

    func stop() {
        if isReady {
            sendAllNotesOff()
        }
        if outputPort != 0 {
            MIDIPortDispose(outputPort)
            outputPort = 0
        }
        if source != 0 {
            MIDIEndpointDispose(source)
            source = 0
        }
        if client != 0 {
            MIDIClientDispose(client)
            client = 0
        }
        isReady = false
    }

    func availableDestinations() -> [DestinationInfo] {
        let count = MIDIGetNumberOfDestinations()
        var list: [DestinationInfo] = []
        for i in 0..<count {
            let ep = MIDIGetDestination(i)
            var nameRef: Unmanaged<CFString>?
            if MIDIObjectGetStringProperty(ep, kMIDIPropertyDisplayName, &nameRef) != noErr || nameRef == nil {
                MIDIObjectGetStringProperty(ep, kMIDIPropertyName, &nameRef)
            }
            let name = (nameRef?.takeRetainedValue() as String?) ?? "Destino MIDI \(i + 1)"
            list.append(DestinationInfo(endpoint: ep, name: name))
        }
        return list
    }

    func sendNoteOn(note: UInt8, velocity: UInt8) {
        let status: UInt8 = 0x90 | (channel & 0x0F)
        sendMessage([status, note & 0x7F, max(1, velocity & 0x7F)])
    }

    func sendNoteOff(note: UInt8, velocity: UInt8 = 0) {
        let status: UInt8 = 0x80 | (channel & 0x0F)
        sendMessage([status, note & 0x7F, velocity & 0x7F])
    }

    func sendSustain(_ enabled: Bool) {
        let status: UInt8 = 0xB0 | (channel & 0x0F)
        sendMessage([status, 64, enabled ? 127 : 0])
    }

    func sendPitchBend(_ value14Bit: UInt16) {
        let clamped = min(16383, value14Bit)
        let lsb = UInt8(clamped & 0x7F)
        let msb = UInt8((clamped >> 7) & 0x7F)
        let status: UInt8 = 0xE0 | (channel & 0x0F)
        sendMessage([status, lsb, msb])
    }

    func sendAllNotesOff() {
        let status: UInt8 = 0xB0 | (channel & 0x0F)
        sendMessage([status, 64, 0])   // Sustain Off
        sendMessage([status, 123, 0])  // All Notes Off
        sendMessage([status, 120, 0])  // All Sound Off
    }

    private func sendMessage(_ bytes: [UInt8]) {
        guard isReady, source != 0, !bytes.isEmpty else { return }

        var packetList = MIDIPacketList()
        let timestamp = mach_absolute_time()
        withUnsafeMutablePointer(to: &packetList) { listPtr in
            let firstPacket = MIDIPacketListInit(listPtr)
            bytes.withUnsafeBufferPointer { buf in
                guard let base = buf.baseAddress else { return }
                _ = MIDIPacketListAdd(
                    listPtr,
                    MemoryLayout<MIDIPacketList>.size,
                    firstPacket,
                    timestamp,
                    buf.count,
                    base
                )
            }
            MIDIReceived(source, listPtr)
            if outputPort != 0, mirrorDestination != 0 {
                MIDISend(outputPort, mirrorDestination, listPtr)
            }
        }
    }

    static func noteName(for midiNote: UInt8) -> String {
        let names = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]
        let octave = Int(midiNote) / 12 - 1
        let name = names[Int(midiNote) % 12]
        return "\(name)\(octave)"
    }
}
