import AppKit
import CoreAudio
import ServiceManagement

private func audioProperty<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ initial: T) -> T? {
    var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                             mElement: kAudioObjectPropertyElementMain)
    var value = initial
    var size = UInt32(MemoryLayout<T>.size)
    let status = withUnsafeMutablePointer(to: &value) { AudioObjectGetPropertyData(object, &address, 0, nil, &size, $0) }
    return status == noErr ? value : nil
}

func isR7DefaultOutput() -> Bool {
    guard let device = audioProperty(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice, AudioObjectID(0)),
          let name = audioProperty(device, kAudioObjectPropertyName, "" as CFString) else { return false }
    return name as String == "FiiO R7"
}

let knobImage: NSImage = {
    let image = NSImage(named: "MenuBar")!
    image.isTemplate = true
    image.accessibilityDescription = "R7 Volume"
    return image
}()

/// Remembers the pairing code in a file only this user can read.
struct PairingStore {
    private let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/R7Volume")
    private var file: URL { folder.appendingPathComponent("pairing-code") }

    func load() -> String? {
        (try? String(contentsOf: file, encoding: .utf8)).flatMap(normalizePairingCode)
    }

    func save(_ code: String) throws {
        let files = FileManager.default
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        try? files.removeItem(at: file)
        guard files.createFile(atPath: file.path, contents: Data(code.utf8), attributes: [.posixPermissions: 0o600])
        else { throw CocoaError(.fileWriteUnknown) }
    }
}

final class HUD {
    private let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 260, height: 52),
                                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    private let bar = NSProgressIndicator()
    private let label = NSTextField(labelWithString: "")
    private var hide: DispatchWorkItem?

    init() {
        let background = NSVisualEffectView(frame: panel.frame)
        background.material = .hudWindow
        background.state = .active
        background.maskImage = Self.roundedMask(radius: 14)
        let icon = NSImageView(image: knobImage)
        icon.frame = NSRect(x: 14, y: 14, width: 24, height: 24)
        bar.isIndeterminate = false
        bar.minValue = 0
        bar.frame = NSRect(x: 48, y: 16, width: 156, height: 20)
        label.frame = NSRect(x: 210, y: 17, width: 40, height: 18)
        label.alignment = .right
        label.font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        [icon, bar, label].forEach(background.addSubview)
        panel.contentView = background
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.level = .statusBar
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
    }

    /// The blur is drawn behind the window, so rounding the view's layer would leave its square corners showing.
    private static func roundedMask(radius: CGFloat) -> NSImage {
        let side = radius * 2 + 1
        let mask = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        mask.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        mask.resizingMode = .stretch
        return mask
    }

    func show(level: Int, max: Int) {
        bar.maxValue = Double(max)
        bar.doubleValue = Double(level)
        label.stringValue = "\(level)"
        if let screen = NSScreen.main?.visibleFrame {
            panel.setFrameOrigin(NSPoint(x: screen.midX - panel.frame.width / 2, y: screen.minY + 80))
        }
        panel.orderFrontRegardless()
        hide?.cancel()
        let work = DispatchWorkItem { [panel] in panel.orderOut(nil) }
        hide = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: work)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let session = R7Session()
    private let pairing = PairingStore()
    /// A code the R7 has not accepted yet. It replaces the saved one only once it works.
    private var untestedCode: String?
    private let hud = HUD()
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let status = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let login = NSMenuItem(title: "Open at Login", action: #selector(toggleLogin), keyEquivalent: "")
    private var tap: CFMachPort?
    private var router = KeyRouter()

    func applicationDidFinishLaunching(_: Notification) {
        item.button?.image = knobImage
        let menu = NSMenu()
        login.target = self
        let pair = NSMenuItem(title: "Pair with R7…", action: #selector(askForPairingCode), keyEquivalent: "")
        pair.target = self
        menu.items = [status, .separator(), pair, login,
                      NSMenuItem(title: "Quit R7 Volume", action: #selector(NSApplication.terminate), keyEquivalent: "q")]
        item.menu = menu
        session.onState = { [weak self] state in
            self?.refresh()
            self?.settlePairing(state)
        }
        session.onApplied = { [weak self] in self?.hud.show(level: $0, max: $1) }
        if let code = pairing.load() { session.start(key: pairingKey(code)) }
        installTap()
        refresh()
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if !AXIsProcessTrusted() { self.askForAccessibility() }
            if self.session.state == .unpaired { self.askForPairingCode() }
        }
    }

    @objc private func askForPairingCode() {
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 230, height: 24))
        field.placeholderString = "XXXX-XXXX-XXXX-XXXX"
        let alert = NSAlert()
        alert.messageText = "Pair with your R7"
        alert.informativeText = "Open R7 Volume on the R7 and type the code it shows."
        alert.accessoryView = field
        alert.addButton(withTitle: "Pair")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        NSApp.activate(ignoringOtherApps: true)
        while alert.runModal() == .alertFirstButtonReturn {
            guard let code = normalizePairingCode(field.stringValue) else {
                alert.informativeText = "That code isn’t complete. It has 16 letters and numbers."
                continue
            }
            untestedCode = code
            session.start(key: pairingKey(code))
            return
        }
    }

    private func settlePairing(_ state: R7Session.State) {
        guard let code = untestedCode else { return }
        let alert: NSAlert
        switch state {
        case .ready:
            untestedCode = nil
            do { try pairing.save(code); return } catch { alert = NSAlert(error: error) }
        case .denied:
            untestedCode = nil
            alert = NSAlert()
            alert.messageText = "The R7 refused that code"
            alert.informativeText = "Check the code on the R7 and choose “Pair with R7…” to try again."
        default: return
        }
        // Wait for the session to finish changing state before restarting it or blocking on an alert.
        DispatchQueue.main.async { [self] in
            if state == .denied, let saved = pairing.load() { session.start(key: pairingKey(saved)) }
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
        }
    }

    @objc private func askForAccessibility() {
        // Registers the app in the Accessibility list, so there is a switch to turn on.
        AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: false] as CFDictionary)
        let alert = NSAlert()
        alert.messageText = "Let R7 Volume use your volume keys"
        alert.informativeText = "In Accessibility settings, turn on R7 Volume. If it is already on, turn it off and on again. If it isn’t listed, click + and choose it from Applications."
        alert.addButton(withTitle: "Open Accessibility Settings")
        alert.addButton(withTitle: "Not Now")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }

    func applicationWillTerminate(_: Notification) { session.stop() }

    private func refresh() {
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        status.target = self
        status.action = tap == nil ? #selector(askForAccessibility) : nil
        if tap == nil { status.title = "Allow Volume Keys…"; return }
        switch session.state {
        case .unpaired: status.title = "Not paired with an R7"
        case .denied: status.title = "The R7 refused this pairing code"
        case .searching: status.title = "Looking for the R7…"
        case .blocked: status.title = "Allow R7 Volume in Local Network settings"
        case .ready(let level, let max): status.title = "R7 volume \(level) of \(max)"
        }
    }

    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() } else { try SMAppService.mainApp.register() }
        } catch { NSAlert(error: error).runModal() }
        refresh()
    }

    private func installTap() {
        let systemDefined = NSEvent.EventType.systemDefined.rawValue
        let callback: CGEventTapCallBack = { _, type, event, info in
            let app = Unmanaged<AppDelegate>.fromOpaque(info!).takeUnretainedValue()
            return app.handle(type, event) ? nil : Unmanaged.passUnretained(event)
        }
        guard AXIsProcessTrusted(), let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                           eventsOfInterest: CGEventMask(1) << systemDefined, callback: callback,
                                           userInfo: Unmanaged.passUnretained(self).toOpaque())
        else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.installTap() }
            return
        }
        tap = port
        CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, port, 0), .commonModes)
        refresh()
    }

    /// Returns true when the event was a volume key meant for the R7.
    private func handle(_ type: CGEventType, _ event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            router.reset()
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return false
        }
        guard let e = NSEvent(cgEvent: event), e.type == .systemDefined, e.subtype.rawValue == 8,
              let (key, isDown, isRepeat) = decodeMediaKey(e.data1) else { return false }
        let isOurs = router.route(key, isDown: isDown, isRepeat: isRepeat) {
            if case .ready = session.state { return isR7DefaultOutput() }
            return false
        }
        if isOurs, isDown, !(isRepeat && key == .mute), isR7DefaultOutput() { session.press(key) }
        return isOurs
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
