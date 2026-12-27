// Без root и без записи в macOS. Запуск из корня проекта:
// swiftc Sources/BatLimitCore/*.swift Tools/test-sleep-timers.swift -o .build/test-sleep-timers && .build/test-sleep-timers
import Foundation

@main
enum SleepTimerTests {
    static func main() throws {
        let current = SleepTimers(preferences: [
            "Battery Power": ["Display Sleep Timer": 7, "System Sleep Timer": 15],
            "AC Power": ["Display Sleep Timer": 10, "System Sleep Timer": 0],
        ])
        precondition(current[.battery, .display] == 7 && current[.battery, .system] == 15)
        precondition(current[.ac, .display] == 10 && current[.ac, .system] == 0)
        precondition(SleepTimers(preferences: nil)[.battery, .system] == nil)

        // Старый конфиг не должен при первом запуске менять системные таймеры.
        let old = Data(#"{"mode":"auto","low":35,"high":85,"energyModeRequests":{"ac":"low"}}"#.utf8)
        var cfg = try JSONDecoder().decode(Config.self, from: old)
        precondition(cfg.sleepTimerRequests == nil && cfg.sleepTimers(current: current) == current)
        precondition(cfg.restoredMinutes(.system, source: .ac) > 0)

        // Несколько изменений до тика службы не должны затирать друг друга.
        cfg.setSleepTimer(.display, source: .battery, minutes: 0, current: current)
        precondition(cfg.sleepTimerRequests?.arguments(for: .battery) == ["-b", "displaysleep", "0"])
        precondition(cfg.sleepTimerRequests?.arguments(for: .ac) == [])
        cfg.setSleepTimer(.system, source: .ac, minutes: 45, current: current)
        cfg.setSleepTimer(.system, source: .ac, minutes: 0, current: current)
        cfg.setSleepTimer(.display, source: .ac, minutes: 30, current: current)
        cfg.setSleepTimer(.system, source: .battery, minutes: 20, current: current)
        let updated = cfg.sleepTimers(current: current)
        precondition(updated.arguments(for: .battery) == ["-b", "displaysleep", "0", "sleep", "20"])
        precondition(updated.arguments(for: .ac) == ["-c", "displaysleep", "30", "sleep", "0"])

        // Служба гасит запрос, а сохранённое время переживает перезапуск.
        cfg.sleepTimerRequests = nil
        let saved = try JSONEncoder().encode(cfg)
        cfg = try JSONDecoder().decode(Config.self, from: saved)
        precondition(cfg.restoredMinutes(.display, source: .battery) == 7)
        precondition(cfg.restoredMinutes(.system, source: .ac) == 45)
        precondition(cfg.mode == .auto && cfg.low == 35 && cfg.high == 85)
        precondition(cfg.energyModeRequests?.ac == .low)
        precondition(cfg.sleepTimers(current: current) == current)
        cfg.setSleepTimer(.display, source: .battery, minutes: cfg.restoredMinutes(.display, source: .battery),
                          current: updated)
        precondition(cfg.sleepTimerRequests?.arguments(for: .battery) == ["-b", "displaysleep", "7"])

        // Некорректные данные не превращаются в команду и не сбрасывают режим зарядки.
        let bad = Data(#"{"mode":"hold","sleepTimerRequests":{"batteryDisplay":-1,"acSystem":999999},"savedSleepTimers":"?"}"#.utf8)
        let invalid = try JSONDecoder().decode(Config.self, from: bad)
        precondition(invalid.mode == .hold && invalid.savedSleepTimers == nil)
        precondition(invalid.sleepTimers(current: current) == current)
        print("Проверки таймеров пройдены")
    }
}
