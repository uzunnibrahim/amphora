import SwiftUI

/// The colours the app is made of, taken from its own icon: a forest at night
/// with a fire in it. One palette everywhere is what makes a window look like a
/// product rather than a form with controls on it.
enum Palette {
    static let pine = Color(red: 0.11, green: 0.24, blue: 0.20)
    static let pineDeep = Color(red: 0.04, green: 0.10, blue: 0.09)
    static let moss = Color(red: 0.21, green: 0.44, blue: 0.36)
    static let ember = Color(red: 0.91, green: 0.48, blue: 0.20)
    static let emberWarm = Color(red: 1.00, green: 0.72, blue: 0.36)
    static let moon = Color(red: 0.94, green: 0.89, blue: 0.78)

    /// Behind a whole screen: the forest, very quiet, so artwork sits on
    /// something with depth instead of flat grey.
    static var backdrop: some View {
        ZStack {
            LinearGradient(colors: [Color(nsColor: .windowBackgroundColor),
                                    Color(nsColor: .underPageBackgroundColor)],
                           startPoint: .top, endPoint: .bottom)
            LinearGradient(colors: [moss.opacity(0.16), .clear],
                           startPoint: .topLeading, endPoint: .center)
            RadialGradient(colors: [ember.opacity(0.10), .clear],
                           center: .bottomTrailing, startRadius: 40, endRadius: 620)
        }
        .ignoresSafeArea()
    }

    /// The two colours a store's tile is drawn in. Drawn, not borrowed: a
    /// store's logo belongs to the store.
    static func storeColours(_ id: String) -> [Color] {
        switch id {
        case "steam": return [Color(red: 0.10, green: 0.20, blue: 0.34),
                              Color(red: 0.03, green: 0.06, blue: 0.12)]
        case "ubisoft": return [Color(red: 0.07, green: 0.28, blue: 0.36),
                                Color(red: 0.02, green: 0.09, blue: 0.13)]
        default: return [Color(red: 0.20, green: 0.20, blue: 0.23),
                         Color(red: 0.05, green: 0.05, blue: 0.07)]
        }
    }

    /// The glow a store's tile throws when the pointer is on it.
    static func storeGlow(_ id: String) -> Color {
        switch id {
        case "steam": return Color(red: 0.30, green: 0.58, blue: 0.92)
        case "ubisoft": return Color(red: 0.25, green: 0.78, blue: 0.86)
        default: return emberWarm
        }
    }

    /// A shape that stands for the store without borrowing its mark.
    static func storeGlyph(_ id: String) -> String {
        switch id {
        case "steam": return "gamecontroller.fill"
        case "ubisoft": return "hurricane"
        default: return "bag.fill"
        }
    }
}

/// The band at the top of a screen: a title on colour, with a warm light in one
/// corner. Same shape on every screen, so the app reads as one thing.
struct HeroHeader<Trailing: View>: View {
    let title: LocalizedStringKey
    let subtitle: LocalizedStringKey
    var height: CGFloat = 132
    @ViewBuilder var trailing: Trailing

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            LinearGradient(colors: [Palette.pine, Palette.pineDeep],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            RadialGradient(colors: [Palette.ember.opacity(0.45), .clear],
                           center: .init(x: 0.92, y: 0.15), startRadius: 8, endRadius: 260)
            RadialGradient(colors: [Palette.moss.opacity(0.5), .clear],
                           center: .init(x: 0.08, y: 1.0), startRadius: 8, endRadius: 320)

            HStack(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(title)
                        .font(.system(size: 28, weight: .bold, design: .rounded))
                        .foregroundStyle(Palette.moon)
                    Text(subtitle)
                        .font(.callout)
                        .foregroundStyle(Palette.moon.opacity(0.7))
                        .frame(maxWidth: 480, alignment: .leading)
                }
                Spacer(minLength: 16)
                trailing
            }
            .padding(.horizontal, 28)
            .padding(.bottom, 20)
        }
        .frame(height: height)
        .overlay(alignment: .bottom) {
            LinearGradient(colors: [Palette.emberWarm.opacity(0.55), Palette.moss.opacity(0.55)],
                           startPoint: .leading, endPoint: .trailing)
                .frame(height: 2)
        }
    }
}

extension HeroHeader where Trailing == EmptyView {
    init(title: LocalizedStringKey, subtitle: LocalizedStringKey, height: CGFloat = 132) {
        self.init(title: title, subtitle: subtitle, height: height) { EmptyView() }
    }
}

/// A small coloured label: three words about where something stands.
struct StatusPill: View {
    let text: String
    let tint: Color
    var filled = false

    var body: some View {
        Text(verbatim: text)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 9).padding(.vertical, 3)
            .background(filled ? AnyShapeStyle(tint) : AnyShapeStyle(tint.opacity(0.16)), in: Capsule())
            .foregroundStyle(filled ? .white : tint)
    }
}
