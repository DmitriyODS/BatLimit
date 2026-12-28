import AppKit
import BatLimitCore

// Значок батареи для строки меню. Рисуем сами, а не берём готовый символ
// `battery.*percent`: у системного набора уровень задан ступенями по 25 %,
// а нам нужен настоящий заряд, цвет режима энергии и метки справа от батареи.

enum BatteryGlyph {

    /// Что BatLimit делает с зарядкой.
    enum Badge {
        case none
        case hold       // зарядка удержана нами
        case charging   // идёт зарядка
        case settling   // команда отправлена, контроллер ещё не применил
        case plugged    // от сети, но не заряжается и не удерживается
        case warning    // служба не отвечает

        var symbolName: String? {
            switch self {
            case .none:     return nil
            case .hold:     return "pause.fill"
            case .charging: return "bolt.fill"
            case .settling: return "hourglass"
            case .plugged:  return "powerplug.fill"
            case .warning:  return "exclamationmark"
            }
        }
    }

    /// Чем закрашена батарея. Язык тот же, что у системного индикатора:
    /// жёлтый — экономия энергии, красный — заряд на исходе.
    ///
    /// Синий — высокая производительность. Своего цвета у неё в macOS нет,
    /// но и увидеть включённый режим иначе негде.
    enum Tint {
        case normal
        case low
        case high
        case critical

        var color: NSColor? {
            switch self {
            case .normal:   return nil      // цвет подберёт строка меню
            case .low:      return .systemYellow
            case .high:     return .systemBlue
            case .critical: return .systemRed
            }
        }
    }

    // Размеры подобраны под системный индикатор батареи: рядом с ним наш
    // значок не должен выглядеть ни крупнее, ни мельче.
    private static let height: CGFloat = 14
    /// Ширина самой батареи с «рожком» — метка рисуется правее этой границы.
    private static let batteryWidth: CGFloat = 26
    private static let body = NSRect(x: 0.5, y: 1.25, width: 22, height: 11.5)
    private static let bodyRadius: CGFloat = 3.4
    private static let outlineAlpha: CGFloat = 0.45
    /// Отступ заливки от внутреннего края корпуса.
    private static let fillInset: CGFloat = 2
    /// Перечёркнутым символам нужно чуть больше места, чем метке зарядки.
    private static let badgeGap: CGFloat = 2.5
    private static let badgeBox: CGFloat = 11
    private static let sleepBadgeBox: CGFloat = 14

    static func image(percentage: Int, badge: Badge, sleepBadges: [SleepTimer],
                      tint: Tint = .normal) -> NSImage {
        // Цвет из шаблона не переживёт: шаблонный значок строка меню
        // перекрашивает целиком. Поэтому цветную батарею рисуем своими
        // красками — и берём динамические, чтобы она всё же следовала теме.
        let template = tint.color == nil
        let ink = template ? NSColor.black : NSColor.labelColor
        let fill = tint.color ?? ink

        let chargingWidth = badge.symbolName == nil ? 0 : badgeGap + badgeBox
        let width = batteryWidth + chargingWidth + CGFloat(sleepBadges.count) * (badgeGap + sleepBadgeBox)

        let image = NSImage(size: NSSize(width: width, height: height), flipped: false) { _ in
            drawOutline(ink: ink)
            drawFill(percentage: percentage, color: fill)
            if let name = badge.symbolName {
                drawBadge(name, centerX: batteryWidth + badgeGap + badgeBox / 2, ink: ink)
            }
            var x = batteryWidth + chargingWidth
            for timer in sleepBadges {
                let name = timer == .display ? "display" : "moon.zzz.fill"
                drawBadge(name, centerX: x + badgeGap + sleepBadgeBox / 2, ink: ink, slashed: true)
                x += badgeGap + sleepBadgeBox
            }
            return true
        }
        image.isTemplate = template
        return image
    }

    /// Корпус и «рожок» — приглушённые, как у системного значка: рамка не
    /// должна спорить с заливкой, по которой и читается заряд.
    private static func drawOutline(ink: NSColor) {
        ink.withAlphaComponent(outlineAlpha).setStroke()
        let outline = NSBezierPath(roundedRect: body.insetBy(dx: 0.5, dy: 0.5),
                                   xRadius: bodyRadius - 0.5, yRadius: bodyRadius - 0.5)
        outline.lineWidth = 1
        outline.stroke()

        ink.withAlphaComponent(outlineAlpha).setFill()
        let nub = NSBezierPath()
        let x = body.maxX + 0.7
        nub.move(to: NSPoint(x: x, y: height / 2 - 2.1))
        nub.curve(to: NSPoint(x: x, y: height / 2 + 2.1),
                  controlPoint1: NSPoint(x: x + 2.6, y: height / 2 - 1.6),
                  controlPoint2: NSPoint(x: x + 2.6, y: height / 2 + 1.6))
        nub.close()
        nub.fill()
    }

    /// Заливка по уровню заряда.
    private static func drawFill(percentage: Int, color: NSColor) {
        let track = body.insetBy(dx: fillInset, dy: fillInset)
        let level = CGFloat(min(max(percentage, 0), 100)) / 100
        guard level > 0 else { return }
        // Даже на одном проценте оставляем видимую полоску: пустой корпус
        // и корпус с остатком заряда — разные состояния.
        let width = max(track.width * level, 2)
        let rect = NSRect(x: track.minX, y: track.minY, width: width, height: track.height)
        color.setFill()
        NSBezierPath(roundedRect: rect, xRadius: 1.6, yRadius: 1.6).fill()
    }

    private static func drawBadge(_ symbolName: String, centerX: CGFloat, ink: NSColor,
                                  slashed: Bool = false) {
        guard let symbol = tinted(symbolName, pointSize: 11, ink: ink) else { return }
        let box = slashed ? sleepBadgeBox : badgeBox
        let scale = min(box / symbol.size.width, 12 / symbol.size.height, 1)
        let drawSize = NSSize(width: symbol.size.width * scale, height: symbol.size.height * scale)
        let rect = NSRect(x: centerX - drawSize.width / 2,
                          y: (height - drawSize.height) / 2,
                          width: drawSize.width, height: drawSize.height)
        guard slashed, let context = NSGraphicsContext.current?.cgContext else {
            symbol.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1)
            return
        }

        // Вырезаем просвет вокруг черты только в символе, чтобы она читалась
        // и на светлой, и на тёмной строке меню.
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        symbol.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1)
        let slash = NSBezierPath()
        slash.move(to: NSPoint(x: centerX - 4.75, y: height / 2 + 4.75))
        slash.line(to: NSPoint(x: centerX + 4.75, y: height / 2 - 4.75))
        slash.lineCapStyle = .round
        context.setBlendMode(.clear)
        slash.lineWidth = 2.5
        slash.stroke()
        context.setBlendMode(.normal)
        ink.setStroke()
        slash.lineWidth = 1.2
        slash.stroke()
        context.endTransparencyLayer()
    }

    /// Символ нужного цвета. Шаблонный значок строка меню красит сама, но в
    /// экономии значок не шаблонный — там цвет задаём мы.
    private static func tinted(_ symbolName: String, pointSize: CGFloat, ink: NSColor) -> NSImage? {
        guard let symbol = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: pointSize, weight: .semibold)) else { return nil }
        guard ink != .black else { return symbol }
        return NSImage(size: symbol.size, flipped: false) { rect in
            symbol.draw(in: rect)
            ink.set()
            rect.fill(using: .sourceAtop)
            return true
        }
    }
}
