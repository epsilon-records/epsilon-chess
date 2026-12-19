import SwiftUI

struct PlayInk {
    static let black = Color(red: 0.07, green: 0.06, blue: 0.11)
    static let paper = Color(red: 1, green: 0.98, blue: 0.91)
    static let lemon = Color(red: 1, green: 0.85, blue: 0.17)
    static let mint = Color(red: 0.28, green: 0.94, blue: 0.75)
    static let coral = Color(red: 1, green: 0.52, blue: 0.44)

    let scheme: ColorScheme
    var line: Color { scheme == .dark ? Self.paper : Self.black }
    var canvas: Color { scheme == .dark ? Self.black : Self.paper }
    var panel: Color { scheme == .dark ? Color(red: 0.14, green: 0.13, blue: 0.21) : .white }
}

extension View {
    /// Keep decoration out of the hit area, accessibility tree and layout.
    func inkCard(_ fill: Color, line: Color = PlayInk.black, depth: CGFloat = 2) -> some View {
        let shape = RoundedRectangle(cornerRadius: 4)
        return background {
            ZStack {
                shape.fill(line).offset(x: depth, y: depth)
                shape.fill(fill)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .overlay {
            shape.strokeBorder(line, lineWidth: 2)
                .allowsHitTesting(false).accessibilityHidden(true)
        }
    }

    @MainActor @ViewBuilder
    func playHeading(_ color: Color) -> some View {
        if AppSettings.shared.usesInk {
            self.font(.system(size: 17, weight: .black))
                .foregroundStyle(PlayInk.black)
                .padding(.horizontal, 7).padding(.vertical, 3)
                .inkCard(color)
        } else {
            self.font(.system(size: 17, weight: .semibold))
        }
    }

    @MainActor @ViewBuilder
    func playControls(prominent: Bool = false) -> some View {
        if AppSettings.shared.usesInk {
            buttonStyle(PlayButtonStyle(prominent: prominent))
        } else if prominent {
            buttonStyle(.borderedProminent)
        } else {
            self
        }
    }
}

private struct PlayButtonStyle: ButtonStyle {
    let prominent: Bool
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        let shift: CGFloat = configuration.isPressed ? 2 : 0
        configuration.label
            .fontWeight(.bold)
            .foregroundStyle(PlayInk.black)
            .padding(.horizontal, prominent ? 10 : 8)
            .padding(.vertical, 6)
            .inkCard(prominent ? PlayInk.mint : PlayInk.paper, depth: 2 - shift)
            .offset(x: shift, y: shift)
            .opacity(enabled ? 1 : 0.5)
            .contentShape(Rectangle())
    }
}
