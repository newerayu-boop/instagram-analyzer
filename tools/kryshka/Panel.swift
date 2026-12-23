import AppKit
import SwiftUI

// MARK: - Значки и слова состояний

enum Look {
    static func symbol(_ r: Reason) -> String {
        switch r {
        case .claude, .grace, .manual: return "airplane.circle.fill"
        case .idle, .off: return "airplane"
        case .heat: return "thermometer.high"
        case .battery: return "battery.25percent"
        }
    }
    static func hint(_ r: Reason) -> String {
        switch r {
        case .claude, .grace, .manual: return "Крышка: Mac не уснёт"
        case .idle: return "Крышка: авто, Claude не работает"
        case .off: return "Крышка: выключено"
        case .heat: return "Крышка: остановлено из-за перегрева"
        case .battery: return "Крышка: остановлено, мало заряда"
        }
    }
    static func title(_ r: Reason) -> String {
        switch r {
        case .claude, .grace, .manual: return "Mac не уснёт"
        case .idle: return "Обычный сон"
        case .off: return "Выключено"
        case .heat: return "Перегрев"
        case .battery: return "Мало заряда"
        }
    }
    static func detail(_ r: Reason) -> String {
        switch r {
        case .claude: return "Claude работает, крышку можно закрыть"
        case .grace: return "Claude закончил, жду ещё 3 минуты"
        case .manual: return "Включено вручную, крышку можно закрыть"
        case .idle: return "Включусь сам, когда Claude начнёт работать"
        case .off: return "Mac уснёт, даже если Claude работает"
        case .heat: return "Включусь снова, когда Mac остынет, а крышка будет открыта"
        case .battery: return "Подключите зарядку, и включусь снова"
        }
    }
    /// Небо: день, сумерки, ночь, закат.
    static func sky(_ r: Reason) -> [Color] {
        func c(_ h: UInt32) -> Color {
            Color(red: Double(h >> 16 & 255) / 255, green: Double(h >> 8 & 255) / 255, blue: Double(h & 255) / 255)
        }
        switch r {
        case .claude, .grace, .manual: return [c(0x3E9BF5), c(0x0A5BD0)]
        case .idle: return [c(0x7386A3), c(0x46566F)]
        case .off: return [c(0x2A2F4F), c(0x10132A)]
        case .heat: return [c(0xE8622E), c(0xB01F2E)]
        case .battery: return [c(0xC9780F), c(0x8F4A08)]
        }
    }
}

// MARK: - Панель

struct Panel: View {
    @ObservedObject var model: Model
    @Environment(\.accessibilityReduceMotion) private var calm

    var body: some View {
        VStack(spacing: 10) {
            Sky(reason: model.reason)
            ModeSwitch(mode: model.mode) { model.set($0) }
                .padding(.vertical, 2)
            if !model.jobs.isEmpty { JobList(jobs: model.jobs) }
            HStack(spacing: 10) {
                Ring(value: heatShare, color: heatColor, symbol: "thermometer.medium", big: heatNumber, small: heatWord)
                Ring(value: Double(model.readings.percent ?? 0) / 100, color: chargeColor,
                     symbol: model.readings.onPower ? "bolt.fill" : "battery.100percent",
                     big: model.readings.percent.map { "\($0) %" } ?? "нет",
                     small: model.readings.onPower ? "от сети" : "стоп \(Limits.batteryStop) %")
            }
            if let e = model.lastEvent {
                Text(e).font(.system(size: 11)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 4)
            }
            footer
        }
        .padding(12)
        .frame(width: 304)
        .animation(calm ? nil : .spring(response: 0.35, dampingFraction: 0.82), value: model.mode)
        .animation(calm ? nil : .easeInOut(duration: 0.4), value: model.reason)
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("Держать и при смене зарядки", isOn: Binding(get: { model.deep }, set: { model.setDeep($0) }))
                .help("Mac не уснёт, даже если отключить зарядку при закрытой крышке. Один раз спросит пароль от Mac.")
            HStack(spacing: 8) {
                Toggle("Запускать при входе", isOn: Binding(get: { model.atLogin }, set: { model.setAtLogin($0) }))
                Spacer()
                Button("Выйти") { NSApp.terminate(nil) }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                    .help("Выйти из приложения. Обычный сон вернётся.")
            }
        }
        .toggleStyle(.switch).controlSize(.mini).font(.system(size: 12))
        .padding(.horizontal, 4).padding(.top, 2)
    }

    private var hot: Bool { model.readings.thermal >= 2 || (model.readings.temperature ?? 0) >= Limits.heatStop }
    private var heatShare: Double { min(max(((model.readings.temperature ?? 20) - 15) / (Limits.heatStop - 15), 0.04), 1) }
    private var heatColor: Color { hot ? .red : model.readings.thermal == 1 || (model.readings.temperature ?? 0) >= 40 ? .orange : .green }
    private var heatNumber: String { model.readings.temperature.map { "\(Int($0.rounded()))°" } ?? "нет" }
    private var heatWord: String { hot ? "остываю" : "стоп \(Int(Limits.heatStop))°" }
    private var chargeColor: Color {
        let p = model.readings.percent ?? 100
        return model.readings.onPower || p > 30 ? .green : p > Limits.batteryStop ? .orange : .red
    }
}

/// Карточка состояния, как в «Погоде».
struct Sky: View {
    let reason: Reason

    var body: some View {
        ZStack(alignment: .topLeading) {
            LinearGradient(colors: Look.sky(reason), startPoint: .topTrailing, endPoint: .bottomLeading)
            scenery
            VStack(alignment: .leading, spacing: 3) {
                Spacer(minLength: 0)
                Text(Look.title(reason)).font(.system(size: 19, weight: .semibold))
                Text(Look.detail(reason)).font(.system(size: 12, weight: .medium)).opacity(0.92)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(.white)
            .padding(14)
        }
        .frame(height: 128)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var scenery: some View {
        GeometryReader { g in
            let w = g.size.width
            switch reason {
            case .off:
                ForEach(0..<9, id: \.self) { i in
                    Circle().fill(.white.opacity(i % 3 == 0 ? 0.9 : 0.45))
                        .frame(width: i % 3 == 0 ? 2.5 : 1.5)
                        .position(x: w * [0.08, 0.2, 0.31, 0.42, 0.5, 0.6, 0.68, 0.93, 0.95][i], y: [22, 46, 16, 38, 20, 50, 14, 20, 62][i])
                }
                Image(systemName: "moon.fill").font(.system(size: 30)).foregroundStyle(.white.opacity(0.92)).position(x: w - 46, y: 38)
            case .heat, .battery:
                Image(systemName: Look.symbol(reason)).font(.system(size: 34, weight: .medium))
                    .foregroundStyle(.white.opacity(0.95)).position(x: w - 42, y: 40)
            case .idle:
                cloud(46, 0.14).position(x: w * 0.3, y: 30)
                cloud(30, 0.12).position(x: w * 0.62, y: 48)
                Image(systemName: "airplane").font(.system(size: 34, weight: .medium)).foregroundStyle(.white.opacity(0.9)).position(x: w - 44, y: 40)
            default:
                cloud(58, 0.2).position(x: w * 0.2, y: 26)
                cloud(34, 0.16).position(x: w * 0.93, y: 86)
                Path { p in
                    p.move(to: CGPoint(x: w * 0.34, y: 66))
                    p.addQuadCurve(to: CGPoint(x: w - 74, y: 47), control: CGPoint(x: w * 0.6, y: 70))
                }
                .stroke(LinearGradient(colors: [.white.opacity(0), .white.opacity(0.75)], startPoint: .leading, endPoint: .trailing),
                        style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [1, 6]))
                Image(systemName: "airplane").font(.system(size: 38, weight: .medium)).foregroundStyle(.white)
                    .rotationEffect(.degrees(-24)).shadow(color: .black.opacity(0.18), radius: 6, y: 5)
                    .position(x: w - 50, y: 38)
            }
        }
        .accessibilityHidden(true)
    }
    private func cloud(_ size: CGFloat, _ alpha: Double) -> some View {
        Image(systemName: "cloud.fill").font(.system(size: size)).foregroundStyle(.white.opacity(alpha))
    }
}

/// Выбор режима, как шумоподавление у AirPods.
struct ModeSwitch: View {
    let mode: Mode
    let pick: (Mode) -> Void
    @Namespace private var space
    private let items: [(Mode, String, String)] = [(.auto, "Авто", "sparkles"), (.on, "Включён", "airplane"), (.off, "Выключен", "moon.fill")]

    var body: some View {
        VStack(spacing: 5) {
            HStack(spacing: 0) {
                ForEach(items, id: \.0) { m, name, symbol in
                    Button { pick(m) } label: {
                        Image(systemName: symbol).font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(m == mode ? AnyShapeStyle(.white) : AnyShapeStyle(.secondary))
                            .frame(maxWidth: .infinity).frame(height: 38)
                            .background {
                                if m == mode {
                                    Capsule().fill(m == .off ? Color(nsColor: .systemGray) : .blue)
                                        .matchedGeometryEffect(id: "thumb", in: space)
                                }
                            }
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(name)
                    .accessibilityAddTraits(m == mode ? .isSelected : [])
                }
            }
            .padding(3)
            .background(.primary.opacity(0.08), in: Capsule())
            HStack(spacing: 0) {
                ForEach(items, id: \.0) { m, name, _ in
                    Text(name).font(.system(size: 11, weight: m == mode ? .semibold : .regular))
                        .foregroundStyle(m == mode ? .primary : .secondary).frame(maxWidth: .infinity)
                }
            }
            .accessibilityHidden(true)
        }
    }
}

struct JobList: View {
    let jobs: [ClaudeJob]
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("Сейчас работает в Claude").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
            ForEach(jobs.prefix(4)) { job in
                HStack(spacing: 8) {
                    Circle().fill(.blue).frame(width: 6, height: 6)
                    Text(job.name).lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: 4)
                    if job.background { Text("фоном").foregroundStyle(.secondary) }
                }
                .font(.system(size: 12.5))
            }
            if jobs.count > 4 { Text("и ещё \(jobs.count - 4)").font(.system(size: 12)).foregroundStyle(.secondary) }
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading).tile()
    }
}

/// Кольцо, как в виджете «Аккумуляторы».
struct Ring: View {
    let value: Double, color: Color, symbol: String, big: String, small: String
    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                Circle().stroke(.primary.opacity(0.1), lineWidth: 4.5)
                Circle().trim(from: 0, to: value)
                    .stroke(color, style: StrokeStyle(lineWidth: 4.5, lineCap: .round)).rotationEffect(.degrees(-90))
                Image(systemName: symbol).font(.system(size: 13, weight: .semibold))
            }
            .frame(width: 38, height: 38)
            VStack(alignment: .leading, spacing: 0) {
                Text(big).font(.system(size: 18, weight: .semibold, design: .rounded)).monospacedDigit()
                Text(small).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).fixedSize()
            }
            Spacer(minLength: 0)
        }
        .padding(11).tile()
        .accessibilityElement(children: .combine)
    }
}

private extension View {
    func tile() -> some View { background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 16, style: .continuous)) }
}

// MARK: - Иконка приложения

enum AppIcon {
    private struct Art: View {
        var body: some View {
            ZStack {
                LinearGradient(colors: [Color(red: 0.36, green: 0.70, blue: 1), Color(red: 0.03, green: 0.33, blue: 0.80)], startPoint: .top, endPoint: .bottom)
                Image(systemName: "cloud.fill").font(.system(size: 330)).foregroundStyle(.white.opacity(0.22)).offset(x: -210, y: 230)
                Image(systemName: "cloud.fill").font(.system(size: 200)).foregroundStyle(.white.opacity(0.16)).offset(x: 260, y: -250)
                Image(systemName: "airplane").font(.system(size: 470, weight: .medium)).foregroundStyle(.white)
                    .rotationEffect(.degrees(-38)).shadow(color: .black.opacity(0.25), radius: 26, y: 22)
            }
            .frame(width: 824, height: 824)
            .clipShape(RoundedRectangle(cornerRadius: 186, style: .continuous))
            .frame(width: 1024, height: 1024)
        }
    }
    static func write(_ path: String) {
        MainActor.assumeIsolated {
            let r = ImageRenderer(content: Art()); r.scale = 1
            guard let cg = r.cgImage else { return }
            try? NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        }
    }
}
