import AppKit
import SwiftUI
import Charts
import BatLimitCore

// Панель мониторинга: заряд во времени, состояние батареи и главные
// потребители энергии. Данные читаются напрямую из IORegistry и из истории,
// которую ведёт служба, — привилегии для этого не нужны.

final class MonitorModel: ObservableObject {
    @Published var battery: BatteryInfo?
    @Published var status: Status?
    @Published var history: [HistoryPoint] = []
    @Published var processes: [ProcessEnergy] = []
    @Published var isLoadingProcesses = false
    @Published var watts: Double?
    /// Мощность по pid — обновляется каждую секунду, отдельно от самого
    /// списка процессов: он пересобирается куда реже.
    @Published var processWatts: [Int: Double] = [:]

    @Published var hours: Double = 24 {
        didSet { reloadHistory() }
    }

    private var timer: Timer?
    private var powerTimer: Timer?
    private var processTick = 0
    /// Счётчик мощности живёт, только пока открыта панель: держать открытым
    /// соединение с SMC ради закрытого окна незачем.
    private var powerMeter: PowerMeter?
    private var processPower: ProcessPower?
    /// Обход всех процессов занимает несколько миллисекунд — немного, но
    /// каждую секунду дёргать этим главный поток незачем. Очередь
    /// последовательная: замеры считают разницу с предыдущим и не должны
    /// накладываться друг на друга.
    private let processPowerQueue = DispatchQueue(label: "batlimit.process-power",
                                                  qos: .utility)

    func start() {
        refresh()
        reloadHistory()
        reloadProcesses()
        powerMeter = PowerMeter()
        processPower = ProcessPower()
        refreshPower()
        // Режим .common, а не .default: иначе панель замирает на всё время,
        // пока крутят колесо или тянут за край окна.
        let ticker = Timer(timeInterval: 5, repeats: true) { [weak self] _ in
            self?.tick()
        }
        RunLoop.main.add(ticker, forMode: .common)
        timer = ticker

        // Мощность меняется быстро, и её значение SMC пересчитывает раз в
        // секунду — опрашиваем отдельным таймером, а не вместе с остальным.
        let powerTicker = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            self?.refreshPower()
        }
        RunLoop.main.add(powerTicker, forMode: .common)
        powerTimer = powerTicker
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        powerTimer?.invalidate()
        powerTimer = nil
        powerMeter = nil
        processPower = nil
        isLoadingProcesses = false
    }

    /// Насколько назад реально хватает истории.
    var historySpan: TimeInterval {
        guard let first = history.first, let last = history.last else { return 0 }
        return last.t - first.t
    }

    private func tick() {
        refresh()
        reloadHistory()
        // top отнимает пару секунд, поэтому опрашиваем его реже остального.
        processTick += 1
        if processTick % 4 == 0 { reloadProcesses() }
    }

    private func refresh() {
        battery = Battery.read()
        status = Status.load()
    }

    private func refreshPower() {
        watts = powerMeter?.read()
        guard let sampler = processPower else { return }
        processPowerQueue.async { [weak self] in
            let sample = sampler.sample()
            guard !sample.isEmpty else { return }
            DispatchQueue.main.async { self?.processWatts = sample }
        }
    }

    private func reloadHistory() {
        history = History.load(hours: hours)
    }

    private func reloadProcesses() {
        guard !isLoadingProcesses else { return }
        isLoadingProcesses = true
        // top блокирует поток на пару секунд — уводим его с главного.
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let list = EnergyUsage.topProcesses(limit: 8)
            DispatchQueue.main.async {
                self?.processes = list
                self?.isLoadingProcesses = false
            }
        }
    }

    /// Отрезки времени, когда шла зарядка, — подсветка под графиком.
    var chargingSpans: [(start: Date, end: Date)] {
        var spans: [(Date, Date)] = []
        var start: Date?
        for point in history {
            if point.c, start == nil {
                start = point.date
            } else if !point.c, let began = start {
                spans.append((began, point.date))
                start = nil
            }
        }
        if let began = start, let last = history.last {
            spans.append((began, last.date))
        }
        return spans
    }
}

struct MonitorView: View {
    @ObservedObject var model: MonitorModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                tiles
                chartSection
                processSection
            }
            .padding(20)
        }
        .frame(minWidth: 700, minHeight: 560)
    }

    // MARK: - Шапка

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(L("menu.percent", model.battery?.percentage ?? 0))
                .font(.system(size: 42, weight: .medium, design: .rounded))
                .monospacedDigit()
            VStack(alignment: .leading, spacing: 2) {
                Text(model.status?.localizedPhase ?? L("monitor.noService"))
                    .font(.headline)
                if let remaining = remainingText {
                    Text(remaining).font(.subheadline).foregroundStyle(.secondary)
                }
            }
            Spacer()
        }
    }

    private var remainingText: String? {
        guard let minutes = model.status?.minutesRemaining else { return nil }
        let text = minutes >= 60 ? L("monitor.duration.hoursMinutes", minutes / 60, minutes % 60)
                                 : L("monitor.duration.minutes", minutes)
        return (model.battery?.isCharging ?? false)
            ? L("monitor.timeToFull", text)
            : L("monitor.timeToEmpty", text)
    }

    // MARK: - Плитки

    private var none: String { L("monitor.value.none") }

    private var tiles: some View {
        HStack(spacing: 12) {
            tile(L("monitor.tile.power"), model.watts.map { L("monitor.value.watts", $0) } ?? none)
                .help(L("monitor.tile.power.help"))
            tile(L("monitor.tile.cycles"), model.battery?.cycleCount.map(String.init) ?? none)
            tile(L("monitor.tile.health"),
                 model.battery?.health.map { L("monitor.value.percent", $0) } ?? none)
            tile(L("monitor.tile.capacity"),
                 model.battery?.maxCapacity.map { L("monitor.value.mah", $0) } ?? none)
            tile(L("monitor.tile.temperature"),
                 model.battery?.temperature.map { L("monitor.value.celsius", $0) } ?? none)
        }
        // Плитки делят фон, но не сливаются: зазор слияния меньше промежутка между ними.
        .glassGroup(spacing: 0)
    }

    private func tile(_ caption: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(caption).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title3).monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .glassCard()
    }

    // MARK: - График

    private var chartSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(L("monitor.chart.title")).font(.headline)
                Spacer()
                Picker("", selection: $model.hours) {
                    Text(L("monitor.chart.range.6h")).tag(6.0)
                    Text(L("monitor.chart.range.24h")).tag(24.0)
                    Text(L("monitor.chart.range.3d")).tag(72.0)
                }
                .pickerStyle(.segmented)
                .frame(width: 200)
                .labelsHidden()
            }

            if model.history.count < 2 {
                Text(L("monitor.chart.empty"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 200)
                    .glassCard(fallbackOpacity: 0.3)
            } else {
                chart.frame(height: 220)
                Text(historyNote).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var historyNote: String {
        let hours = model.historySpan / 3600
        let collected = hours >= 1
            ? L("monitor.history.hours", hours)
            : L("monitor.history.minutes", Int(model.historySpan / 60))
        return model.historySpan < model.hours * 3600
            ? L("monitor.history.partial", collected)
            : L("monitor.history.full", collected)
    }

    /// Ось времени задаётся выбранным диапазоном, а не тем, сколько точек
    /// успело накопиться: иначе переключение 6 ч / 24 ч / 3 дня не давало
    /// видимого эффекта, пока история короткая.
    private var xDomain: ClosedRange<Date> {
        let now = Date()
        return now.addingTimeInterval(-model.hours * 3600)...now
    }

    private var chart: some View {
        Chart {
            // Полосы под периодами, когда батарея заряжалась
            ForEach(Array(model.chargingSpans.enumerated()), id: \.offset) { _, span in
                RectangleMark(xStart: .value("с", span.start),
                              xEnd: .value("по", span.end),
                              yStart: .value("низ", 0),
                              yEnd: .value("верх", 100))
                    .foregroundStyle(.green.opacity(0.12))
            }

            ForEach(model.history, id: \.t) { point in
                AreaMark(x: .value("Время", point.date),
                         y: .value("Заряд", point.p))
                    .foregroundStyle(.linearGradient(
                        colors: [Color.accentColor.opacity(0.35), Color.accentColor.opacity(0.03)],
                        startPoint: .top, endPoint: .bottom))
                    .interpolationMethod(.monotone)

                LineMark(x: .value("Время", point.date),
                         y: .value("Заряд", point.p))
                    .foregroundStyle(Color.accentColor)
                    .interpolationMethod(.monotone)
            }

            if let low = model.status?.low, let high = model.status?.high,
               model.status?.mode == .auto {
                RuleMark(y: .value("Нижний порог", low))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    .foregroundStyle(.orange.opacity(0.7))
                RuleMark(y: .value("Верхний порог", high))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    .foregroundStyle(.orange.opacity(0.7))
            }
        }
        .chartXScale(domain: xDomain)
        .chartYScale(domain: 0...100)
        .chartYAxis {
            AxisMarks(values: [0, 25, 50, 75, 100]) { value in
                AxisGridLine()
                AxisValueLabel { if let v = value.as(Int.self) { Text(L("monitor.chart.axis.percent", v)) } }
            }
        }
        .chartXAxis {
            AxisMarks(preset: .aligned) { value in
                AxisGridLine()
                AxisValueLabel {
                    if let date = value.as(Date.self) {
                        Text(date, format: model.hours > 24
                             ? .dateTime.day().month(.abbreviated).hour()
                             : .dateTime.hour().minute())
                    }
                }
            }
        }
    }

    // MARK: - Потребители энергии

    private var processSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(L("monitor.processes.title")).font(.headline)
                if let leader = model.processes.first {
                    Text(L("monitor.processes.leader", leader.name))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if model.isLoadingProcesses {
                    ProgressView().controlSize(.small)
                }
                Spacer()
            }

            if model.processes.isEmpty {
                Text(model.isLoadingProcesses ? L("monitor.processes.loading")
                                              : L("monitor.processes.empty"))
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                VStack(spacing: 6) {
                    ForEach(Array(model.processes.enumerated()), id: \.element.id) { index, process in
                        processRow(process, isLeader: index == 0)
                    }
                }
            }

            Text(L("monitor.processes.note"))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func processRow(_ process: ProcessEnergy, isLeader: Bool) -> some View {
        let maxImpact = model.processes.map(\.impact).max() ?? 1
        return HStack(spacing: 10) {
            Text(process.name)
                .lineLimit(1)
                .fontWeight(isLeader ? .semibold : .regular)
                .frame(width: 180, alignment: .leading)
            GeometryReader { geometry in
                let ratio = maxImpact > 0 ? process.impact / maxImpact : 0
                RoundedRectangle(cornerRadius: 4)
                    .fill(Color.accentColor.opacity(isLeader ? 1 : 0.55))
                    .frame(width: max(2, geometry.size.width * ratio))
            }
            .frame(height: 14)
            Text(MonitorView.wattsText(model.processWatts[process.id]))
                .monospacedDigit()
                .font(.callout)
                .fontWeight(isLeader ? .semibold : .regular)
                .frame(width: 74, alignment: .trailing)
            Text(String(format: "%.1f", process.impact))
                .monospacedDigit()
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(width: 44, alignment: .trailing)
        }
    }

    /// Доли ватта читаются тяжело, поэтому мелочь показываем в милливаттах.
    static func wattsText(_ watts: Double?) -> String {
        guard let watts else { return L("monitor.value.none") }
        if watts >= 1 { return L("monitor.watts.full", watts) }
        if watts >= 0.0005 { return L("monitor.watts.milli", watts * 1000) }
        return L("monitor.watts.zero")
    }
}

// MARK: - Окно

final class MonitorWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private let model = MonitorModel()

    func show() {
        if let window {
            activate(window)
            return
        }

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 780, height: 620),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false)
        window.title = L("monitor.title")
        window.contentView = NSHostingView(rootView: MonitorView(model: model))
        window.isReleasedWhenClosed = false
        window.center()
        window.delegate = self
        self.window = window

        model.start()
        activate(window)
    }

    private func activate(_ window: NSWindow) {
        AppWindows.opened(self)
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        model.stop()
        window = nil
        AppWindows.closed(self)
    }
}
