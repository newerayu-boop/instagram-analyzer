import AppKit
import SwiftUI

signal(SIGPIPE, SIG_IGN)
let args = CommandLine.arguments
func option(_ name: String) -> String? { args.firstIndex(of: name).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } }

if args.contains("--watchdog") { Watchdog.run() }

if args.contains("--status") {
    let t = Date(), r = Hardware.read(), j = ClaudeWatch.jobs()
    print(Model.describe(r), "| крышка закрыта:", r.lidClosed, "| усиленный запрет:", Hardware.systemSleepDisabled())
    j.forEach { print("работает:", $0.name, $0.background ? "(фоном)" : "") }
    print(String(format: "замер за %.0f мс", Date().timeIntervalSince(t) * 1000))
    exit(0)
}

if let what = option("--helper") { print(DeepLock.script(install: what == "install"), terminator: ""); exit(0) }

if args.contains("--selftest") { exit(SelfTest.run() ? 0 : 1) }

let app = NSApplication.shared
app.setActivationPolicy(.accessory)

if let file = option("--icon") { AppIcon.write(file); exit(0) }
if let dir = option("--snapshot") { Snapshot.run(dir); exit(0) }

if let id = Bundle.main.bundleIdentifier,
   NSRunningApplication.runningApplications(withBundleIdentifier: id).contains(where: { $0.processIdentifier != getpid() }) {
    exit(0)     // уже запущено
}
let delegate = AppDelegate(model: Model(simulation: option("--simulate")))
app.delegate = delegate
app.run()
