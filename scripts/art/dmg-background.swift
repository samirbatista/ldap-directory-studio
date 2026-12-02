// Gera o fundo da janela do DMG (660 x 400 pontos) e, opcionalmente, uma prévia da janela.
//   swift scripts/art/dmg-background.swift <saida.png> [escala=2] [estilo=gold|night]
//   swift scripts/art/dmg-background.swift <saida.png> 2 night --mockup <icone.png>
// Ícones no DMG: app em (170, 190) e Aplicativos em (490, 190), em pontos a partir do canto
// superior esquerdo (as mesmas posições usadas por scripts/package.sh).
import AppKit

let a = CommandLine.arguments
let out = a.count > 1 ? a[1] : "dmg-background.png"
let scale = a.count > 2 ? CGFloat(Double(a[2]) ?? 2) : 2
let style = a.count > 3 ? a[3] : "gold"
let mockupIcon: String? = a.firstIndex(of: "--mockup").flatMap { $0 + 1 < a.count ? a[$0 + 1] : nil }

let W: CGFloat = 660, H: CGFloat = 400
let appPos = CGPoint(x: 170, y: 190), appsPos = CGPoint(x: 490, y: 190)
let night = style == "night"

func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}
func gradient(_ s: [(CGFloat, CGColor)]) -> CGGradient {
    CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!, colors: s.map(\.1) as CFArray, locations: s.map(\.0))!
}

/// Desenha o fundo em um contexto com origem no canto inferior esquerdo, em pontos.
func drawBackground(_ ctx: CGContext) {
    // y medido de cima (como no Finder).
    func P(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: H - y) }

    if night {
        ctx.drawLinearGradient(gradient([(0, rgb(0x232A40)), (0.65, rgb(0x141826)), (1, rgb(0x0D0F18))]),
                               start: P(0, 0), end: P(0, H), options: [])
        ctx.drawRadialGradient(gradient([(0, rgb(0xFFD36B, 0.55)), (0.35, rgb(0xF4A23A, 0.25)), (1, rgb(0xC9702A, 0))]),
                               startCenter: P(W / 2, H + 60), startRadius: 0, endCenter: P(W / 2, H + 60), endRadius: 520,
                               options: [])
    } else {
        ctx.drawLinearGradient(gradient([(0, rgb(0xFFF8E6)), (0.6, rgb(0xF7E3B0)), (1, rgb(0xECC977))]),
                               start: P(0, 0), end: P(0, H), options: [])
    }

    // Árvore decorativa, bem sutil, nos cantos (o mesmo motivo do ícone).
    let deco = night ? rgb(0xF2B84B, 0.10) : rgb(0x8A5A12, 0.08)
    ctx.setStrokeColor(deco); ctx.setFillColor(deco); ctx.setLineWidth(3); ctx.setLineCap(.round)
    func tree(_ o: CGPoint, _ s: CGFloat) {
        let root = CGPoint(x: o.x, y: o.y), kids = [-1.0, 0, 1].map { CGPoint(x: o.x + $0 * 46 * s, y: o.y - 52 * s) }
        for k in kids {
            ctx.move(to: root)
            ctx.addCurve(to: k, control1: CGPoint(x: root.x, y: root.y - 28 * s), control2: CGPoint(x: k.x, y: k.y + 28 * s))
        }
        ctx.strokePath()
        ctx.fillEllipse(in: CGRect(x: root.x - 10 * s, y: root.y - 10 * s, width: 20 * s, height: 20 * s))
        for k in kids { ctx.fillEllipse(in: CGRect(x: k.x - 7 * s, y: k.y - 7 * s, width: 14 * s, height: 14 * s)) }
    }
    tree(P(58, 300), 1.1)
    tree(P(612, 64), 0.9)

    // Título.
    let titleColor = night ? NSColor(cgColor: rgb(0xF6D58A))! : NSColor(cgColor: rgb(0x6B4410))!
    let subColor = night ? NSColor(cgColor: rgb(0xD9C9A3, 0.85))! : NSColor(cgColor: rgb(0x7A5A2A, 0.85))!
    func text(_ s: String, _ font: NSFont, _ color: NSColor, centerX: CGFloat, top: CGFloat) {
        let attr = NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: color])
        let size = attr.size()
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        attr.draw(at: NSPoint(x: centerX - size.width / 2, y: H - top - size.height))
        NSGraphicsContext.restoreGraphicsState()
    }
    text("LDAP Directory Studio", .systemFont(ofSize: 22, weight: .semibold), titleColor, centerX: W / 2, top: 34)

    // Seta curva do app para Aplicativos.
    let from = P(appPos.x + 78, appPos.y - 6), to = P(appsPos.x - 80, appsPos.y - 6)
    let arrow = CGMutablePath()
    arrow.move(to: from)
    arrow.addCurve(to: to, control1: CGPoint(x: from.x + 50, y: from.y + 34), control2: CGPoint(x: to.x - 50, y: to.y + 34))
    let shaft = arrow.copy(strokingWithWidth: 6, lineCap: .round, lineJoin: .round, miterLimit: 1)
    // Ponta: triângulo na direção final da curva.
    let dir = atan2(to.y - (to.y + 34), to.x - (to.x - 50))
    let len: CGFloat = 22, half: CGFloat = 13
    let tip = CGPoint(x: to.x + cos(dir) * 8, y: to.y + sin(dir) * 8)
    let head = CGMutablePath()
    head.move(to: tip)
    head.addLine(to: CGPoint(x: tip.x - len * cos(dir) + half * sin(dir), y: tip.y - len * sin(dir) - half * cos(dir)))
    head.addLine(to: CGPoint(x: tip.x - len * cos(dir) - half * sin(dir), y: tip.y - len * sin(dir) + half * cos(dir)))
    head.closeSubpath()
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -1), blur: night ? 10 : 4,
                  color: night ? rgb(0xF4B544, 0.6) : rgb(0x6B4410, 0.25))
    ctx.addPath(shaft); ctx.addPath(head)
    ctx.setFillColor(night ? rgb(0xF0BC52) : rgb(0xC08A2A))
    ctx.fillPath()
    ctx.restoreGState()

    text("Arraste o app para Aplicativos para instalar", .systemFont(ofSize: 14, weight: .regular), subColor,
         centerX: W / 2, top: 318)
}

func bitmap(_ w: CGFloat, _ h: CGFloat) -> (NSBitmapImageRep, CGContext) {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(w * scale), pixelsHigh: Int(h * scale),
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: w, height: h)   // 72 dpi lógico: o Finder usa o tamanho em pontos
    // Com rep.size em pontos, o contexto já vem com a escala (pixels por ponto) aplicada.
    let ctx = NSGraphicsContext(bitmapImageRep: rep)!.cgContext
    return (rep, ctx)
}

if let iconPath = mockupIcon {
    // Prévia: janela do Finder com barra de título, fundo e os dois ícones.
    let bar: CGFloat = 28, pad: CGFloat = 40
    let (rep, ctx) = bitmap(W + 2 * pad, H + bar + 2 * pad)
    let win = CGRect(x: pad, y: pad, width: W, height: H + bar)
    let shape = CGPath(roundedRect: win, cornerWidth: 10, cornerHeight: 10, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 30, color: rgb(0x000000, 0.35))
    ctx.addPath(shape); ctx.setFillColor(rgb(0xECECEC)); ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(shape); ctx.clip()
    ctx.setFillColor(night ? rgb(0x2B2B30) : rgb(0xE9E7E3))
    ctx.fill(CGRect(x: win.minX, y: win.maxY - bar, width: W, height: bar))
    for (i, c) in [0xFF5F57, 0xFEBC2E, 0x28C840].enumerated() {
        ctx.setFillColor(rgb(UInt32(c)))
        ctx.fillEllipse(in: CGRect(x: win.minX + 14 + CGFloat(i) * 20, y: win.maxY - bar / 2 - 6, width: 12, height: 12))
    }
    let title = NSAttributedString(string: "LDAP Directory Studio", attributes: [
        .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
        .foregroundColor: night ? NSColor(white: 0.85, alpha: 1) : NSColor(white: 0.3, alpha: 1)])
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
    title.draw(at: NSPoint(x: win.midX - title.size().width / 2, y: win.maxY - bar / 2 - title.size().height / 2))
    NSGraphicsContext.restoreGraphicsState()
    ctx.translateBy(x: win.minX, y: win.minY)
    ctx.clip(to: CGRect(x: 0, y: 0, width: W, height: H))
    drawBackground(ctx)
    // Ícones de 128 pt com rótulo.
    func place(_ img: NSImage, _ center: CGPoint, _ label: String) {
        let r = CGRect(x: center.x - 64, y: H - center.y - 64, width: 128, height: 128)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        img.draw(in: r)
        let l = NSAttributedString(string: label, attributes: [.font: NSFont.systemFont(ofSize: 12),
            .foregroundColor: night ? NSColor.white : NSColor.black])
        l.draw(at: NSPoint(x: center.x - l.size().width / 2, y: r.minY - 18))
        NSGraphicsContext.restoreGraphicsState()
    }
    place(NSImage(contentsOfFile: iconPath)!, appPos, "LDAP Directory Studio")
    place(NSWorkspace.shared.icon(forFile: "/Applications"), appsPos, "Aplicativos")
    ctx.restoreGState()
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
} else {
    let (rep, ctx) = bitmap(W, H)
    drawBackground(ctx)
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
}
print("OK: \(out)")
