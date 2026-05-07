// Sources/Aesthetic/ToggleIcon.swift
import SwiftUI

/// Icon used by ExpandAllToggle. Two horizontal lines + a center arrow.
/// `expanded == false` (default) shows ↓ between two lines (state means
/// "click to expand all"). `expanded == true` shows ↑.
struct ToggleIcon: View {
    let expanded: Bool

    var body: some View {
        Canvas { ctx, size in
            let w = size.width
            let h = size.height
            let stroke = StrokeStyle(lineWidth: 1.3, lineCap: .round, lineJoin: .round)
            let color = GraphicsContext.Shading.color(.white.opacity(0.78))

            // top horizontal line
            var top = Path()
            top.move(to: CGPoint(x: w * 0.08, y: h * 0.25))
            top.addLine(to: CGPoint(x: w * 0.92, y: h * 0.25))
            ctx.stroke(top, with: color, style: stroke)

            // bottom horizontal line
            var bot = Path()
            bot.move(to: CGPoint(x: w * 0.08, y: h * 0.75))
            bot.addLine(to: CGPoint(x: w * 0.92, y: h * 0.75))
            ctx.stroke(bot, with: color, style: stroke)

            // center arrow (down or up)
            var arrow = Path()
            if expanded {
                // ↑ collapse
                arrow.move(to: CGPoint(x: w * 0.50, y: h * 0.62))
                arrow.addLine(to: CGPoint(x: w * 0.50, y: h * 0.38))
                arrow.move(to: CGPoint(x: w * 0.38, y: h * 0.50))
                arrow.addLine(to: CGPoint(x: w * 0.50, y: h * 0.38))
                arrow.addLine(to: CGPoint(x: w * 0.62, y: h * 0.50))
            } else {
                // ↓ expand
                arrow.move(to: CGPoint(x: w * 0.50, y: h * 0.38))
                arrow.addLine(to: CGPoint(x: w * 0.50, y: h * 0.62))
                arrow.move(to: CGPoint(x: w * 0.38, y: h * 0.50))
                arrow.addLine(to: CGPoint(x: w * 0.50, y: h * 0.62))
                arrow.addLine(to: CGPoint(x: w * 0.62, y: h * 0.50))
            }
            ctx.stroke(arrow, with: color, style: stroke)
        }
    }
}
