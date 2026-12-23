import AppKit
import SwiftUI

enum SelfTest {
    static func run() -> Bool {
        var failed = 0, total = 0
        func check(_ name: String, _ got: Reason, _ want: Reason) {
            total += 1
            if got != want { failed += 1 }
            print(got == want ? "ок  " : "НЕТ ", name, got == want ? "" : "получил \(got), ждал \(want)")
        }
        let cool = Readings(temperature: 30, percent: 80)
        func with(_ f: (inout Readings) -> Void) -> Readings { var r = cool; f(&r); return r }
        let busy = with { $0.claudeBusy = true }

        var b = Brain()
        check("авто, Claude не работает", b.decide(.auto, cool, now: 0), .idle)
        check("авто, Claude работает", b.decide(.auto, busy, now: 10), .claude)
        check("авто, 2 минуты после работы", b.decide(.auto, cool, now: 130), .grace)
        check("авто, 3 минуты после работы", b.decide(.auto, cool, now: 190), .idle)
        check("вручную включён без Claude", b.decide(.on, cool, now: 200), .manual)
        check("вручную выключен при работе Claude", b.decide(.off, busy, now: 210), .off)

        b = Brain()
        check("44° ещё работает", b.decide(.on, with { $0.temperature = 44 }, now: 0), .manual)
        check("45° выключает ручной режим", b.decide(.on, with { $0.temperature = 45 }, now: 5), .heat)
        check("остыл, но прошло 5 минут", b.decide(.on, cool, now: 305), .heat)
        check("остыл, 11 минут, крышка закрыта", b.decide(.on, with { $0.lidClosed = true }, now: 665), .heat)
        check("остыл, 11 минут, крышка открыта", b.decide(.on, cool, now: 670), .manual)

        b = Brain()
        check("macOS сообщил «горячий» в авто", b.decide(.auto, with { $0.claudeBusy = true; $0.thermal = 2 }, now: 0), .heat)
        check("«тёплый» не мешает работе", { var x = Brain(); return x.decide(.auto, with { $0.claudeBusy = true; $0.thermal = 1 }, now: 0) }(), .claude)
        check("41° через 11 минут ещё рано", b.decide(.auto, with { $0.claudeBusy = true; $0.temperature = 41 }, now: 660), .heat)

        b = Brain()
        check("21 % без зарядки", b.decide(.on, with { $0.percent = 21 }, now: 0), .manual)
        check("20 % без зарядки", b.decide(.on, with { $0.percent = 20 }, now: 5), .battery)
        check("23 % без зарядки", b.decide(.on, with { $0.percent = 23 }, now: 10), .battery)
        check("20 % от сети", b.decide(.on, with { $0.percent = 20; $0.onPower = true }, now: 15), .manual)
        check("датчики молчат", { var x = Brain(); return x.decide(.on, Readings(), now: 0) }(), .manual)
        print("\(total - failed) из \(total)")
        return failed == 0
    }
}

enum Snapshot {
    static func run(_ dir: String) {
        let jobs = [ClaudeJob(id: "1", name: "Отчёт по продажам", background: false),
                    ClaudeJob(id: "2", name: "Расшифровка созвона", background: true)]
        let cases: [(String, Mode, Reason, [ClaudeJob], Readings, String?)] = [
            ("1-avto", .auto, .claude, jobs, Readings(temperature: 31, percent: 74), nil),
            ("2-pokoi", .auto, .idle, [], Readings(temperature: 30, percent: 74), nil),
            ("3-vykl", .off, .off, jobs, Readings(temperature: 30, percent: 74), nil),
            ("4-peregrev", .on, .heat, [], Readings(thermal: 2, temperature: 46, percent: 60, onPower: true), "18:40 выключил из-за перегрева"),
            ("5-zaryad", .auto, .battery, jobs, Readings(temperature: 33, percent: 19), "18:52 выключил из-за низкого заряда")]
        for (name, mode, reason, j, r, event) in cases {
            for dark in [false, true] {
                let m = Model(); m.mode = mode; m.reason = reason; m.jobs = j; m.readings = r; m.lastEvent = event; m.deep = true
                let v = NSHostingView(rootView: Panel(model: m).background(Color(nsColor: .windowBackgroundColor)))
                v.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                v.frame = CGRect(origin: .zero, size: v.fittingSize)
                let w = NSWindow(contentRect: v.frame, styleMask: .borderless, backing: .buffered, defer: false)
                w.appearance = v.appearance; w.contentView = v
                RunLoop.main.run(until: Date().addingTimeInterval(0.15))
                guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { continue }
                v.cacheDisplay(in: v.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(dir)/\(name)-\(dark ? "dark" : "light").png"))
            }
        }
    }
}

/// Нажимает настоящие кнопки в запущенном приложении и печатает результат.
enum UITest {
    static func run(_ d: AppDelegate) {
        var steps: [(String, () -> Void)] = []
        /// Щелчок мышью по одной из трёх кнопок режима.
        func press(_ i: Int) {
            guard let v = d.popover.contentViewController?.view, let w = v.window else { print("панель не открыта"); return }
            let x = 12 + (v.bounds.width - 24) * (CGFloat(i) * 2 + 1) / 6, top: CGFloat = 174
            let p = v.convert(NSPoint(x: x, y: v.isFlipped ? top : v.bounds.height - top), to: nil)
            for t in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                if let e = NSEvent.mouseEvent(with: t, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                              windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { NSApp.postEvent(e, atStart: false) }
            }
        }
        func rightClick() {
            guard let b = d.item.button, let w = b.window else { return }
            let p = b.convert(NSPoint(x: b.bounds.midX, y: b.bounds.midY), to: nil)
            for t in [NSEvent.EventType.rightMouseDown, .rightMouseUp] {
                if let e = NSEvent.mouseEvent(with: t, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                              windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { NSApp.postEvent(e, atStart: false) }
            }
        }
        steps = [("клик по значку", { d.item.button?.performClick(nil) }), ("Включён", { press(1) }), ("Выключен", { press(2) }),
                 ("Авто", { press(0) }), ("правый клик", rightClick), ("правый клик", rightClick)]
        for (i, s) in steps.enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1 + Double(i)) { s.1() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.7 + Double(i)) {
                print("\(s.0): панель \(d.popover.isShown ? "открыта" : "закрыта"), режим \(d.model.mode), состояние \(d.model.reason)")
                if i == steps.count - 1 { d.model.set(.auto); NSApp.terminate(nil) }
            }
        }
    }
}
