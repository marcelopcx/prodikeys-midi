import Foundation
import AppKit
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let viewModel: ProdikeysViewModel
    private var statusItem: NSStatusItem!
    private var popover: NSPopover!

    init(verboseConsole: Bool = false, startWithSynth: Bool = true) {
        self.viewModel = ProdikeysViewModel(verboseConsole: verboseConsole, startWithSynth: startWithSynth)
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        setupPopover()
        setupStatusBar()

        viewModel.onStatusIconUpdate = { [weak self] connected in
            self?.updateStatusIcon(connected: connected)
        }
        viewModel.onPinChanged = { [weak self] pinned in
            self?.popover.behavior = pinned ? .applicationDefined : .transient
        }

        viewModel.start()

        // Mostrar el panel al iniciar para acceso inmediato
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            self?.showPopover()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        viewModel.shutdown()
    }

    private func setupPopover() {
        let pop = NSPopover()
        pop.behavior = .transient
        pop.animates = true
        let hosting = NSHostingController(rootView: ProdikeysPopoverView(vm: viewModel))
        hosting.sizingOptions = .preferredContentSize
        pop.contentViewController = hosting
        self.popover = pop
    }

    private func setupStatusBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        updateStatusIcon(connected: false)

        if let button = statusItem.button {
            button.target = self
            button.action = #selector(handleStatusBarClick(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
    }

    private func updateStatusIcon(connected: Bool) {
        guard let button = statusItem.button else { return }
        let symbolName = connected ? "pianokeys.inverse" : "pianokeys"
        if let img = NSImage(systemSymbolName: symbolName, accessibilityDescription: "Prodikeys MIDI") {
            img.isTemplate = true
            button.image = img
        } else {
            button.title = connected ? "🎹" : "MIDI"
        }
        button.toolTip = connected
            ? "Prodikeys MIDI — Conectado"
            : "Prodikeys MIDI — Haz clic para abrir"
    }

    @objc private func handleStatusBarClick(_ sender: AnyObject?) {
        if let event = NSApp.currentEvent, event.type == .rightMouseUp {
            showContextMenu()
            return
        }
        togglePopover()
    }

    private func togglePopover() {
        if popover.isShown {
            popover.performClose(nil)
        } else {
            showPopover()
        }
    }

    private func showPopover() {
        guard let button = statusItem.button else { return }
        viewModel.refreshStatus()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func showContextMenu() {
        let menu = NSMenu()
        let openItem = NSMenuItem(title: "Abrir panel de Prodikeys MIDI", action: #selector(openFromMenu), keyEquivalent: "")
        openItem.target = self
        menu.addItem(openItem)

        let powerTitle = viewModel.isConnected ? "Apagar modo MIDI" : "Encender teclado MIDI"
        let powerItem = NSMenuItem(title: powerTitle, action: #selector(powerFromMenu), keyEquivalent: "")
        powerItem.target = self
        menu.addItem(powerItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Salir", action: #selector(quitFromMenu), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    @objc private func openFromMenu() {
        showPopover()
    }

    @objc private func powerFromMenu() {
        viewModel.toggleUSBCapture()
    }

    @objc private func quitFromMenu() {
        NSApp.terminate(nil)
    }
}
