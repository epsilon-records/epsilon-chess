import ChessCore
import SwiftUI

/// Draws one piece in the chosen style, sized to a board square.
struct PieceView: View {
    let piece: Piece
    let style: PieceStyle
    let size: CGFloat

    private var isWhite: Bool { piece.color == .white }

    var body: some View {
        switch style {
        case .classic: classic
        case .diagram: diagram
        case .epsilon: epsilon
        case .letters: letters
        case .tokens: tokens
        }
    }

    /// Solid glyphs, white or black, with a soft outline.
    private var classic: some View {
        Text(piece.glyph)
            .font(.system(size: size * 0.78))
            .foregroundStyle(isWhite ? Color.white : Color.black)
            .shadow(color: isWhite ? .black.opacity(0.9) : .white.opacity(0.35), radius: 1.2)
            .shadow(color: isWhite ? .black.opacity(0.6) : .clear, radius: 0.5)
    }

    /// Like a printed book diagram: white pieces as outlines, black pieces solid, both in ink.
    private var diagram: some View {
        Text(isWhite ? Self.outlineGlyph(piece.kind) : piece.glyph)
            .font(.system(size: size * 0.8))
            .foregroundStyle(Color.black)
            .background {
                if isWhite {
                    // Fill the outline so the square's color doesn't show through.
                    Text(piece.glyph)
                        .font(.system(size: size * 0.8))
                        .foregroundStyle(Color.white)
                        .scaleEffect(0.9)
                }
            }
    }

    /// Neobrutalist: thick black outline and a hard offset shadow; white pieces in Epsilon amber.
    private var epsilon: some View {
        let outline = max(1, size * 0.025)
        let fill = isWhite ? Color(red: 1.0, green: 0.82, blue: 0.25) : Color(red: 0.10, green: 0.10, blue: 0.10)
        let edge = isWhite ? Color.black : Color.white.opacity(0.9)
        return Text(piece.glyph)
            .font(.system(size: size * 0.76, weight: .black))
            .foregroundStyle(fill)
            .shadow(color: edge, radius: 0, x: outline, y: 0)
            .shadow(color: edge, radius: 0, x: -outline, y: 0)
            .shadow(color: edge, radius: 0, x: 0, y: outline)
            .shadow(color: edge, radius: 0, x: 0, y: -outline)
            .shadow(color: .black.opacity(0.85), radius: 0, x: size * 0.045, y: size * 0.045)
    }

    /// Bold serif letters: K Q R B N P.
    private var letters: some View {
        Text(piece.kind == .pawn ? "P" : piece.kind.sanLetter)
            .font(.system(size: size * 0.6, weight: .heavy, design: .serif))
            .foregroundStyle(isWhite ? Color.white : Color.black)
            .shadow(color: isWhite ? .black : .white.opacity(0.6), radius: 0, x: 1, y: 1)
            .shadow(color: isWhite ? .black : .clear, radius: 0, x: -1, y: -1)
    }

    /// Round tokens, like checkers, with the piece's glyph inside.
    private var tokens: some View {
        ZStack {
            Circle()
                .fill(isWhite ? Color(white: 0.97) : Color(white: 0.12))
                .overlay(
                    Circle().stroke(isWhite ? Color(white: 0.25) : Color(white: 0.75), lineWidth: max(1, size * 0.04))
                )
                .shadow(color: .black.opacity(0.35), radius: size * 0.03, y: size * 0.03)
                .padding(size * 0.1)
            Text(piece.glyph)
                .font(.system(size: size * 0.48))
                .foregroundStyle(isWhite ? Color(white: 0.15) : Color(white: 0.95))
        }
    }

    static func outlineGlyph(_ kind: PieceKind) -> String {
        let base: String
        switch kind {
        case .king: base = "\u{2654}"
        case .queen: base = "\u{2655}"
        case .rook: base = "\u{2656}"
        case .bishop: base = "\u{2657}"
        case .knight: base = "\u{2658}"
        case .pawn: base = "\u{2659}"
        }
        return base + "\u{FE0E}"
    }
}
