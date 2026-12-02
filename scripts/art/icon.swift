// Gera o ícone do app (PNG quadrado) desenhado com CoreGraphics.
//   swift scripts/art/icon.swift <saida.png> [tamanho=1024] [estilo=gold|night]
// O desenho é uma árvore de nós (a DIT de um diretório LDAP) sobre o corpo arredondado do ícone
// no padrão do macOS (824/1024 com cantos de ~185).
import AppKit

let args = CommandLine.arguments
let out = args.count > 1 ? args[1] : "icon.png"
let size = args.count > 2 ? Int(args[2]) ?? 1024 : 1024
let style = args.count > 3 ? args[3] : "gold"

func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: a)
}

func gradient(_ stops: [(CGFloat, CGColor)]) -> CGGradient {
    CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!, colors: stops.map(\.1) as CFArray,
               locations: stops.map(\.0))!
}

let S = CGFloat(size)
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
                           samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                           bytesPerRow: 0, bitsPerPixel: 0)!
let ctx = NSGraphicsContext(bitmapImageRep: rep)!.cgContext
ctx.clear(CGRect(x: 0, y: 0, width: S, height: S))
ctx.setShouldAntialias(true)
ctx.interpolationQuality = .high

// Corpo do ícone (grade do macOS: 824 de 1024, raio ~185) com sombra.
let inset = S * 100 / 1024
let body = CGRect(x: inset, y: inset, width: S - 2 * inset, height: S - 2 * inset)
let radius = S * 185 / 1024
let bodyPath = CGPath(roundedRect: body, cornerWidth: radius, cornerHeight: radius, transform: nil)

ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -S * 10 / 1024), blur: S * 26 / 1024, color: rgb(0x000000, 0.35))
ctx.addPath(bodyPath)
ctx.setFillColor(rgb(0x000000))
ctx.fillPath()
ctx.restoreGState()

ctx.saveGState()
ctx.addPath(bodyPath)
ctx.clip()

// Ponto no corpo: (x, y) em 0...1, y medido de cima para baixo.
func P(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: body.minX + x * body.width, y: body.maxY - y * body.height) }

if style == "night" {
    ctx.drawLinearGradient(gradient([(0, rgb(0x232A40)), (0.62, rgb(0x121625)), (1, rgb(0x0A0C14))]),
                           start: CGPoint(x: 0, y: body.maxY), end: CGPoint(x: 0, y: body.minY), options: [])
    // Brilho de pôr do sol na base (golden hour).
    ctx.drawRadialGradient(gradient([(0, rgb(0xFFD36B, 0.95)), (0.30, rgb(0xF4A23A, 0.55)), (0.65, rgb(0xC9702A, 0.18)),
                                     (1, rgb(0xC9702A, 0))]),
                           startCenter: P(0.5, 1.12), startRadius: 0, endCenter: P(0.5, 1.12), endRadius: body.width * 0.82,
                           options: [])
} else {
    ctx.drawLinearGradient(gradient([(0, rgb(0xFFEDB0)), (0.45, rgb(0xEDBB52)), (1, rgb(0xB27A1C))]),
                           start: CGPoint(x: 0, y: body.maxY), end: CGPoint(x: 0, y: body.minY), options: [])
    // Reflexo suave no topo.
    ctx.drawRadialGradient(gradient([(0, rgb(0xFFFFFF, 0.45)), (1, rgb(0xFFFFFF, 0))]),
                           startCenter: P(0.32, -0.05), startRadius: 0, endCenter: P(0.32, -0.05), endRadius: body.width * 0.75,
                           options: [])
}

// Árvore: raiz, três ramos e as folhas (um pouco recolhida para o centro, com margem nas bordas).
struct Node { let p: CGPoint; let r: CGFloat }
func T(_ x: CGFloat, _ y: CGFloat) -> CGPoint { P(0.5 + (x - 0.5) * 0.86, 0.5 + (y - 0.5) * 0.92) }
let root = Node(p: T(0.5, 0.25), r: 0.078)
let mids = [Node(p: T(0.22, 0.51), r: 0.060), Node(p: T(0.5, 0.51), r: 0.060), Node(p: T(0.78, 0.51), r: 0.060)]
let leaves: [(Int, Node)] = [
    (0, Node(p: T(0.12, 0.77), r: 0.046)), (0, Node(p: T(0.32, 0.77), r: 0.046)),
    (1, Node(p: T(0.5, 0.77), r: 0.046)),
    (2, Node(p: T(0.68, 0.77), r: 0.046)), (2, Node(p: T(0.88, 0.77), r: 0.046)),
]

func edge(_ a: CGPoint, _ b: CGPoint) -> CGPath {
    let p = CGMutablePath()
    p.move(to: a)
    let dy = (a.y - b.y) * 0.55
    p.addCurve(to: b, control1: CGPoint(x: a.x, y: a.y - dy), control2: CGPoint(x: b.x, y: b.y + dy))
    return p
}

let edges = CGMutablePath()
for m in mids { edges.addPath(edge(root.p, m.p)) }
for (i, l) in leaves { edges.addPath(edge(mids[i].p, l.p)) }
let lineWidth = body.width * 0.030

if style == "night" {
    // Arestas douradas com brilho.
    let stroked = edges.copy(strokingWithWidth: lineWidth, lineCap: .round, lineJoin: .round, miterLimit: 1)
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: S * 18 / 1024, color: rgb(0xF4B544, 0.55))
    ctx.addPath(stroked); ctx.setFillColor(rgb(0xE2A63C)); ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(stroked); ctx.clip()
    ctx.drawLinearGradient(gradient([(0, rgb(0xFFE7A3)), (1, rgb(0xC98A2A))]),
                           start: CGPoint(x: 0, y: body.maxY), end: CGPoint(x: 0, y: body.minY), options: [])
    ctx.restoreGState()
} else {
    ctx.addPath(edges)
    ctx.setStrokeColor(rgb(0x4A3310, 0.85))
    ctx.setLineWidth(lineWidth)
    ctx.setLineCap(.round)
    ctx.strokePath()
}

func drawNode(_ n: Node) {
    let r = n.r * body.width
    let rect = CGRect(x: n.p.x - r, y: n.p.y - r, width: 2 * r, height: 2 * r)
    if style == "night" {
        ctx.saveGState()
        ctx.setShadow(offset: .zero, blur: S * 30 / 1024, color: rgb(0xFFC85A, 0.7))
        ctx.addEllipse(in: rect); ctx.setFillColor(rgb(0xE9AE45)); ctx.fillPath()
        ctx.restoreGState()
        ctx.saveGState()
        ctx.addEllipse(in: rect); ctx.clip()
        let hl = CGPoint(x: n.p.x - r * 0.35, y: n.p.y + r * 0.40)
        ctx.drawRadialGradient(gradient([(0, rgb(0xFFF6D2)), (0.45, rgb(0xF0BC52)), (1, rgb(0x9C6414))]),
                               startCenter: hl, startRadius: 0, endCenter: n.p, endRadius: r * 1.05, options: [])
        ctx.restoreGState()
    } else {
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -S * 4 / 1024), blur: S * 10 / 1024, color: rgb(0x5A3A08, 0.45))
        ctx.addEllipse(in: rect); ctx.setFillColor(rgb(0x3B2A0E)); ctx.fillPath()
        ctx.restoreGState()
        // Anel claro e núcleo.
        let inner = rect.insetBy(dx: r * 0.30, dy: r * 0.30)
        ctx.saveGState()
        ctx.addEllipse(in: inner); ctx.clip()
        ctx.drawLinearGradient(gradient([(0, rgb(0xFFF1C4)), (1, rgb(0xE2A83F))]),
                               start: CGPoint(x: 0, y: inner.maxY), end: CGPoint(x: 0, y: inner.minY), options: [])
        ctx.restoreGState()
    }
}
drawNode(root)
mids.forEach(drawNode)
leaves.forEach { drawNode($0.1) }

// Borda interna sutil.
ctx.restoreGState()
ctx.addPath(bodyPath)
ctx.setStrokeColor(style == "night" ? rgb(0xFFFFFF, 0.10) : rgb(0xFFFFFF, 0.35))
ctx.setLineWidth(S * 2 / 1024)
ctx.strokePath()

try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
print("OK: \(out)")
