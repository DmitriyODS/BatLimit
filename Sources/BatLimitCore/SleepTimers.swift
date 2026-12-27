import Foundation

/// Два таймера бездействия macOS. Ноль означает «никогда», nil — нет данных
/// о таймере или нет просьбы его изменить.
public enum SleepTimer: String, CaseIterable {
    case display = "displaysleep"
    case system = "sleep"

    var preferenceKey: String {
        self == .display ? "Display Sleep Timer" : "System Sleep Timer"
    }
}

public struct SleepTimers: Codable, Equatable {
    private static let minuteRange = 0...Int(UInt16.max)
    private var batteryDisplay: Int?
    private var batterySystem: Int?
    private var acDisplay: Int?
    private var acSystem: Int?

    public init() {}

    private func key(_ source: PowerSourceKey, _ timer: SleepTimer) -> WritableKeyPath<Self, Int?> {
        switch (source, timer) {
        case (.battery, .display): return \.batteryDisplay
        case (.battery, .system):  return \.batterySystem
        case (.ac, .display):      return \.acDisplay
        case (.ac, .system):       return \.acSystem
        }
    }

    public subscript(source: PowerSourceKey, timer: SleepTimer) -> Int? {
        get {
            // В том числе при чтении заявок из доступного для записи config.json.
            guard let minutes = self[keyPath: key(source, timer)],
                  Self.minuteRange.contains(minutes) else { return nil }
            return minutes
        }
        set {
            if let newValue, !Self.minuteRange.contains(newValue) { return }
            self[keyPath: key(source, timer)] = newValue
        }
    }

    init(preferences: [String: Any]?) {
        for source in PowerSourceKey.allCases {
            let settings = preferences?[source.rawValue] as? [String: Any]
            for timer in SleepTimer.allCases {
                self[source, timer] = settings?[timer.preferenceKey] as? Int
            }
        }
    }

    public static func current() -> Self {
        Self(preferences: PowerSettings.preferences())
    }

    static let defaults = Self(preferences: PowerSettings.preferences(defaults: true))

    /// Только явно изменённые параметры, одним вызовом на источник питания.
    func arguments(for source: PowerSourceKey) -> [String] {
        var args = [source.pmsetFlag]
        for timer in SleepTimer.allCases {
            if let minutes = self[source, timer] {
                args += [timer.rawValue, String(minutes)]
            }
        }
        return args.count > 1 ? args : []
    }

    public func apply(source: PowerSourceKey) throws {
        let args = arguments(for: source)
        guard !args.isEmpty else { return }
        try PowerSettings.pmset(args)
    }
}

extension Config {
    /// До ближайшего тика службы показываем уже выбранные значения. Остальные
    /// таймеры берём из macOS, в том числе после правок в Системных настройках.
    public func sleepTimers(current: SleepTimers = .current()) -> SleepTimers {
        guard let requests = sleepTimerRequests else { return current }
        var result = current
        for source in PowerSourceKey.allCases {
            for timer in SleepTimer.allCases {
                if let value = requests[source, timer] { result[source, timer] = value }
            }
        }
        return result
    }

    /// И меню, и окно настроек запоминают последнее ненулевое время.
    public mutating func setSleepTimer(_ timer: SleepTimer, source: PowerSourceKey,
                                       minutes: Int, current: SleepTimers = .current()) {
        guard let previous = sleepTimers(current: current)[source, timer],
              previous != minutes, UInt16(exactly: minutes) != nil else { return }
        var requests = sleepTimerRequests ?? SleepTimers()
        requests[source, timer] = minutes
        sleepTimerRequests = requests

        var saved = savedSleepTimers ?? SleepTimers()
        saved[source, timer] = minutes > 0 ? minutes : previous
        savedSleepTimers = saved
    }

    /// Если «Никогда» уже стояло до BatLimit, берём заводское значение для этой модели.
    public func restoredMinutes(_ timer: SleepTimer, source: PowerSourceKey) -> Int {
        if let saved = savedSleepTimers?[source, timer], saved > 0 { return saved }
        if let standard = SleepTimers.defaults[source, timer], standard > 0 { return standard }
        return timer == .display ? 5 : 15
    }
}
