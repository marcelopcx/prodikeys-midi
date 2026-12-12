import Foundation
import AppKit
import CoreMIDI
import Combine

@MainActor
final class ProdikeysViewModel: ObservableObject {
    enum SoundMode: String, CaseIterable, Identifiable {
        case builtInSynth = "Piano integrado"
        case dawOnly = "DAW"
        var id: String { rawValue }
    }

    private static let dawBundleIDs: Set<String> = [
        "com.apple.garageband10",
        "com.apple.logic10",
        "com.apple.mainstage3",
        "com.ableton.live",
        "com.cockos.reaper",
        "com.image-line.flstudio",
        "org.musescore.MuseScore",
        "com.steinberg.cubase",
        "com.presonus.studioone2",
        "com.bitwig.studio"
    ]

    let bridge = USBBridgeClient()
    let parser = ProdikeysParser()
    let midi = MIDIBridge()
    let synth = BuiltInSynth()
    let qwerty = QWERTYForwarder()

    @Published var isConnected: Bool = false
    @Published var isActivating: Bool = false
    @Published var errorMessage: String? = nil
    @Published var soundMode: SoundMode = .builtInSynth
    @Published var selectedPresetIndex: Int = 0
    @Published var octave: Int = 0
    @Published var channel: Int = 1 // 1...16
    @Published var sustainEnabled: Bool = false
    @Published var qwertyEnabled: Bool = true
    @Published var hasAccessibility: Bool = false
    @Published var autoMuteForDAW: Bool = true
    @Published var activeDAWName: String? = nil
    @Published var activeNotes: Set<UInt8> = []
    @Published var lastNoteLabel: String = "Toca una tecla de tu Prodikeys"
    @Published var midiPortReady: Bool = false
    @Published var destinations: [MIDIBridge.DestinationInfo] = []
    @Published var mirrorDestination: MIDIEndpointRef = 0
    @Published var isPinned: Bool = false

    var onStatusIconUpdate: ((Bool) -> Void)?
    var onPinChanged: ((Bool) -> Void)?

    private var workspaceObservers: [NSObjectProtocol] = []
    private var accessibilityPollTimer: Timer?
    private let verboseConsole: Bool

    let logURL: URL = {
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".local/state", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("prodikeys-midi.log")
    }()

    init(verboseConsole: Bool = false, startWithSynth: Bool = true) {
        self.verboseConsole = verboseConsole
        self.soundMode = startWithSynth ? .builtInSynth : .dawOnly
        self.hasAccessibility = qwerty.hasAccessibilityPermission
    }

    func start() {
        setupLogging()
        wireComponents()
        setupDAWDetection()

        midiPortReady = midi.start()
        refreshDestinations()
        syncSynthState()
        bridge.start()
        startAccessibilityPolling()
    }

    func shutdown() {
        accessibilityPollTimer?.invalidate()
        accessibilityPollTimer = nil
        for obs in workspaceObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
        }
        workspaceObservers.removeAll()
        bridge.requestHelperShutdown()
        synth.stop()
        midi.stop()
        bridge.stop()
        appendLog("ProdikeysMIDI detenido")
    }

    func refreshStatus() {
        hasAccessibility = qwerty.hasAccessibilityPermission
        refreshDestinations()
        syncSynthState()
    }

    func setSoundMode(_ mode: SoundMode) {
        soundMode = mode
        syncSynthState()
    }

    func selectPreset(_ index: Int) {
        selectedPresetIndex = index
        if soundMode != .builtInSynth {
            soundMode = .builtInSynth
        }
        syncSynthState()
        synth.loadPreset(index: index)
    }

    func setOctave(_ newOctave: Int) {
        let clamped = max(-2, min(2, newOctave))
        parser.setOctave(clamped)
        octave = parser.octave
    }

    func setChannel(_ newChannel: Int) {
        let clamped = max(1, min(16, newChannel))
        midi.sendAllNotesOff()
        channel = clamped
        midi.channel = UInt8(clamped - 1)
        appendLog("Canal MIDI cambiado a \(clamped)")
    }

    func setSustain(_ enabled: Bool) {
        parser.setSustain(enabled)
        sustainEnabled = parser.sustainEnabled
    }

    func setAutoMuteForDAW(_ enabled: Bool) {
        autoMuteForDAW = enabled
        syncSynthState()
    }

    func setQWERTYEnabled(_ enabled: Bool) {
        qwertyEnabled = enabled
        qwerty.enabled = enabled
        if enabled && !qwerty.hasAccessibilityPermission {
            requestAccessibility()
        }
    }

    func requestAccessibility() {
        qwerty.requestAccessibilityPermission()
        qwerty.openAccessibilitySettings()
        hasAccessibility = qwerty.hasAccessibilityPermission
    }

    func setMirrorDestination(_ endpoint: MIDIEndpointRef) {
        mirrorDestination = endpoint
        midi.mirrorDestination = endpoint
    }

    func togglePin() {
        isPinned.toggle()
        onPinChanged?(isPinned)
    }

    func toggleUSBCapture() {
        errorMessage = nil
        if isConnected {
            appendLog("Solicitando liberación del dispositivo USB...")
            bridge.requestHelperShutdown()
            return
        }

        let helperURL = Bundle.main.bundleURL
            .appendingPathComponent("Contents/MacOS/prodikeys-usb-helper")
        guard FileManager.default.isExecutableFile(atPath: helperURL.path) else {
            errorMessage = "No se encontró el helper USB dentro de la app."
            appendLog("Error: no se encontró el helper en \(helperURL.path)")
            return
        }

        isActivating = true
        appendLog("Iniciando prodikeys-usb-helper con privilegios de administrador...")
        let escapedPath = helperURL.path.replacingOccurrences(of: "'", with: "'\\''")
        let debugFlag = verboseConsole ? " --debug" : ""
        let shellCmd = "'\(escapedPath)'\(debugFlag) >/tmp/prodikeys-usb-helper.log 2>&1 &"
        let scriptSource = "do shell script \"\(shellCmd.replacingOccurrences(of: "\"", with: "\\\""))\" with administrator privileges"

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var errorDict: NSDictionary?
            let script = NSAppleScript(source: scriptSource)
            _ = script?.executeAndReturnError(&errorDict)

            Task { @MainActor [weak self] in
                guard let self else { return }
                if let err = errorDict {
                    self.isActivating = false
                    let num = (err[NSAppleScript.errorNumber] as? Int) ?? 0
                    if num == -128 {
                        self.errorMessage = nil // Usuario canceló el diálogo
                    } else {
                        self.errorMessage = "No se pudo autorizar el acceso USB."
                    }
                    self.appendLog("Autorización cancelada o fallida: \(err)")
                } else {
                    // Timeout de cortesía por si el teclado no está conectado
                    DispatchQueue.main.asyncAfter(deadline: .now() + 4.0) { [weak self] in
                        guard let self else { return }
                        if self.isActivating && !self.isConnected {
                            self.isActivating = false
                            self.errorMessage = "No se detectó el Prodikeys conectado por USB."
                        }
                    }
                }
            }
        }
    }

    func reinitMidiMode() {
        bridge.sendOutputReport6(0xc1)
    }

    func panic() {
        parser.releaseAllActiveNotes()
        midi.sendAllNotesOff()
        synth.allNotesOff()
        parser.setSustain(false)
        sustainEnabled = false
        activeNotes.removeAll()
        appendLog("Panic: todas las notas silenciadas")
    }

    func triggerVirtualNoteOn(_ midiNote: UInt8) {
        midi.sendNoteOn(note: midiNote, velocity: 100)
        synth.noteOn(note: midiNote, velocity: 100)
        activeNotes.insert(midiNote)
        lastNoteLabel = "\(Self.spanishNoteName(for: midiNote)) (\(MIDIBridge.noteName(for: midiNote))) · Prueba"
    }

    func triggerVirtualNoteOff(_ midiNote: UInt8) {
        midi.sendNoteOff(note: midiNote, velocity: 0)
        synth.noteOff(note: midiNote)
        activeNotes.remove(midiNote)
    }

    func openAudioMIDISetup() {
        let url = URL(fileURLWithPath: "/System/Applications/Utilities/Audio MIDI Setup.app")
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }

    func openLogFile() {
        NSWorkspace.shared.open(logURL)
    }

    func quitApp() {
        NSApp.terminate(nil)
    }

    var isSynthPausedByDAW: Bool {
        soundMode == .builtInSynth && autoMuteForDAW && activeDAWName != nil
    }

    var octaveRangeText: String {
        let low = MIDIBridge.noteName(for: UInt8(max(0, min(127, 41 + octave * 12))))
        let high = MIDIBridge.noteName(for: UInt8(max(0, min(127, 77 + octave * 12))))
        if octave == 0 {
            return "Normal (\(low)–\(high))"
        }
        return "\(octave > 0 ? "+\(octave)" : "\(octave)") (\(low)–\(high))"
    }

    static func spanishNoteName(for midiNote: UInt8) -> String {
        let names = ["Do", "Do#", "Re", "Re#", "Mi", "Fa", "Fa#", "Sol", "Sol#", "La", "La#", "Si"]
        let oct = Int(midiNote) / 12 - 1
        return "\(names[Int(midiNote) % 12])\(oct)"
    }

    private func startAccessibilityPolling() {
        accessibilityPollTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let trusted = self.qwerty.hasAccessibilityPermission
                if trusted != self.hasAccessibility {
                    self.hasAccessibility = trusted
                }
            }
        }
    }

    private func setupDAWDetection() {
        let nc = NSWorkspace.shared.notificationCenter
        workspaceObservers.append(
            nc.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.syncSynthState() }
            }
        )
        workspaceObservers.append(
            nc.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.syncSynthState() }
            }
        )
    }

    private func detectRunningDAW() -> String? {
        for app in NSWorkspace.shared.runningApplications {
            guard let bid = app.bundleIdentifier else { continue }
            if Self.dawBundleIDs.contains(bid) || bid.hasPrefix("com.apple.garageband") || bid.hasPrefix("com.apple.logic") {
                return app.localizedName ?? "DAW"
            }
        }
        return nil
    }

    private func syncSynthState() {
        activeDAWName = detectRunningDAW()
        let shouldRunSynth = (soundMode == .builtInSynth) && !(autoMuteForDAW && activeDAWName != nil)
        _ = synth.setEnabled(shouldRunSynth)
    }

    private func refreshDestinations() {
        destinations = midi.availableDestinations()
        if mirrorDestination != 0 && !destinations.contains(where: { $0.endpoint == mirrorDestination }) {
            mirrorDestination = 0
            midi.mirrorDestination = 0
        }
    }

    private func wireComponents() {
        bridge.onLog = { [weak self] msg in
            Task { @MainActor in self?.appendLog("[USB] \(msg)") }
        }
        parser.onLog = { [weak self] msg in
            Task { @MainActor in self?.appendLog("[PK] \(msg)") }
        }
        midi.onLog = { [weak self] msg in
            Task { @MainActor in self?.appendLog("[MIDI] \(msg)") }
        }
        synth.onLog = { [weak self] msg in
            Task { @MainActor in self?.appendLog("[SYNTH] \(msg)") }
        }
        qwerty.onLog = { [weak self] msg in
            Task { @MainActor in self?.appendLog("[QWERTY] \(msg)") }
        }
        qwerty.onKeyboardLEDsChanged = { [weak self] mask in
            self?.bridge.sendKeyboardLEDs(mask)
        }

        bridge.onConnectionChanged = { [weak self] connected, _ in
            guard let self else { return }
            if !connected {
                self.parser.resetState()
                self.qwerty.resetState()
            }
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isConnected = connected
                self.isActivating = false
                if connected {
                    self.errorMessage = nil
                } else {
                    self.activeNotes.removeAll()
                }
                self.hasAccessibility = self.qwerty.hasAccessibilityPermission
                self.onStatusIconUpdate?(connected)
            }
        }

        bridge.onInterface1Packet = { [weak self] bytes in
            self?.parser.parseInterface1Packet(bytes)
        }

        bridge.onInterface0Packet = { [weak self] bytes in
            self?.qwerty.handleBootKeyboardReport(bytes)
        }

        parser.onSendOutputCommand = { [weak self] state in
            self?.bridge.sendOutputReport6(state)
        }

        parser.onConsumerMediaKey = { [weak self] mask in
            self?.qwerty.handleConsumerMediaKey(mask)
        }

        parser.onNoteEvent = { [weak self] event in
            guard let self else { return }
            if event.isNoteOn {
                self.midi.sendNoteOn(note: event.midiNote, velocity: event.velocity)
                self.synth.noteOn(note: event.midiNote, velocity: event.velocity)
                let pct = Int(round(Double(event.velocity) / 127.0 * 100.0))
                let noteLabel = "\(Self.spanishNoteName(for: event.midiNote)) (\(MIDIBridge.noteName(for: event.midiNote))) · Fuerza \(pct)%"
                Task { @MainActor [weak self] in
                    self?.activeNotes.insert(event.midiNote)
                    self?.lastNoteLabel = noteLabel
                    self?.appendLog("Note ON \(noteLabel)")
                }
            } else {
                self.midi.sendNoteOff(note: event.midiNote, velocity: event.velocity)
                self.synth.noteOff(note: event.midiNote)
                Task { @MainActor [weak self] in
                    self?.activeNotes.remove(event.midiNote)
                }
            }
        }

        parser.onOctaveChanged = { [weak self] oct in
            Task { @MainActor [weak self] in
                self?.octave = oct
            }
        }

        parser.onSustainChanged = { [weak self] enabled in
            guard let self else { return }
            self.midi.sendSustain(enabled)
            self.synth.setSustain(enabled)
            Task { @MainActor [weak self] in
                self?.sustainEnabled = enabled
            }
        }

        parser.onPitchBend = { [weak self] value in
            guard let self else { return }
            self.midi.sendPitchBend(value)
            self.synth.pitchBend(value)
        }
    }

    private func setupLogging() {
        let header = "\n=== ProdikeysMIDI iniciado \(ISO8601DateFormatter().string(from: Date())) ===\n"
        if FileManager.default.fileExists(atPath: logURL.path) {
            if let handle = try? FileHandle(forWritingTo: logURL) {
                _ = try? handle.seekToEnd()
                handle.write(Data(header.utf8))
                try? handle.close()
            }
        } else {
            try? Data(header.utf8).write(to: logURL)
        }
    }

    private func appendLog(_ message: String) {
        let ts = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium)
        let line = "[\(ts)] \(message)\n"
        if verboseConsole {
            fputs(line, stdout)
            fflush(stdout)
        }
        if let handle = try? FileHandle(forWritingTo: logURL) {
            _ = try? handle.seekToEnd()
            handle.write(Data(line.utf8))
            try? handle.close()
        }
    }
}
