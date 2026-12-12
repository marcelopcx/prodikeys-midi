import SwiftUI
import CoreMIDI

struct ProdikeysPopoverView: View {
    @ObservedObject var vm: ProdikeysViewModel
    @State private var showAdvanced = false

    var body: some View {
        VStack(spacing: 12) {
            headerSection
            powerSection
            pianoSection
            soundModeSection
            qwertySection
            quickControlsSection
            advancedSection
            footerSection
        }
        .padding(14)
        .frame(width: 390)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    // MARK: - Header
    private var headerSection: some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(vm.isConnected ? Color.accentColor.opacity(0.16) : Color.secondary.opacity(0.12))
                    .frame(width: 36, height: 36)
                Image(systemName: vm.isConnected ? "pianokeys.inverse" : "pianokeys")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundColor(vm.isConnected ? .accentColor : .secondary)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text("Prodikeys MIDI")
                    .font(.system(size: 15, weight: .semibold))
                HStack(spacing: 5) {
                    Circle()
                        .fill(vm.isConnected ? Color.green : Color.secondary.opacity(0.5))
                        .frame(width: 7, height: 7)
                    Text(vm.isConnected ? "Teclado MIDI activo" : "En espera")
                        .font(.system(size: 11.5))
                        .foregroundColor(.secondary)
                }
            }

            Spacer()

            Button(action: { vm.togglePin() }) {
                Image(systemName: vm.isPinned ? "pin.fill" : "pin")
                    .font(.system(size: 12))
                    .foregroundColor(vm.isPinned ? .accentColor : .secondary)
                    .frame(width: 26, height: 26)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(vm.isPinned ? Color.accentColor.opacity(0.14) : Color.clear)
                    )
            }
            .buttonStyle(.plain)
            .help(vm.isPinned ? "Desfijar ventana" : "Mantener abierta mientras tocas")
        }
    }

    // MARK: - Power Button
    private var powerSection: some View {
        VStack(spacing: 6) {
            Button(action: { vm.toggleUSBCapture() }) {
                HStack(spacing: 8) {
                    if vm.isActivating {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: vm.isConnected ? "stop.circle.fill" : "power")
                            .font(.system(size: 14, weight: .semibold))
                    }
                    Text(vm.isActivating
                         ? "Conectando teclado…"
                         : (vm.isConnected ? "Apagar modo MIDI (teclado normal)" : "Encender teclado MIDI"))
                        .font(.system(size: 13, weight: .semibold))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
            }
            .buttonStyle(.borderedProminent)
            .tint(vm.isConnected ? Color.secondary.opacity(0.75) : Color.accentColor)
            .disabled(vm.isActivating)

            if let err = vm.errorMessage {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundColor(.orange)
                        .font(.system(size: 11))
                    Text(err)
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                    Spacer()
                }
                .padding(.horizontal, 4)
            }
        }
    }

    // MARK: - Live 37-Key Piano
    private var pianoSection: some View {
        VStack(spacing: 6) {
            MiniPianoView(
                baseMidiNote: UInt8(max(0, min(90, 41 + vm.octave * 12))),
                activeNotes: vm.activeNotes,
                onPress: { vm.triggerVirtualNoteOn($0) },
                onRelease: { vm.triggerVirtualNoteOff($0) }
            )
            .frame(height: 58)

            HStack {
                Image(systemName: "music.note")
                    .font(.system(size: 10.5))
                    .foregroundColor(.secondary)
                Text(vm.lastNoteLabel)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                Spacer()
            }
        }
        .padding(10)
        .background(cardBackground)
    }

    // MARK: - Sound Mode (Piano vs DAW)
    private var soundModeSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("¿Dónde quieres escuchar el piano?")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundColor(.secondary)

            Picker("", selection: Binding(
                get: { vm.soundMode },
                set: { vm.setSoundMode($0) }
            )) {
                ForEach(ProdikeysViewModel.SoundMode.allCases) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            if vm.soundMode == .builtInSynth {
                if vm.isSynthPausedByDAW, let daw = vm.activeDAWName {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundColor(.green)
                            .font(.system(size: 12))
                        Text("\(daw) abierto: piano interno pausado para no duplicar sonido.")
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                    }
                    .padding(7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(Color.green.opacity(0.10))
                    )
                } else {
                    HStack {
                        Text("Instrumento")
                            .font(.system(size: 12))
                        Spacer()
                        Picker("", selection: Binding(
                            get: { vm.selectedPresetIndex },
                            set: { vm.selectPreset($0) }
                        )) {
                            ForEach(Array(BuiltInSynth.presets.enumerated()), id: \.offset) { idx, preset in
                                Text(preset.name).tag(idx)
                            }
                        }
                        .labelsHidden()
                        .frame(maxWidth: 230)
                    }
                }
            } else {
                HStack(spacing: 6) {
                    Image(systemName: "waveform")
                        .foregroundColor(.accentColor)
                        .font(.system(size: 12))
                    Text("Enviando solo MIDI al DAW (puerto «Creative Prodikeys PC-MIDI»).")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(cardBackground)
    }

    // MARK: - QWERTY Simultaneous Typing
    private var qwertySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: "keyboard")
                    .font(.system(size: 13))
                    .foregroundColor(.accentColor)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Escribir y tocar a la vez")
                        .font(.system(size: 12.5, weight: .medium))
                    Text(vm.hasAccessibility ? "Teclado QWERTY y volumen activos" : "Requiere permiso de Accesibilidad")
                        .font(.system(size: 10.5))
                        .foregroundColor(vm.hasAccessibility ? .secondary : .orange)
                }
                Spacer()
                Toggle("", isOn: Binding(
                    get: { vm.qwertyEnabled && vm.hasAccessibility },
                    set: { vm.setQWERTYEnabled($0) }
                ))
                .toggleStyle(.switch)
                .controlSize(.small)
                .labelsHidden()
            }

            if !vm.hasAccessibility {
                HStack(spacing: 8) {
                    Image(systemName: "lock.shield")
                        .foregroundColor(.orange)
                        .font(.system(size: 13))
                    Text("Activa ProdikeysMIDI en Accesibilidad para usar las letras mientras tocas.")
                        .font(.system(size: 10.5))
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Abrir Ajustes") {
                        vm.requestAccessibility()
                    }
                    .controlSize(.small)
                    .buttonStyle(.bordered)
                }
                .padding(8)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color.orange.opacity(0.10))
                )
            }
        }
        .padding(10)
        .background(cardBackground)
    }

    // MARK: - Quick Musical Controls
    private var quickControlsSection: some View {
        HStack(spacing: 8) {
            // Octava
            VStack(alignment: .leading, spacing: 6) {
                Text("Octava")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(.secondary)
                HStack(spacing: 6) {
                    Button(action: { vm.setOctave(vm.octave - 1) }) {
                        Image(systemName: "minus")
                            .frame(width: 22, height: 22)
                    }
                    .buttonStyle(.bordered)
                    .disabled(vm.octave <= -2)

                    Text(vm.octaveRangeText)
                        .font(.system(size: 11, weight: .medium))
                        .frame(maxWidth: .infinity)
                        .lineLimit(1)

                    Button(action: { vm.setOctave(vm.octave + 1) }) {
                        Image(systemName: "plus")
                            .frame(width: 22, height: 22)
                    }
                    .buttonStyle(.bordered)
                    .disabled(vm.octave >= 2)
                }
            }
            .padding(10)
            .background(cardBackground)

            // Sustain + Panic
            VStack(spacing: 6) {
                Button(action: { vm.setSustain(!vm.sustainEnabled) }) {
                    HStack(spacing: 4) {
                        Image(systemName: vm.sustainEnabled ? "waveform.path.ecg" : "minus.circle")
                            .font(.system(size: 11))
                        Text(vm.sustainEnabled ? "Sustain ON" : "Sustain OFF")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(vm.sustainEnabled ? .accentColor : .secondary.opacity(0.35))
                .foregroundColor(vm.sustainEnabled ? .white : .primary)
                .controlSize(.small)

                Button(action: { vm.panic() }) {
                    HStack(spacing: 4) {
                        Image(systemName: "speaker.slash")
                            .font(.system(size: 11))
                        Text("Silenciar")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .frame(width: 120)
            .padding(8)
            .background(cardBackground)
        }
    }

    // MARK: - Advanced Section (Collapsed by Default)
    private var advancedSection: some View {
        DisclosureGroup(isExpanded: $showAdvanced) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Canal MIDI")
                        .font(.system(size: 11.5))
                    Spacer()
                    Picker("", selection: Binding(
                        get: { vm.channel },
                        set: { vm.setChannel($0) }
                    )) {
                        ForEach(1...16, id: \.self) { ch in
                            Text("Canal \(ch)").tag(ch)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 115)
                }

                Toggle("Pausar piano integrado al abrir un DAW", isOn: Binding(
                    get: { vm.autoMuteForDAW },
                    set: { vm.setAutoMuteForDAW($0) }
                ))
                .font(.system(size: 11.5))

                HStack {
                    Text("Duplicar a")
                        .font(.system(size: 11.5))
                    Spacer()
                    Picker("", selection: Binding(
                        get: { vm.mirrorDestination },
                        set: { vm.setMirrorDestination($0) }
                    )) {
                        Text("Solo puerto virtual").tag(MIDIEndpointRef(0))
                        ForEach(vm.destinations, id: \.endpoint) { dest in
                            Text(dest.name).tag(dest.endpoint)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 195)
                }

                HStack(spacing: 6) {
                    Button("Reactivar señal") { vm.reinitMidiMode() }
                        .disabled(!vm.isConnected)
                    Button("Audio MIDI") { vm.openAudioMIDISetup() }
                    Button("Registro") { vm.openLogFile() }
                }
                .controlSize(.small)
                .buttonStyle(.bordered)
            }
            .padding(.top, 6)
        } label: {
            Text("Opciones avanzadas")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundColor(.secondary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(cardBackground)
    }

    // MARK: - Footer
    private var footerSection: some View {
        HStack {
            Text("Puerto: Creative Prodikeys PC-MIDI")
                .font(.system(size: 10.5))
                .foregroundColor(.secondary)
            Spacer()
            Button("Salir") {
                vm.quitApp()
            }
            .buttonStyle(.plain)
            .font(.system(size: 11.5, weight: .medium))
            .foregroundColor(.secondary)
        }
        .padding(.horizontal, 2)
    }

    private var cardBackground: some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(Color(nsColor: .controlBackgroundColor))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(Color.primary.opacity(0.07), lineWidth: 1)
            )
    }
}

private struct BlackKeySlot: Identifiable {
    let id: UInt8
    let whiteIndex: Int
}

// MARK: - Interactive 37-Key Mini Piano (F2–F5)
private struct MiniPianoView: View {
    let baseMidiNote: UInt8 // Por defecto 41 (F2) -> 37 teclas hasta 77 (F5)
    let activeNotes: Set<UInt8>
    let onPress: (UInt8) -> Void
    let onRelease: (UInt8) -> Void

    private static let isBlackPitchClass: Set<Int> = [1, 3, 6, 8, 10]

    private var whiteNotes: [UInt8] {
        (0..<37).compactMap { offset in
            let n = Int(baseMidiNote) + offset
            guard n <= 127, !Self.isBlackPitchClass.contains(n % 12) else { return nil }
            return UInt8(n)
        }
    }

    private var blackKeySlots: [BlackKeySlot] {
        var result: [BlackKeySlot] = []
        var whiteCount = 0
        for offset in 0..<37 {
            let n = Int(baseMidiNote) + offset
            guard n <= 127 else { break }
            if Self.isBlackPitchClass.contains(n % 12) {
                result.append(BlackKeySlot(id: UInt8(n), whiteIndex: whiteCount))
            } else {
                whiteCount += 1
            }
        }
        return result
    }

    var body: some View {
        GeometryReader { geo in
            let whites = whiteNotes
            let whiteWidth = geo.size.width / CGFloat(max(1, whites.count))
            let blackWidth = whiteWidth * 0.64
            let blackHeight = geo.size.height * 0.60

            ZStack(alignment: .topLeading) {
                HStack(spacing: 1) {
                    ForEach(whites, id: \.self) { note in
                        let pressed = activeNotes.contains(note)
                        RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                            .fill(pressed ? Color.accentColor : Color.white)
                            .overlay(
                                RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                                    .stroke(Color.black.opacity(0.22), lineWidth: 0.6)
                            )
                            .gesture(
                                DragGesture(minimumDistance: 0)
                                    .onChanged { _ in
                                        if !activeNotes.contains(note) { onPress(note) }
                                    }
                                    .onEnded { _ in
                                        onRelease(note)
                                    }
                            )
                    }
                }

                ForEach(blackKeySlots) { slot in
                    let pressed = activeNotes.contains(slot.id)
                    let xPos = CGFloat(slot.whiteIndex) * whiteWidth - (blackWidth / 2.0)
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(pressed ? Color.accentColor : Color(white: 0.14))
                        .overlay(
                            RoundedRectangle(cornerRadius: 2, style: .continuous)
                                .stroke(Color.black.opacity(0.45), lineWidth: 0.5)
                        )
                        .frame(width: blackWidth, height: blackHeight)
                        .offset(x: xPos, y: 0)
                        .gesture(
                            DragGesture(minimumDistance: 0)
                                .onChanged { _ in
                                    if !activeNotes.contains(slot.id) { onPress(slot.id) }
                                }
                                .onEnded { _ in
                                    onRelease(slot.id)
                                }
                        )
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
    }
}
