import AppKit
import SwiftUI
import ServiceManagement

// MARK: - Состояние

final class Model: ObservableObject {
    @Published var mode: Mode
    @Published var reason: Reason = .idle
    @Published var readings = Readings()
    @Published var jobs: [ClaudeJob] = []
    @Published var lastEvent: String?
    @Published var atLogin = false
    @Published var deep = DeepLock.installed

    private var brain = Brain()
    private let watchdog = WatchdogLink()
    private var timer: Timer?
    private var activity: NSObjectProtocol?
    private var releasedWithLidClosed: Date?
    private var lastAliveLog = Date.distantPast
    private var first = true
    private let simulation: String?
    var onChange: () -> Void = {}

    init(simulation: String? = nil) {
        self.simulation = simulation
        // «Включён» не переживает перезапуск, чтобы о нём не забыть
        mode = UserDefaults.standard.string(forKey: "mode") == "off" ? .off : .auto
    }

    func start() {
        activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Kryshka")
        let c = NSWorkspace.shared.notificationCenter
        c.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            let failed = self.reason.holds && Hardware.lidClosed()
            Log.write(failed ? "ВНИМАНИЕ: Mac засыпает, хотя сон запрещён" : "Mac засыпает")
            if failed { self.lastEvent = "\(Self.clock()) Mac уснул, хотя сон был запрещён" }
        }
        c.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Log.write("Mac проснулся"); self?.tick()
        }
        NotificationCenter.default.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main) { [weak self] _ in self?.tick() }
        atLogin = SMAppService.mainApp.status == .enabled
        Log.write("Запуск, режим \(mode.rawValue)")
        tick()
        let t = Timer(timeInterval: 5, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func set(_ m: Mode) {
        guard m != mode else { return }
        mode = m
        UserDefaults.standard.set(m.rawValue, forKey: "mode")
        Log.write("Режим: \(m.rawValue)")
        tick()
    }

    func setAtLogin(_ on: Bool) {
        do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } }
        catch { Log.write("Автозапуск: \(error.localizedDescription)") }
        atLogin = SMAppService.mainApp.status == .enabled
    }

    /// Удерживать Mac и при смене зарядки. Нужен пароль администратора: один раз, чтобы включить, и один, чтобы убрать.
    func setDeep(_ on: Bool) {
        DispatchQueue.global().async {
            DeepLock.askAdmin(install: on)
            DispatchQueue.main.async {
                self.deep = DeepLock.installed
                Log.write("Усиленный запрет сна: \(self.deep ? "разрешён" : "выключен")")
                self.tick()
            }
        }
    }

    func stop() {
        DeepLock.release()
        Hardware.blockLidSleep(false); Hardware.blockIdleSleep(false)
        Log.write("Выход, обычный сон возвращён")
    }

    func tick() {
        watchdog.beat(holding: reason.holds)
        var r = Hardware.read()
        var j = ClaudeWatch.jobs()
        if let simulation { Self.simulate(simulation, &r, &j) }
        r.claudeBusy = !j.isEmpty

        let was = reason, wasClosed = readings.lidClosed
        let now = brain.decide(mode, r, now: Date().timeIntervalSince1970)
        // Пока держим, повторяем каждый раз: сторож мог снять запрет после зависания
        var ok = true
        if now.holds {
            ok = Hardware.blockLidSleep(true)
            DeepLock.hold()
        } else if was.holds || first || DeepLock.marked {
            DeepLock.release()      // раньше, чем запрет крышки: иначе macOS не заметит, что пора спать
            Hardware.blockLidSleep(false)
        }
        first = false
        if now.holds != was.holds { watchdog.beat(holding: now.holds) }
        Hardware.blockIdleSleep(now.holds)

        if now != was {
            Log.write("\(was) → \(now) · \(Self.describe(r)) · задач Claude: \(j.count)")
            if now.tripped {
                lastEvent = "\(Self.clock()) " + (now == .heat ? "выключил из-за перегрева" : "выключил из-за низкого заряда")
            }
            if was.holds && !now.holds && r.lidClosed { releasedWithLidClosed = Date() }
        }
        if !ok && now.holds { lastEvent = "macOS не принял запрет сна" }

        if r.lidClosed != wasClosed {
            Log.write(r.lidClosed ? "Крышка закрыта, \(now.holds ? "Mac работает" : "Mac уснёт")" : "Крышка открыта")
            if r.lidClosed && now.holds && !Hardware.hasExternalDisplay() { lockScreen() }
        }
        if r.lidClosed && Date().timeIntervalSince(lastAliveLog) > 60 {
            lastAliveLog = Date()
            Log.write("Крышка закрыта, Mac не спит · \(Self.describe(r))")
        }
        // Обычно macOS засыпает сам, как только запрет снят. Это запасной вариант.
        if let since = releasedWithLidClosed {
            if now.holds || !r.lidClosed || Hardware.hasExternalDisplay() { releasedWithLidClosed = nil }
            else if Date().timeIntervalSince(since) > 20 {
                releasedWithLidClosed = nil
                Log.write("Усыпляю Mac сам"); Hardware.sleepNow()
            }
        }

        readings = r; jobs = j; reason = now
        onChange()
    }

    /// Гасит экран: дальше macOS блокирует его по вашим настройкам, как при обычном сне.
    private func lockScreen() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pmset"); p.arguments = ["displaysleepnow"]
        try? p.run()
    }

    static func describe(_ r: Readings) -> String {
        "батарея \(r.temperature.map { String(format: "%.0f°", $0) } ?? "?"), нагрев \(r.thermal), заряд \(r.percent.map { "\($0) %" } ?? "?")\(r.onPower ? ", от сети" : "")"
    }
    static func clock() -> String { let f = DateFormatter(); f.dateFormat = "HH:mm"; return f.string(from: Date()) }

    /// Только для испытаний: подставляет показания из файла.
    private static func simulate(_ path: String, _ r: inout Readings, _ j: inout [ClaudeJob]) {
        guard let d = FileManager.default.contents(atPath: path),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return }
        if let v = o["thermal"] as? Int { r.thermal = v }
        if let v = o["temperature"] as? Double { r.temperature = v }
        if let v = o["percent"] as? Int { r.percent = v }
        if let v = o["onPower"] as? Bool { r.onPower = v }
        if let v = o["jobs"] as? Int { j = (0..<v).map { ClaudeJob(id: "\($0)", name: "Проверка \($0 + 1)", background: false) } }
    }
}

// MARK: - Приложение

final class AppDelegate: NSObject, NSApplicationDelegate {
    let model: Model
    private(set) var item: NSStatusItem!
    let popover = NSPopover()
    init(model: Model) { self.model = model }

    func applicationDidFinishLaunching(_ n: Notification) {
        // Первый запуск: место рядом с батареей, иначе значок попадает под вырез камеры.
        // Дальше место можно менять самому: Command + перетащить.
        let place = "NSStatusItem Preferred Position Kryshka"
        if UserDefaults.standard.object(forKey: place) == nil { UserDefaults.standard.set(340, forKey: place) }
        item = NSStatusBar.system.statusItem(withLength: 20)
        item.autosaveName = "Kryshka"
        item.button?.target = self
        item.button?.action = #selector(clicked)
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        popover.behavior = .transient
        let host = NSHostingController(rootView: Panel(model: model))
        host.sizingOptions = .preferredContentSize
        popover.contentViewController = host
        model.onChange = { [weak self] in self?.redraw() }
        model.start()
        if CommandLine.arguments.contains("--open") { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.clicked() } }
        if CommandLine.arguments.contains("--uitest") { UITest.run(self) }
    }

    func applicationWillTerminate(_ n: Notification) { model.stop() }

    private func redraw() {
        let image = NSImage(systemSymbolName: Look.symbol(model.reason), accessibilityDescription: Look.hint(model.reason))
            .flatMap { $0.withSymbolConfiguration(.init(pointSize: model.reason.holds ? 16 : 14, weight: .medium)) }
        image?.isTemplate = true
        item.button?.image = image
        item.button?.appearsDisabled = model.reason == .off
        item.button?.toolTip = Look.hint(model.reason)
    }

    /// Левый клик открывает панель, правый сразу включает или выключает.
    @objc private func clicked() {
        guard let button = item.button else { return }
        if NSApp.currentEvent?.type == .rightMouseUp { model.set(model.reason.holds ? .off : .on); return }
        if popover.isShown { popover.performClose(nil); return }
        model.tick()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        NSApp.activate(ignoringOtherApps: true)
        popover.contentViewController?.view.window?.makeKey()
    }
}
