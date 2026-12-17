import SwiftUI

/// The studio and the exported illustrations share the same airframe and timeline.
struct OnboardingFlightStudio: View, Equatable {
    let progress: Double

    var body: some View {
        ZStack(alignment: .topLeading) {
            LinearGradient(colors: [paint(0x34_44_57), paint(0x25_31_42)], startPoint: .top, endPoint: .bottom)
            Canvas { ctx, _ in
                var grid = Path()
                for i in -18...18 {
                    let x = CGFloat(i * 42)
                    for direction in [-1.0, 1.0] {
                        grid.move(to: CGPoint(x: 180 + x * 0.42, y: 96))
                        grid.addLine(to: CGPoint(x: 180 + x + 262 * direction, y: 206))
                    }
                }
                ctx.stroke(grid, with: .color(.white.opacity(0.16)), lineWidth: 0.6)
                for (x, color) in [(0.0, 0xE4_78_5E), (360.0, 0x6E_BA_7D)] {
                    var axis = Path()
                    axis.move(to: CGPoint(x: x, y: 123))
                    axis.addLine(to: CGPoint(x: 360 - x, y: 250))
                    ctx.stroke(axis, with: .color(paint(color).opacity(0.48)), lineWidth: 1)
                }
                for (x, y, color) in [(294.0, 15.0, 0x26_AC_FF), (278, 41, 0x36_C9_7A), (310, 41, 0xFC_4B_53)] {
                    var axis = Path()
                    axis.move(to: CGPoint(x: 294, y: 32))
                    axis.addLine(to: CGPoint(x: x, y: y))
                    ctx.stroke(axis, with: .color(paint(color)), lineWidth: 2)
                    ctx.fill(
                        Path(ellipseIn: CGRect(x: x - 4, y: y - 4, width: 8, height: 8)), with: .color(paint(color)))
                }
            }
            Ellipse().fill(.black.opacity(0.36)).frame(width: 184, height: 18)
                .blur(radius: 5).offset(x: 89, y: 157)
            OnboardingPlane(progress: progress).equatable().frame(width: 256, height: 128).offset(x: 50, y: 46)
            VStack(spacing: 6) {
                ForEach(["cube", "airplane", "point.3.connected.trianglepath.dotted", "move.3d"], id: \.self) { name in
                    Image(systemName: name)
                        .font(.system(size: 17, weight: .medium)).foregroundStyle(.white)
                        .frame(width: 28, height: 28)
                        .background(
                            progress > 0.22 && name == "airplane" ? paint(0x16_74_EE) : .black.opacity(0.42),
                            in: RoundedRectangle(cornerRadius: 6))
                }
            }
            .offset(x: 11, y: 9)
            VStack(spacing: 12) {
                ForEach([0xF3_F7_FF, 0xFF_B0_26, 0x0E_65_EC, 0x59_6E_89], id: \.self) { rgb in
                    Circle().fill(paint(rgb).gradient)
                        .overlay { Circle().strokeBorder(.white.opacity(0.25), lineWidth: 1) }
                        .frame(width: 22, height: 22)
                }
            }
            .offset(x: 322, y: 32)
        }
        .frame(width: 360, height: 206).clipped()
        .accessibilityHidden(true)
    }
}

struct OnboardingPlane: View, Equatable {
    let progress: Double

    var body: some View {
        Canvas { context, size in
            let scale = min(size.width / 400, size.height / 200)
            context.translateBy(x: (size.width - scale * 400) / 2, y: (size.height - scale * 200) / 2)
            context.scaleBy(x: scale, y: scale)
            Airframe(canvas: context, progress: progress).draw()
        }
        .accessibilityHidden(true)
    }
}

private func paint(_ value: Int, from base: Int = 0, mix: Double = 1) -> Color {
    func channel(_ bits: Int) -> Double {
        let start = Double((base >> bits) & 255)
        let end = Double((value >> bits) & 255)
        return (start + mix * (end - start)) / 255
    }
    return Color(red: channel(16), green: channel(8), blue: channel(0))
}

private struct Airframe {
    let canvas: GraphicsContext
    let progress: Double

    private var finish: Double { min(1, max(0, (progress - 0.45) / 0.45)) }
    private var solid: Double { min(1, max(0, progress / 0.3)) }
    private var pen: GraphicsContext {
        var c = canvas
        c.opacity = solid
        return c
    }

    private func polygon(_ points: (CGFloat, CGFloat)...) -> Path {
        var p = Path()
        p.addLines(points.map { CGPoint(x: $0.0, y: $0.1) })
        p.closeSubpath()
        return p
    }

    private func line(_ points: [(CGFloat, CGFloat)], _ color: Color, _ width: CGFloat) {
        var p = Path()
        p.addLines(points.map { CGPoint(x: $0.0, y: $0.1) })
        pen.stroke(p, with: .color(color), style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
    }

    private func tint(_ color: Int, _ base: Int = 0x85_9A_B0) -> Color {
        paint(color, from: base, mix: finish)
    }

    private func coat(_ path: Path, _ colors: [Color]) {
        let bounds = path.boundingRect
        pen.fill(
            path,
            with: .linearGradient(
                Gradient(colors: colors),
                startPoint: CGPoint(x: bounds.midX, y: bounds.minY),
                endPoint: CGPoint(x: bounds.midX, y: bounds.maxY)))
    }

    /// Draw the section ribs inside the same silhouettes as the shaded model.
    private func mesh(_ path: Path) {
        guard solid < 1 else { return }
        var grid = canvas
        grid.opacity = 1 - solid
        let cyan = paint(0x97_DE_FF)
        grid.fill(path, with: .color(cyan.opacity(0.09)))
        grid.stroke(path, with: .color(cyan), lineWidth: 2)
        grid.clip(to: path)
        var ribs = Path()
        for x in stride(from: 0, through: 410, by: 13) {
            ribs.move(to: CGPoint(x: x, y: 0))
            ribs.addQuadCurve(to: CGPoint(x: x, y: 170), control: CGPoint(x: x - 24, y: 95))
        }
        for y in stride(from: 0, through: 160, by: 10) {
            ribs.move(to: CGPoint(x: 0, y: y))
            ribs.addQuadCurve(to: CGPoint(x: 400, y: y), control: CGPoint(x: 200, y: y + 17))
        }
        grid.stroke(ribs, with: .color(cyan.opacity(0.78)), lineWidth: 1.25)
    }

    private var hull: Path {
        var p = Path()
        p.move(to: CGPoint(x: 39, y: 89))
        p.addCurve(to: CGPoint(x: 215, y: 58), control1: CGPoint(x: 126, y: 86), control2: CGPoint(x: 120, y: 55))
        p.addQuadCurve(to: CGPoint(x: 292, y: 74), control: CGPoint(x: 251, y: 58))
        p.addCurve(to: CGPoint(x: 351, y: 95), control1: CGPoint(x: 335, y: 75), control2: CGPoint(x: 353, y: 77))
        p.addQuadCurve(to: CGPoint(x: 333, y: 123), control: CGPoint(x: 351, y: 116))
        p.addCurve(to: CGPoint(x: 158, y: 142), control1: CGPoint(x: 280, y: 139), control2: CGPoint(x: 204, y: 147))
        p.addQuadCurve(to: CGPoint(x: 39, y: 111), control: CGPoint(x: 109, y: 134))
        p.closeSubpath()
        return p
    }

    func draw() {
        let blue = tint(0x0D_5B_F6)
        let navy = tint(0x09_2E_86, 0x43_57_74)
        let gold = tint(0xFF_B2_19, 0xBB_C9_D3)
        let silver = tint(0xBC_D2_E7, 0x9E_AF_C2)
        let fin = polygon((43, 100), (33, 38), (60, 31), (73, 34), (97, 93))
        let farWing = polygon((208, 75), (91, 14), (142, 8), (275, 64))
        let wing = polygon((154, 71), (205, 69), (194, 133), (142, 138))
        let tail = polygon((6, 99), (68, 90), (111, 104), (52, 113))
        let body = hull
        coat(farWing, [silver, paint(0xFC_FE_FF), silver])
        pen.fill(polygon((91, 14), (142, 8), (159, 14), (105, 22)), with: .color(blue))
        line([(105, 22), (213, 76)], navy, 2.5)
        landingGear()
        coat(fin, [blue, navy])
        pen.fill(polygon((37, 66), (82, 59), (85, 67), (38, 73)), with: .color(gold))
        coat(body, [.white, paint(0xD7_E3_F1), silver])
        var belly = pen
        belly.clip(to: body)
        belly.fill(
            polygon((35, 98), (153, 109), (355, 95), (360, 145), (38, 145)),
            with: .linearGradient(
                Gradient(colors: [blue, navy]), startPoint: .init(x: 200, y: 105),
                endPoint: .init(x: 200, y: 144)))
        belly.fill(polygon((35, 97), (155, 102), (355, 90), (355, 98), (153, 111)), with: .color(gold))
        coat(tail, [.white, silver])
        pen.fill(polygon((6, 99), (25, 96), (72, 110), (52, 113)), with: .color(blue))
        let glass = [tint(0x11_23_37, 0x41_55_69), tint(0x4D_76_96, 0x6B_7F_95)]
        coat(polygon((111, 86), (147, 74), (146, 95), (119, 95)), glass)
        coat(polygon((201, 70), (228, 68), (239, 89), (202, 92)), glass)
        coat(polygon((235, 68), (254, 68), (282, 76), (271, 88), (246, 89)), glass)
        coat(polygon((291, 79), (318, 81), (322, 90), (287, 91)), glass)
        line([(242, 71), (259, 86)], .white.opacity(0.36), 3)
        line([(225, 111), (204, 143), (189, 131)], silver, 4)
        coat(wing, [.white, silver, tint(0x7F_9C_BA)])
        coat(polygon((144, 124), (195, 120), (194, 133), (142, 138)), [blue, navy])
        line([(144, 124), (195, 120)], gold, 3)
        line([(153, 73), (143, 132)], .white.opacity(0.78), 2)
        propeller(gold)
        for shape in [farWing, fin, body, tail, wing] { mesh(shape) }
    }

    private func landingGear() {
        for (x, y, dx) in [(202.0, 156.0, 12.0), (253, 176, -8), (316, 155, -2)] {
            line([(x + dx, 119), (x, y)], paint(0xAA_B9_CB), 6)
            line([(x + dx - 1, 119), (x - 1, y)], .white, 2)
            let tire = Path(ellipseIn: CGRect(x: x - 8, y: y - 10, width: 16, height: 22))
            coat(tire, [paint(0x32_37_41), paint(0x09_0F_1A)])
            pen.fill(Path(ellipseIn: CGRect(x: x, y: y - 4, width: 5, height: 9)), with: .color(.gray))
        }
    }

    private func propeller(_ gold: Color) {
        coat(
            polygon((333, 80), (350, 85), (354, 103), (342, 116), (337, 113)),
            [paint(0x43_50_62), paint(0x09_11_1C)])
        line([(347, 94), (361, 94)], .black, 7)
        let blades = polygon(
            (343, 50), (351, 59), (363, 93), (380, 126), (379, 136), (371, 127),
            (357, 98), (343, 59))
        coat(blades, [paint(0x53_5C_70), .black, paint(0x43_4D_5E)])
        line([(344, 50), (347, 57)], gold, 3)
        line([(376, 130), (379, 136)], gold, 3)
        coat(Path(ellipseIn: CGRect(x: 351, y: 83, width: 24, height: 22)), [.white, gold, tint(0xB9_60_0C)])
    }
}
