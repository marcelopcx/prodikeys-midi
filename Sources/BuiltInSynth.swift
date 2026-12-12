import Foundation
import AVFoundation
import AudioToolbox

/// Sintetizador General MIDI integrado usando el banco nativo de macOS (`gs_instruments.dls`).
/// Permite tocar y escuchar el teclado al instante sin abrir un DAW, y desactivarlo con un clic
/// cuando se usa con GarageBand, Logic, Ableton, etc.
final class BuiltInSynth {
    struct Preset: Equatable {
        let name: String
        let program: UInt8
        let bankMSB: UInt8
        let bankLSB: UInt8
    }

    static let soundBankURL = URL(fileURLWithPath: "/System/Library/Components/CoreAudio.component/Contents/Resources/gs_instruments.dls")

    static let presets: [Preset] = [
        Preset(name: "Piano de cola (Grand Piano)", program: 0, bankMSB: UInt8(kAUSampler_DefaultMelodicBankMSB), bankLSB: 0),
        Preset(name: "Piano brillante (Bright Piano)", program: 1, bankMSB: UInt8(kAUSampler_DefaultMelodicBankMSB), bankLSB: 0),
        Preset(name: "Piano eléctrico (Rhodes)", program: 4, bankMSB: UInt8(kAUSampler_DefaultMelodicBankMSB), bankLSB: 0),
        Preset(name: "Clavecín (Harpsichord)", program: 6, bankMSB: UInt8(kAUSampler_DefaultMelodicBankMSB), bankLSB: 0),
        Preset(name: "Órgano Hammond", program: 16, bankMSB: UInt8(kAUSampler_DefaultMelodicBankMSB), bankLSB: 0),
        Preset(name: "Guitarra acústica (Nylon)", program: 24, bankMSB: UInt8(kAUSampler_DefaultMelodicBankMSB), bankLSB: 0),
        Preset(name: "Guitarra eléctrica limpia", program: 27, bankMSB: UInt8(kAUSampler_DefaultMelodicBankMSB), bankLSB: 0),
        Preset(name: "Bajo acústico", program: 32, bankMSB: UInt8(kAUSampler_DefaultMelodicBankMSB), bankLSB: 0),
        Preset(name: "Cuerdas (String Ensemble)", program: 48, bankMSB: UInt8(kAUSampler_DefaultMelodicBankMSB), bankLSB: 0),
        Preset(name: "Vibráfono", program: 11, bankMSB: UInt8(kAUSampler_DefaultMelodicBankMSB), bankLSB: 0),
        Preset(name: "Saxofón alto", program: 65, bankMSB: UInt8(kAUSampler_DefaultMelodicBankMSB), bankLSB: 0),
        Preset(name: "Flauta", program: 73, bankMSB: UInt8(kAUSampler_DefaultMelodicBankMSB), bankLSB: 0),
        Preset(name: "Synth Lead (Square)", program: 80, bankMSB: UInt8(kAUSampler_DefaultMelodicBankMSB), bankLSB: 0),
        Preset(name: "Synth Pad (Warm)", program: 89, bankMSB: UInt8(kAUSampler_DefaultMelodicBankMSB), bankLSB: 0),
        Preset(name: "Batería / Percusión (Standard Kit)", program: 0, bankMSB: UInt8(kAUSampler_DefaultPercussionBankMSB), bankLSB: 0)
    ]

    private let engine = AVAudioEngine()
    private let sampler = AVAudioUnitSampler()
    private var isGraphConfigured = false
    private(set) var isEnabled = false
    private(set) var currentPresetIndex = 0
    private var configObserver: NSObjectProtocol?

    var onLog: ((String) -> Void)?

    init() {
        configureGraphIfNeeded()
        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: .main
        ) { [weak self] _ in
            guard let self, self.isEnabled else { return }
            self.restartEngine()
        }
    }

    deinit {
        if let obs = configObserver {
            NotificationCenter.default.removeObserver(obs)
        }
        stop()
    }

    private func configureGraphIfNeeded() {
        guard !isGraphConfigured else { return }
        engine.attach(sampler)
        engine.connect(sampler, to: engine.mainMixerNode, format: nil)
        engine.mainMixerNode.outputVolume = 0.9
        isGraphConfigured = true
    }

    @discardableResult
    func setEnabled(_ enabled: Bool) -> Bool {
        if enabled == isEnabled { return true }
        if enabled {
            return start()
        } else {
            stop()
            return true
        }
    }

    @discardableResult
    func start() -> Bool {
        configureGraphIfNeeded()
        do {
            if !engine.isRunning {
                try engine.start()
            }
            loadPreset(index: currentPresetIndex)
            isEnabled = true
            onLog?("Sintetizador integrado activado (\(Self.presets[currentPresetIndex].name))")
            return true
        } catch {
            onLog?("Error iniciando AVAudioEngine: \(error.localizedDescription)")
            isEnabled = false
            return false
        }
    }

    func stop() {
        if isEnabled {
            allNotesOff()
        }
        if engine.isRunning {
            engine.stop()
        }
        isEnabled = false
        onLog?("Sintetizador integrado desactivado")
    }

    private func restartEngine() {
        do {
            try engine.start()
            loadPreset(index: currentPresetIndex)
            onLog?("Motor de audio reiniciado tras cambio de dispositivo de salida")
        } catch {
            onLog?("Error reiniciando motor de audio: \(error.localizedDescription)")
        }
    }

    func loadPreset(index: Int) {
        guard Self.presets.indices.contains(index) else { return }
        currentPresetIndex = index
        let preset = Self.presets[index]

        guard FileManager.default.fileExists(atPath: Self.soundBankURL.path) else {
            onLog?("No se encontró el banco DLS en \(Self.soundBankURL.path)")
            return
        }

        do {
            try sampler.loadSoundBankInstrument(
                at: Self.soundBankURL,
                program: preset.program,
                bankMSB: preset.bankMSB,
                bankLSB: preset.bankLSB
            )
            onLog?("Instrumento cargado: \(preset.name)")
        } catch {
            onLog?("Error cargando instrumento \(preset.name): \(error.localizedDescription)")
        }
    }

    func noteOn(note: UInt8, velocity: UInt8) {
        guard isEnabled, engine.isRunning else { return }
        sampler.startNote(note, withVelocity: velocity, onChannel: 0)
    }

    func noteOff(note: UInt8) {
        guard isEnabled, engine.isRunning else { return }
        sampler.stopNote(note, onChannel: 0)
    }

    func setSustain(_ enabled: Bool) {
        guard isEnabled, engine.isRunning else { return }
        sampler.sendController(64, withValue: enabled ? 127 : 0, onChannel: 0)
    }

    func pitchBend(_ value14Bit: UInt16) {
        guard isEnabled, engine.isRunning else { return }
        sampler.sendPitchBend(value14Bit, onChannel: 0)
    }

    func allNotesOff() {
        guard engine.isRunning else { return }
        sampler.sendController(64, withValue: 0, onChannel: 0)
        sampler.sendController(123, withValue: 0, onChannel: 0)
        sampler.sendController(120, withValue: 0, onChannel: 0)
    }
}
