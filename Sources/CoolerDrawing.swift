import SwiftUI

struct CoolerDrawing: View {
    var active: Bool
    var color: Color

    var body: some View {
        Canvas { ctx, size in
            let d = min(size.width, size.height) * 0.96
            let origin = CGPoint(x: (size.width - d) / 2, y: (size.height - d) / 2)
            var c = ctx
            c.translateBy(x: origin.x, y: origin.y)
            c.scaleBy(x: d / 200, y: d / 200)

            let caseOutline = RoundedRectangle(cornerRadius: 31).path(in: CGRect(x: 9, y: 9, width: 182, height: 182))
            let graphite = Color(red: 0.22, green: 0.24, blue: 0.28)
            let black = Color(red: 0.04, green: 0.043, blue: 0.052)
            var shell = c
            shell.addFilter(.shadow(color: .black.opacity(0.67), radius: 9, x: 0, y: 8))
            shell.fill(caseOutline, with: .linearGradient(Gradient(colors: [graphite, black]),
                                                        startPoint: .zero, endPoint: CGPoint(x: 182, y: 175)))
            c.stroke(caseOutline, with: .color(.white.opacity(0.19)), lineWidth: 1)
            c.stroke(RoundedRectangle(cornerRadius: 25).path(in: CGRect(x: 14, y: 14, width: 172, height: 172)),
                     with: .color(.black.opacity(0.62)), lineWidth: 1)

            // Staggered slots in the four corners of the housing.
            for quadrant in 0..<4 {
                var corner = c
                corner.translateBy(x: 100, y: 100)
                corner.rotate(by: .degrees(Double(quadrant) * 90))
                for index in 0..<6 {
                    let offset = Double(index)
                    let slot = CGRect(x: -74 + offset * 4, y: -66 - offset * 1.35,
                                      width: 1.7, height: 23 - offset * 2)
                    corner.fill(Capsule().path(in: slot), with: .color(.black.opacity(0.42)))
                }
                corner.fill(Circle().path(in: CGRect(x: -65, y: -67, width: 4, height: 4)),
                            with: .color(.white.opacity(0.24)))
            }

            func disc(_ radius: CGFloat) -> Path {
                Circle().path(in: CGRect(x: 100 - radius, y: 100 - radius, width: 2 * radius, height: 2 * radius))
            }
            c.fill(disc(77), with: .color(black))
            c.stroke(disc(76), with: .color(.white.opacity(0.15)), lineWidth: 0.9)
            c.stroke(disc(72), with: .color(.white.opacity(0.09)), lineWidth: 0.8)

            var spokes = c
            spokes.translateBy(x: 100, y: 100)
            for tick in 0..<60 {
                let long = tick.isMultiple(of: 5)
                var mark = Path()
                mark.move(to: CGPoint(x: 66, y: 0))
                mark.addLine(to: CGPoint(x: long ? 71 : 69, y: 0))
                spokes.stroke(mark, with: .color(.white.opacity(long ? 0.29 : 0.12)), lineWidth: 0.8)
                spokes.rotate(by: .degrees(6))
            }

            var blade = Path()
            blade.move(to: CGPoint(x: 16, y: -7))
            blade.addQuadCurve(to: CGPoint(x: 51, y: -23), control: CGPoint(x: 29, y: -29))
            blade.addQuadCurve(to: CGPoint(x: 62, y: -9), control: CGPoint(x: 60, y: -21))
            blade.addQuadCurve(to: CGPoint(x: 17, y: 3), control: CGPoint(x: 49, y: 7))
            blade.closeSubpath()
            for _ in 0..<11 {
                spokes.fill(blade, with: .linearGradient(
                    Gradient(colors: [graphite, Color(red: 0.115, green: 0.132, blue: 0.161)]),
                    startPoint: CGPoint(x: 52, y: -24), endPoint: CGPoint(x: 43, y: 8)
                ))
                spokes.stroke(blade, with: .color(.white.opacity(0.14)), lineWidth: 0.55)
                spokes.rotate(by: .degrees(360 / 11))
            }

            let ring = disc(64.1)
            if active {
                var glow = c
                glow.addFilter(.blur(radius: 4))
                glow.stroke(ring, with: .color(color.opacity(0.75)), lineWidth: 3)
            }
            c.stroke(ring, with: .color(color.opacity(active ? 0.95 : 0.28)), lineWidth: 1.15)
            c.fill(disc(19), with: .linearGradient(Gradient(colors: [graphite, black]),
                                                startPoint: CGPoint(x: 88, y: 84), endPoint: CGPoint(x: 110, y: 118)))
            c.stroke(disc(19), with: .color(.white.opacity(0.19)), lineWidth: 0.75)
            c.fill(disc(4), with: .color(color.opacity(active ? 0.8 : 0.46)))
            c.stroke(disc(9), with: .color(.white.opacity(0.11)), lineWidth: 0.6)
        }
    }
}
