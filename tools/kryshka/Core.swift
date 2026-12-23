import Foundation
import CoreGraphics
import IOKit
import IOKit.pwr_mgt

// MARK: - Пороги защиты

enum Limits {
    static let heatStop = 45.0          // °C батареи: выключить
    static let heatResume = 40.0        // °C: можно снова
    static let heatPause = 600.0        // минимум 10 минут остывания
    static let batteryStop = 20         // %: выключить, если нет зарядки
    static let batteryResume = 25       // %: можно снова без зарядки
    static let claudeGrace = 180.0      // 3 минуты после конца работы Claude
    static let stuckSession = 3600.0    // сессия молчит час: считаем зависшей
    static let backgroundMax = 10800.0  // фоновая команда держит Mac не дольше 3 часов
}

enum Mode: String, CaseIterable { case auto, on, off }

enum Reason: Equatable {
    case claude, grace, manual          // Mac не спит
    case idle, off                      // обычный сон
    case heat, battery                  // сработала защита
    var holds: Bool { self == .claude || self == .grace || self == .manual }
    var tripped: Bool { self == .heat || self == .battery }
}

// MARK: - Решение (чистая логика, проверяется через --selftest)

struct Readings {
    var claudeBusy = false
    var thermal = 0                     // 0 норма, 1 тёплый, 2 горячий, 3 критично
    var temperature: Double? = nil
    var percent: Int? = nil
    var onPower = false
    var lidClosed = false
}

struct Brain {
    var lastBusy: Double? = nil
    var heatSince: Double? = nil
    var batteryLock = false

    mutating func decide(_ mode: Mode, _ r: Readings, now: Double) -> Reason {
        if r.claudeBusy { lastBusy = now }

        if r.thermal >= 2 || (r.temperature ?? 0) >= Limits.heatStop {
            heatSince = now
        } else if let since = heatSince,
                  now - since >= Limits.heatPause,
                  (r.temperature ?? 0) <= Limits.heatResume,
                  !r.lidClosed {        // в сумке сам не включится, пока не откроют крышку
            heatSince = nil
        }

        if let p = r.percent {
            if !r.onPower && p <= Limits.batteryStop { batteryLock = true }
            else if r.onPower || p > Limits.batteryResume { batteryLock = false }
        }

        if mode == .off { return .off }
        let recent = lastBusy.map { now - $0 < Limits.claudeGrace } ?? false
        let wanted: Reason = mode == .on ? .manual : r.claudeBusy ? .claude : recent ? .grace : .idle
        if heatSince != nil { return .heat }
        if batteryLock { return .battery }
        return wanted
    }
}

// MARK: - Железо

enum Hardware {
    private static let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
    private static var connection: io_connect_t = {
        var c: io_connect_t = 0
        return IOServiceOpen(root, mach_task_self_, 0, &c) == KERN_SUCCESS ? c : 0
    }()
    private static var assertion: IOPMAssertionID = 0

    /// Запрет сна при закрытой крышке. Сбрасывается при перезагрузке.
    @discardableResult static func blockLidSleep(_ on: Bool) -> Bool {
        guard connection != 0 else { return false }
        var input: [UInt64] = [on ? 1 : 0]
        return IOConnectCallScalarMethod(connection, UInt32(kPMSetClamshellSleepState), &input, 1, nil, nil) == KERN_SUCCESS
    }

    /// Запрет сна от бездействия.
    static func blockIdleSleep(_ on: Bool) {
        if on && assertion == 0 {
            IOPMAssertionCreateWithName(kIOPMAssertPreventUserIdleSystemSleep as CFString,
                                        IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                        "Kryshka" as CFString, &assertion)
        } else if !on && assertion != 0 {
            IOPMAssertionRelease(assertion); assertion = 0
        }
    }

    static func lidClosed() -> Bool {
        IORegistryEntryCreateCFProperty(root, "AppleClamshellState" as CFString, nil, 0)?.takeRetainedValue() as? Bool ?? false
    }

    static func hasExternalDisplay() -> Bool {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16), n: UInt32 = 0
        guard CGGetOnlineDisplayList(16, &ids, &n) == .success else { return false }
        return ids.prefix(Int(n)).contains { CGDisplayIsBuiltin($0) == 0 }
    }

    /// Общий системный выключатель сна (pmset disablesleep).
    static func systemSleepDisabled() -> Bool {
        IORegistryEntryCreateCFProperty(root, "SleepDisabled" as CFString, nil, 0)?.takeRetainedValue() as? Bool ?? false
    }

    static func sleepNow() {
        let port = IOPMFindPowerManagement(mach_port_t(MACH_PORT_NULL))
        IOPMSleepSystem(port); IOServiceClose(port)
    }

    static func read() -> Readings {
        var r = Readings()
        r.thermal = ProcessInfo.processInfo.thermalState.rawValue
        r.lidClosed = lidClosed()
        let b = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard b != 0 else { r.onPower = true; return r }
        defer { IOObjectRelease(b) }
        func value(_ k: String) -> Any? { IORegistryEntryCreateCFProperty(b, k as CFString, nil, 0)?.takeRetainedValue() }
        if let t = value("Temperature") as? Int, (1...10000).contains(t) { r.temperature = Double(t) / 100 }
        if let c = value("CurrentCapacity") as? Int, let m = value("MaxCapacity") as? Int, m > 0 { r.percent = c * 100 / m }
        r.onPower = value("ExternalConnected") as? Bool ?? false
        return r
    }
}

// MARK: - Усиленный запрет сна

/// Обычный запрет macOS может снять сама: например, выдернули зарядку, пока крышка закрыта и подключён монитор.
/// `pmset disablesleep` этому не подвержен, но требует прав администратора и переживает перезагрузку. Поэтому:
/// 1) права выдаются один раз и ровно на две команды; 2) каждое включение Mac сбрасывает запрет;
/// 3) пометка на диске позволяет сторожу и следующему запуску убрать запрет после сбоя.
enum DeepLock {
    static let rule = "/etc/sudoers.d/kryshka"
    static let bootReset = "/Library/LaunchDaemons/local.kryshka.reset.plist"
    static let mark = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Kryshka/sleep-disabled")
    private static var retryAfter = Date.distantPast

    static var installed: Bool { FileManager.default.fileExists(atPath: rule) }
    static var marked: Bool { FileManager.default.fileExists(atPath: mark.path) }

    static func hold() {
        guard installed, !Hardware.systemSleepDisabled(), Date() > retryAfter else { return }
        // Сначала пометка, потом запрет: без неё некому будет его снять
        try? FileManager.default.createDirectory(at: mark.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard (try? Data().write(to: mark)) != nil else { return }
        if !pmset("1") {
            retryAfter = Date().addingTimeInterval(60)
            Log.write("Усиленный запрет сна не включился")
        }
    }

    /// Снимает только свой запрет: чужой, без пометки, не трогает.
    static func release() {
        guard marked else { return }
        if Hardware.systemSleepDisabled() {
            pmset("0")
            for _ in 0..<20 where Hardware.systemSleepDisabled() { usleep(100_000) }
            usleep(200_000)     // ядро применяет настройку чуть позже, чем показывает
        }
        if Hardware.systemSleepDisabled() { Log.write("ВНИМАНИЕ: усиленный запрет сна не снялся, повторю") }
        else { try? FileManager.default.removeItem(at: mark) }
    }

    @discardableResult private static func pmset(_ value: String) -> Bool {
        run("/usr/bin/sudo", ["-n", "/usr/bin/pmset", "-a", "disablesleep", value], timeout: 5) == 0
    }

    /// Ждёт через семафор: waitUntilExit крутил бы цикл событий, и проверка запускалась бы внутри самой себя.
    static func run(_ path: String, _ args: [String], timeout: Double) -> Int32 {
        let p = Process(), done = DispatchSemaphore(value: 0)
        p.executableURL = URL(fileURLWithPath: path); p.arguments = args
        p.standardInput = FileHandle.nullDevice; p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        p.terminationHandler = { _ in done.signal() }
        guard (try? p.run()) != nil else { return -1 }
        guard done.wait(timeout: .now() + timeout) == .success else { p.terminate(); return -1 }
        return p.terminationStatus
    }

    /// Команды для администратора. Показать, ничего не меняя: Kryshka --helper install
    static func script(install: Bool) -> String {
        guard install else {
            return "rm -f \(rule) \(bootReset)\n/usr/bin/pmset -a disablesleep 0\n"
        }
        return """
        set -e
        t=$(/usr/bin/mktemp)
        cat > "$t" <<'PLIST'
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict>
        <key>Label</key><string>local.kryshka.reset</string>
        <key>ProgramArguments</key><array><string>/usr/bin/pmset</string><string>-a</string><string>disablesleep</string><string>0</string></array>
        <key>RunAtLoad</key><true/>
        </dict></plist>
        PLIST
        /usr/bin/install -m 644 -o root -g wheel "$t" \(bootReset)
        echo '#\(getuid()) ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 0, /usr/bin/pmset -a disablesleep 1' > "$t"
        /usr/sbin/visudo -cf "$t" >/dev/null
        /bin/mkdir -p /etc/sudoers.d
        /usr/bin/install -m 440 -o root -g wheel "$t" \(rule)
        rm -f "$t"

        """
    }

    /// Спрашивает пароль обычным окном macOS. Не вызывать из главного потока.
    static func askAdmin(install: Bool) {
        let prompt = install ? "Крышка просит разрешение удерживать Mac от сна, даже когда меняется зарядка."
                             : "Крышка уберёт своё разрешение управлять сном."
        _ = run("/usr/bin/osascript",
                ["-e", "on run argv", "-e", "do shell script (item 1 of argv) with prompt (item 2 of argv) with administrator privileges",
                 "-e", "end run", script(install: install), prompt], timeout: 300)
    }
}

// MARK: - Что делает Claude

struct ClaudeJob: Identifiable, Equatable { let id: String; let name: String; let background: Bool }

enum ClaudeWatch {
    static var base = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude")

    static func jobs(now: Double = Date().timeIntervalSince1970) -> [ClaudeJob] {
        let fm = FileManager.default
        let dir = base.appendingPathComponent("sessions")
        guard let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return [] }
        let procs = processes()
        var result: [ClaudeJob] = []
        for f in files where f.pathExtension == "json" {
            guard let d = try? Data(contentsOf: f),
                  let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                  let pid = (j["pid"] as? Int).map(Int32.init), let sid = j["sessionId"] as? String,
                  let me = procs[pid], isClaude(pid, me.name) else { continue }
            let name = j["name"] as? String ?? "Сессия Claude"
            let shells = procs.filter { $0.value.parent == pid && ["zsh", "bash", "sh"].contains($0.value.name) && isClaudeCommand($0.key) }
            // Старые версии Claude Code не пишут статус: тогда смотрю, пишет ли сессия что-то прямо сейчас
            if j["status"] == nil && now - lastWrite(sid) < 120 {
                result.append(ClaudeJob(id: sid, name: name, background: false)); continue
            }
            if (j["status"] as? String) == "busy" {
                let changed = (j["statusUpdatedAt"] as? Double ?? 0) / 1000
                if !shells.isEmpty || now - max(changed, lastWrite(sid)) < Limits.stuckSession {
                    result.append(ClaudeJob(id: sid, name: name, background: false)); continue
                }
            }
            if shells.contains(where: { now - $0.value.started < Limits.backgroundMax }) {
                result.append(ClaudeJob(id: sid, name: name, background: true))
            }
        }
        return result.sorted { $0.name < $1.name }
    }

    /// Когда сессия или её помощники последний раз что-то записали.
    private static func lastWrite(_ sid: String) -> Double {
        let fm = FileManager.default
        let projects = base.appendingPathComponent("projects")
        func time(_ u: URL) -> Double {
            ((try? fm.attributesOfItem(atPath: u.path))?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        }
        var last = 0.0
        for p in (try? fm.contentsOfDirectory(at: projects, includingPropertiesForKeys: nil)) ?? [] {
            last = max(last, time(p.appendingPathComponent(sid + ".jsonl")))
            let sub = p.appendingPathComponent(sid).appendingPathComponent("subagents")
            for s in (try? fm.contentsOfDirectory(at: sub, includingPropertiesForKeys: nil)) ?? [] { last = max(last, time(s)) }
        }
        return last
    }

    private struct Proc { let parent: Int32; let name: String; let started: Double }

    private static func processes() -> [Int32: Proc] {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0 else { return [:] }
        let stride = MemoryLayout<kinfo_proc>.stride
        size += 64 * stride
        var list = [kinfo_proc](repeating: kinfo_proc(), count: size / stride)
        guard sysctl(&mib, 3, &list, &size, nil, 0) == 0 else { return [:] }
        var out: [Int32: Proc] = [:]
        for k in list.prefix(size / stride) {
            var comm = k.kp_proc.p_comm
            let name = withUnsafeBytes(of: &comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            out[k.kp_proc.p_pid] = Proc(parent: k.kp_eproc.e_ppid, name: name,
                                        started: Double(k.kp_proc.p_un.__p_starttime.tv_sec))
        }
        return out
    }

    /// В Терминале процесс часто называется номером версии («2.1.357»), поэтому смотрю ещё путь и первые аргументы.
    private static func isClaude(_ pid: Int32, _ name: String) -> Bool {
        if name.lowercased().contains("claude") { return true }
        guard let raw = arguments(pid), raw.count > 4 else { return false }
        // Дальше в буфере идёт окружение, его не читаю: там «claude» есть у любой команды, запущенной из Claude
        let argc = raw.prefix(4).enumerated().reduce(0) { $0 | Int($1.element) << (8 * $1.offset) }
        return raw.dropFirst(4).split(separator: 0).prefix(1 + min(argc, 2))
            .contains { String(decoding: $0, as: UTF8.self).lowercased().contains("claude") }
    }

    /// Команды Claude запускаются через снимок оболочки. Серверы MCP сюда не попадают.
    private static func isClaudeCommand(_ pid: Int32) -> Bool {
        arguments(pid)?.range(of: Data("shell-snapshots".utf8)) != nil
    }

    private static func arguments(_ pid: Int32) -> Data? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buf = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buf, &size, nil, 0) == 0 else { return nil }
        return Data(buf.prefix(size))
    }
}

// MARK: - Журнал

enum Log {
    static let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Kryshka.log")
    static func write(_ s: String) {
        let f = DateFormatter(); f.locale = Locale(identifier: "ru_RU"); f.dateFormat = "dd.MM HH:mm:ss"
        let line = Data("\(f.string(from: Date()))  \(s)\n".utf8)
        if let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int, size > 500_000 {
            try? FileManager.default.removeItem(at: url)
        }
        if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(line); try? h.close() }
        else { try? line.write(to: url) }
    }
}

// MARK: - Сторож: вернёт обычный сон, если приложение упало или зависло

enum Watchdog {
    static func run() -> Never {
        for s in [SIGINT, SIGTERM, SIGHUP] { signal(s, SIG_IGN) }
        setsid()
        var p = pollfd(fd: 0, events: Int16(POLLIN), revents: 0)
        var buf = [UInt8](repeating: 0, count: 64)
        var held = false            // держало ли приложение Mac, когда последний раз отзывалось
        while true {
            let n = poll(&p, 1, 60_000)
            if n == 0 { release(); continue }                            // приложение зависло
            if n < 0 { if errno == EINTR { continue }; break }
            let got = Darwin.read(0, &buf, 64)
            if got <= 0 { break }                                       // приложение закрылось
            held = buf[got - 1] == 1
        }
        release()
        // Обычно macOS засыпает сама. Это запасной вариант, если приложение упало при закрытой крышке
        if held && Hardware.lidClosed() && !Hardware.hasExternalDisplay() {
            sleep(20)
            if Hardware.lidClosed() && !Hardware.hasExternalDisplay() { Hardware.sleepNow() }
        }
        exit(0)
    }
    /// Порядок важен: сняв запрет крышки последним, macOS сразу проверит её и уснёт.
    private static func release() { DeepLock.release(); Hardware.blockLidSleep(false) }
}

final class WatchdogLink {
    private var process: Process?
    private var pipe = Pipe()
    func beat(holding: Bool) {
        if process?.isRunning != true {
            pipe = Pipe()
            let p = Process()
            p.executableURL = Bundle.main.executableURL
            p.arguments = ["--watchdog"]
            p.standardInput = pipe
            try? p.run()
            process = p
        }
        var b: UInt8 = holding ? 1 : 0
        _ = Darwin.write(pipe.fileHandleForWriting.fileDescriptor, &b, 1)
    }
}
