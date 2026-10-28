import SwiftUI

// Liquid Glass — язык интерфейса macOS 26. Стандартные элементы (ползунки,
// переключатели, сегменты, меню) система переводит на стекло сама; здесь —
// то, что нарисовано вручную: плашки, плитки и кнопки. На macOS 13–15 у них
// остаётся прежний вид.

extension View {
    /// Подложка плитки или плашки: стекло на 26-й, полупрозрачная заливка раньше.
    @ViewBuilder
    func glassCard(cornerRadius: CGFloat = 10, fallbackOpacity: Double = 0.4) -> some View {
        if #available(macOS 26, *) {
            glassEffect(.regular, in: RoundedRectangle(cornerRadius: cornerRadius))
        } else {
            background(.quaternary.opacity(fallbackOpacity),
                       in: RoundedRectangle(cornerRadius: cornerRadius))
        }
    }

    /// Соседние стеклянные формы — в одном контейнере: так они берут общий
    /// фон и сливаются, как в системе, а не рисуются каждая сама по себе.
    @ViewBuilder
    func glassGroup(spacing: CGFloat? = nil) -> some View {
        if #available(macOS 26, *) {
            GlassEffectContainer(spacing: spacing) { self }
        } else {
            self
        }
    }

    /// Стеклянная капсула под коротким значением — например, процентом у ползунка.
    @ViewBuilder
    func glassCapsule() -> some View {
        if #available(macOS 26, *) {
            padding(.horizontal, 8)
                .padding(.vertical, 3)
                .glassEffect(.regular, in: Capsule())
        } else {
            self
        }
    }

    /// Кнопка из стекла; `prominent` — главная кнопка окна, залитая акцентом.
    @ViewBuilder
    func glassButton(prominent: Bool = false) -> some View {
        if #available(macOS 26, *) {
            if prominent {
                buttonStyle(.glassProminent)
            } else {
                buttonStyle(.glass)
            }
        } else {
            self
        }
    }
}
