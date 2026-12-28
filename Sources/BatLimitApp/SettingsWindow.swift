import AppKit
import SwiftUI
import BatLimitCore

// Окно настроек. Сюда убрано всё, что настраивают один раз и потом забывают:
// автозапуск, вид значка, индикатор MagSafe и сама служба. В меню строки
// остались только те, за которыми туда и заходят, — заряд и энергия.
// Пороги есть и там, и здесь: в меню — готовые значения, здесь — любые с шагом 5 %.

/// Раздел, к которому окно прокручивается при открытии из меню.
enum SettingsFocus: Hashable {
    case limits
    case sleepTimers
}

/// Что окно настроек умеет попросить у приложения. Установка службы и
/// автозапуск живут в `MenuController`: там же запрос пароля и диалоги.
protocol SettingsActions: AnyObject {
    var serviceInstallState: HelperInstaller.InstallState { get }
    var loginItemEnabled: Bool { get }
    var loginItemNeedsApproval: Bool { get }

    func settingsInstallService()
    func settingsUninstallService()
    func settingsSetLimits(low: Int, high: Int)
    func settingsSetSleepTimer(_ timer: SleepTimer, source: PowerSourceKey, minutes: Int)
    func settingsSetLoginItem(_ enabled: Bool)
    func settingsOpenLoginItems()
    func settingsSetMagSafeLED(_ enabled: Bool)
    func settingsSetDischargeToHigh(_ enabled: Bool)
    func settingsSetPreventCalibration(_ enabled: Bool)
    func settingsStopCalibration()
    func settingsStartCalibration()

    var automaticallyChecksForUpdates: Bool { get set }
    var canCheckForUpdates: Bool { get }
    func settingsCheckForUpdates()
}

final class SettingsModel: ObservableObject {
    @Published private(set) var installState: HelperInstaller.InstallState = .notInstalled
    @Published private(set) var live = false
    @Published private(set) var loginEnabled = false
    @Published private(set) var loginNeedsApproval = false
    @Published private(set) var low = Config.fallback.low
    @Published private(set) var high = Config.fallback.high
    @Published private(set) var sleepTimers = SleepTimers()
    @Published private(set) var magsafeLED = true
    @Published private(set) var magsafeAvailable = true
    @Published private(set) var dischargeToHigh = false
    @Published private(set) var dischargeAvailable = true
    @Published private(set) var preventCalibration = true
    @Published private(set) var calibrating = false
    @Published private(set) var calibrationControl = true
    @Published private(set) var api: String?
    @Published private(set) var autoUpdates = true
    @Published private(set) var canCheckForUpdates = true
    @Published var focus: SettingsFocus?

    weak var actions: SettingsActions?
    private var timer: Timer?
    /// Пока ползунок тянут, порог пишем только в модель: иначе служба
    /// дёргала бы зарядку на каждом промежуточном значении, а тик таймера
    /// возвращал бы ползунок к записанному.
    private var editingLimits = false

    var canSetSleepTimers: Bool { live && installState == .ready }

    /// Шаг ползунков и наименьший зазор между порогами — тот же, что
    /// соблюдает `Config.clamp()`.
    static let limitStep = 5
    static let lowRange = 5...95
    static let highRange = 10...100

    var showPercentage: Bool {
        get { AppPreferences.showPercentage }
        set {
            guard newValue != AppPreferences.showPercentage else { return }
            objectWillChange.send()
            AppPreferences.showPercentage = newValue
        }
    }

    var showBadge: Bool {
        get { AppPreferences.showBadge }
        set {
            guard newValue != AppPreferences.showBadge else { return }
            objectWillChange.send()
            AppPreferences.showBadge = newValue
        }
    }

    var showSleepBadges: Bool {
        get { AppPreferences.showSleepBadges }
        set {
            guard newValue != AppPreferences.showSleepBadges else { return }
            objectWillChange.send()
            AppPreferences.showSleepBadges = newValue
        }
    }

    func start() {
        refresh()
        // Режим .common: иначе состояние службы замирало бы на время
        // перетаскивания окна и работы с выпадающими списками.
        let ticker = Timer(timeInterval: 2, repeats: true) { [weak self] _ in self?.refresh() }
        RunLoop.main.add(ticker, forMode: .common)
        timer = ticker
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    func refresh() {
        let cfg = Config.load()
        let status = Status.load()
        installState = actions?.serviceInstallState ?? .notInstalled
        live = installState != .notInstalled && (status?.isFresh ?? false)
        sleepTimers = canSetSleepTimers ? cfg.sleepTimers() : SleepTimers.current()
        loginEnabled = actions?.loginItemEnabled ?? false
        loginNeedsApproval = actions?.loginItemNeedsApproval ?? false
        if !editingLimits {
            low = cfg.low
            high = cfg.high
        }
        magsafeLED = cfg.magsafeLED
        // Пока служба молчит, о разъёме судить не по чему — не пугаем
        // пользователя надписью «нет MagSafe» на машине, где он есть.
        magsafeAvailable = status?.magsafeLEDAvailable ?? true
        dischargeToHigh = cfg.dischargeToHigh
        preventCalibration = cfg.preventCalibration
        calibrating = status?.calibrating ?? false
        // Пока служба молчит, о механизме судить не по чему — не пугаем
        // надписью «не поддерживается» на системе, где всё работает.
        calibrationControl = status?.calibrationControl ?? true
        // Пока служба молчит, рычаг неизвестен — не объявляем возврат к порогу
        // недоступным раньше времени.
        dischargeAvailable = status?.dischargeAvailable ?? true
        api = live ? status?.api : nil
        autoUpdates = actions?.automaticallyChecksForUpdates ?? true
        canCheckForUpdates = actions?.canCheckForUpdates ?? false
    }

    func setAutoUpdates(_ enabled: Bool) {
        autoUpdates = enabled
        actions?.automaticallyChecksForUpdates = enabled
    }

    /// Пороги двигают друг друга: нижний не может подняться до верхнего,
    /// а верхний — опуститься до нижнего.
    func setLow(_ value: Int) {
        guard value != low else { return }
        low = value
        high = max(high, low + Self.limitStep)
        if !editingLimits { commitLimits() }
    }

    func setHigh(_ value: Int) {
        guard value != high else { return }
        high = value
        low = min(low, high - Self.limitStep)
        if !editingLimits { commitLimits() }
    }

    func setEditingLimits(_ editing: Bool) {
        editingLimits = editing
        if !editing { commitLimits() }
    }

    private func commitLimits() {
        actions?.settingsSetLimits(low: low, high: high)
    }

    func setMagSafeLED(_ enabled: Bool) {
        magsafeLED = enabled
        actions?.settingsSetMagSafeLED(enabled)
    }

    func setDischargeToHigh(_ enabled: Bool) {
        dischargeToHigh = enabled
        actions?.settingsSetDischargeToHigh(enabled)
    }

    func setPreventCalibration(_ enabled: Bool) {
        preventCalibration = enabled
        actions?.settingsSetPreventCalibration(enabled)
    }

    func stopCalibration() {
        actions?.settingsStopCalibration()
        refresh()
    }

    func startCalibration() {
        actions?.settingsStartCalibration()
        refresh()
    }
}

struct SettingsView: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        ScrollViewReader { proxy in
            Form {
                generalSection
                limitsSection
                sleepSection
                chargingSection
                magsafeSection
                updatesSection
                serviceSection
            }
            .formStyle(.grouped)
            // Окно могли открыть сразу на разделе — прокручиваем, когда
            // форма уже разложена, а не в момент появления.
            .onAppear { DispatchQueue.main.async { scroll(proxy) } }
            .onChange(of: model.focus) { _ in scroll(proxy) }
        }
        .frame(width: 460, height: 620)
    }

    private func scroll(_ proxy: ScrollViewProxy) {
        guard let focus = model.focus else { return }
        model.focus = nil
        withAnimation { proxy.scrollTo(focus, anchor: .top) }
    }

    // MARK: - Основные

    private var generalSection: some View {
        Section(L("settings.section.general")) {
            Toggle(L("settings.loginItem"), isOn: Binding(
                get: { model.loginEnabled },
                set: { model.actions?.settingsSetLoginItem($0) }))

            if model.loginNeedsApproval {
                HStack(alignment: .firstTextBaseline) {
                    Text(L("settings.loginItem.needsApproval"))
                        .font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Button(L("settings.loginItem.open")) {
                        model.actions?.settingsOpenLoginItems()
                    }
                    .glassButton()
                }
            }

            Toggle(L("settings.showPercentage"), isOn: Binding(
                get: { model.showPercentage },
                set: { model.showPercentage = $0 }))
            Text(L("settings.showPercentage.note"))
                .font(.callout).foregroundStyle(.secondary)

            Toggle(L("settings.showBadge"), isOn: Binding(
                get: { model.showBadge },
                set: { model.showBadge = $0 }))
            Text(L("settings.showBadge.note"))
                .font(.callout).foregroundStyle(.secondary)

            Toggle(L("settings.showSleepBadges"), isOn: $model.showSleepBadges)
            Text(L("settings.showSleepBadges.note"))
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    // MARK: - Пороги

    private var limitsSection: some View {
        Section(L("settings.section.limits")) {
            limitSlider(L("settings.limits.low"), value: model.low,
                        range: SettingsModel.lowRange, set: model.setLow)
            limitSlider(L("settings.limits.high"), value: model.high,
                        range: SettingsModel.highRange, set: model.setHigh)
            Text(L("settings.limits.note"))
                .font(.callout).foregroundStyle(.secondary)
        }
        .disabled(!model.live)
        .id(SettingsFocus.limits)
    }

    private func limitSlider(_ title: String, value: Int, range: ClosedRange<Int>,
                             set: @escaping (Int) -> Void) -> some View {
        let step = Double(SettingsModel.limitStep)
        return LabeledContent(title) {
            HStack {
                Slider(value: Binding(get: { Double(value) },
                                      set: { set(Int(($0 / step).rounded() * step)) }),
                       in: Double(range.lowerBound)...Double(range.upperBound), step: step,
                       onEditingChanged: { model.setEditingLimits($0) })
                Text(L("menu.percent", value))
                    .monospacedDigit()
                    .frame(minWidth: 40)
                    .glassCapsule()
            }
        }
    }

    // MARK: - Энергопотребление

    private var sleepSection: some View {
        Section(L("sleep.title")) {
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                GridRow {
                    Color.clear.frame(width: 0, height: 0)
                    ForEach(PowerSourceKey.allCases, id: \.self) { source in
                        Text(source.localizedTitle)
                            .font(.callout).foregroundStyle(.secondary)
                            .gridColumnAlignment(.center)
                    }
                }
                ForEach(SleepTimer.allCases, id: \.self) { timer in
                    GridRow {
                        Text(timer.settingsTitle).frame(maxWidth: .infinity, alignment: .leading)
                        ForEach(PowerSourceKey.allCases, id: \.self) { source in
                            sleepPicker(timer, source: source)
                        }
                    }
                }
            }
            .disabled(!model.canSetSleepTimers)

            Text(model.canSetSleepTimers ? L("settings.sleep.note") : L("settings.sleep.unavailable"))
                .font(.callout).foregroundStyle(.secondary)
        }
        .id(SettingsFocus.sleepTimers)
    }

    @ViewBuilder
    private func sleepPicker(_ timer: SleepTimer, source: PowerSourceKey) -> some View {
        if let minutes = model.sleepTimers[source, timer] {
            // Сторонний таймер (например, 7 минут) тоже должен быть виден в списке.
            let values = Set([1, 2, 3, 5, 10, 15, 20, 30, 45, 60, 90, 120, 180, 240, minutes])
            Picker("\(timer.settingsTitle), \(source.localizedTitle)", selection: Binding(
                get: { minutes },
                set: { model.actions?.settingsSetSleepTimer(timer, source: source, minutes: $0) })) {
                ForEach(values.sorted().filter { $0 > 0 }, id: \.self) { value in
                    Text(L("settings.sleep.minutes", value)).tag(value)
                }
                Divider()
                Text(L("settings.sleep.never")).tag(0)
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .frame(width: 105)
        } else {
            Text("—").foregroundStyle(.secondary)
        }
    }

    // MARK: - Заряд

    private var chargingSection: some View {
        Section(L("settings.section.charging")) {
            Toggle(L("settings.preventCalibration"), isOn: Binding(
                get: { model.preventCalibration },
                set: { model.setPreventCalibration($0) }))
                .disabled(!model.live || !model.calibrationControl)
            Text(model.calibrationControl ? L("settings.preventCalibration.note")
                                          : L("settings.calibration.unavailable"))
                .font(.callout).foregroundStyle(.secondary)

            if model.calibrationControl {
                HStack {
                    Button(L("settings.calibration.stop")) { model.stopCalibration() }
                        .glassButton()
                        .disabled(!model.live || !model.calibrating)
                    Button(L("settings.calibration.start")) { model.startCalibration() }
                        .glassButton()
                        .disabled(!model.live || model.calibrating)
                }
                Text(L("settings.calibration.actions.note"))
                    .font(.callout).foregroundStyle(.secondary)
            }

            Toggle(L("settings.dischargeToHigh"), isOn: Binding(
                get: { model.dischargeToHigh },
                set: { model.setDischargeToHigh($0) }))
                .disabled(!model.dischargeAvailable || !model.live)
            Text(model.dischargeAvailable ? L("settings.dischargeToHigh.note")
                                          : L("settings.dischargeToHigh.unavailable"))
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    // MARK: - MagSafe

    private var magsafeSection: some View {
        Section(L("settings.section.magsafe")) {
            Toggle(L("settings.magsafeLED"), isOn: Binding(
                get: { model.magsafeLED },
                set: { model.setMagSafeLED($0) }))
                .disabled(!model.magsafeAvailable || !model.live)
            Text(model.magsafeAvailable ? L("settings.magsafeLED.note")
                                        : L("settings.magsafe.unavailable"))
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    // MARK: - Обновления

    private var updatesSection: some View {
        Section(L("settings.section.updates")) {
            Toggle(L("settings.updates.auto"), isOn: Binding(
                get: { model.autoUpdates },
                set: { model.setAutoUpdates($0) }))

            LabeledContent(L("settings.version")) {
                HStack {
                    Text(SettingsView.versionText).foregroundStyle(.secondary)
                    Button(L("settings.updates.check")) {
                        model.actions?.settingsCheckForUpdates()
                    }
                    .glassButton()
                    .disabled(!model.canCheckForUpdates)
                }
            }

            Text(L("settings.updates.note"))
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    // MARK: - Служба

    private var serviceSection: some View {
        Section(L("settings.section.service")) {
            LabeledContent(L("settings.service.state")) {
                Text(serviceStateText).foregroundStyle(serviceStateColor)
            }

            HStack {
                switch model.installState {
                case .ready:
                    Button(L("settings.service.reinstall")) {
                        model.actions?.settingsInstallService()
                    }
                    .glassButton()
                case .notInstalled:
                    Button(L("settings.service.install")) {
                        model.actions?.settingsInstallService()
                    }
                    .glassButton(prominent: true)
                    .keyboardShortcut(.defaultAction)
                case .outdated:
                    Button(L("settings.service.update")) {
                        model.actions?.settingsInstallService()
                    }
                    .glassButton(prominent: true)
                    .keyboardShortcut(.defaultAction)
                }
                Spacer()
                Button(L("settings.service.remove"), role: .destructive) {
                    model.actions?.settingsUninstallService()
                }
                .glassButton()
                .disabled(model.installState == .notInstalled)
            }

            Text(L("settings.service.note"))
                .font(.callout).foregroundStyle(.secondary)

            if let api = model.api {
                LabeledContent(L("settings.api"), value: api)
            }
        }
    }

    private var serviceStateText: String {
        switch model.installState {
        case .notInstalled: return L("settings.service.missing")
        case .outdated:     return L("settings.service.outdated")
        case .ready:        return model.live ? L("settings.service.ready")
                                              : L("settings.service.silent")
        }
    }

    private var serviceStateColor: Color {
        switch model.installState {
        case .notInstalled: return .secondary
        case .outdated:     return .orange
        case .ready:        return model.live ? .green : .orange
        }
    }

    private static var versionText: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "dev"
        let build = info?["CFBundleVersion"] as? String ?? "0"
        return L("settings.version.value", short, build)
    }
}

// MARK: - Окно

final class SettingsWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private let model = SettingsModel()

    func show(actions: SettingsActions, focus: SettingsFocus? = nil) {
        model.actions = actions
        model.refresh()
        model.focus = focus

        if let window {
            activate(window)
            return
        }

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 460, height: 620),
            styleMask: [.titled, .closable],
            backing: .buffered, defer: false)
        window.title = L("settings.title")
        window.contentView = NSHostingView(rootView: SettingsView(model: model))
        window.isReleasedWhenClosed = false
        window.center()
        window.delegate = self
        self.window = window

        model.start()
        activate(window)
    }

    /// Состояние службы меняется по кнопке из этого же окна — обновляем,
    /// не дожидаясь очередного тика.
    func refresh() {
        model.refresh()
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
