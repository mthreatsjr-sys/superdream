import CoreGraphics
import CoreText
import Foundation

#if canImport(UIKit)
  import UIKit
#endif

// Keep the printed stock independent of VBlank, fade, flip angle and clock blink.
private struct CardPrint: Equatable {
  static let gyms = ["Stone", "Knuckle", "Dynamo", "Heat", "Balance", "Feather", "Mind", "Rain"]
  // The printed face and VoiceOver use sentence case for these all-caps rows.
  static var categories: [String] {
    func label(_ address: UInt32, capitals: Set<Int> = [0]) -> String {
      cartridgeText(address).lowercased().split(separator: " ").enumerated().map { i, word in
        capitals.contains(i) ? word.capitalized : String(word)
      }.joined(separator: " ")
    }
    return [
      label(0x085e_cfb8, capitals: [0, 2]), label(0x085e_cfcd), label(0x085e_d010),
      label(0x085e_d085).replacingOccurrences(of: " w/", with: " with "),
      "Contest wins with friends", label(0x085e_d0b6),
    ]
  }
  let name, serial, money, time: String
  let dex: String?
  let badges, stars: Int
  let female: Bool
  let records: [String?]

  init(_ state: TrainerCardState, _ name: String) {
    self.name = name
    serial = String(format: "%05d", state.trainerID)
    money = String(state.money)
    time = String(format: "%d:%02d", state.hours, state.minutes)
    dex = state.hasDex ? String(state.caught) : nil
    badges = Int(state.badges)
    stars = Int(state.stars)
    female = state.female
    let debut = state.debutHours != 0 || state.debutMinutes != 0 || state.debutSeconds != 0
    records = [
      debut
        ? String(format: "%d:%02d:%02d", state.debutHours, state.debutMinutes, state.debutSeconds)
        : nil,
      state.wins != 0 || state.losses != 0 ? "W \(state.wins)   L \(state.losses)" : nil,
      state.trades > 0 ? String(state.trades) : nil,
      state.blocks > 0 ? String(state.blocks) : nil,
      state.contests > 0 ? String(state.contests) : nil,
      state.points > 0 ? "\(state.points) BP" : nil,
    ]
  }

  func description(back: Bool) -> String {
    if back {
      let categories = Self.categories
      return
        ([name + "’s " + cartridgeText(0x085e_cfab).capitalized]
        + categories.indices.map {
          categories[$0] + ", " + (records[$0] ?? "no record")
        }).joined(separator: ". ")
    }
    var lines = [name, "ID " + serial, "\(stars) stars", "Money " + money]
    if let dex { lines.append("Pokédex " + dex) }
    lines += ["Play time " + time, "\(badges.nonzeroBitCount) of 8 badges"]
    for i in Self.gyms.indices where badges & (1 << i) != 0 { lines.append(Self.gyms[i]) }
    return lines.joined(separator: ". ")
  }
}

private let navy = 0x091f32
private let ivory = 0xfff6d6
private let brass = 0xffd477
private let sea = 0x076d6b
private let displayType = "AvenirNextCondensed-HeavyItalic"
private let labelType = "AvenirNextCondensed-DemiBold"
private let numberType = "AvenirNext-Bold"

private func color(_ hex: Int, _ alpha: CGFloat = 1) -> CGColor {
  CGColor(
    red: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255,
    blue: CGFloat(hex & 255) / 255, alpha: alpha)
}

// Each segment ends at the last pair. One or two preceding pairs are the
// quadratic or cubic handles. Keep the die outlines in card coordinates.
private func path(_ x: CGFloat, _ y: CGFloat, _ segments: [CGFloat]...) -> CGPath {
  let p = CGMutablePath()
  p.move(to: CGPoint(x: x, y: y))
  for s in segments {
    let end = CGPoint(x: s[s.count - 2], y: s[s.count - 1])
    switch s.count {
    case 2: p.addLine(to: end)
    case 4: p.addQuadCurve(to: end, control: CGPoint(x: s[0], y: s[1]))
    default:
      p.addCurve(to: end, control1: CGPoint(x: s[0], y: s[1]), control2: CGPoint(x: s[2], y: s[3]))
    }
  }
  return p
}

private func disc(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) -> CGPath {
  CGPath(ellipseIn: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r), transform: nil)
}

private func roundedBox(_ rect: CGRect, _ radius: CGFloat) -> CGPath {
  CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
}

private struct CardPress {
  static let size = CGSize(width: 640, height: 416)
  static let bounds = CGRect(origin: .zero, size: size)
  let c: CGContext
  let card: CardPrint
  let prints: PrintedArt
  // The five ranks change both the edge alloy and the tinted field.
  var alloy: Int { [0x48e6ba, 0x83a9a0, 0xf5a766, 0xe1e9ff, 0xffdb55][card.stars] }
  var enamel: Int { [0x007966, 0x396464, 0x90502f, 0x5a7087, 0xbd7e1f][card.stars] }

  func fill(_ p: CGPath, _ ink: Int, _ alpha: CGFloat = 1) {
    c.setFillColor(color(ink, alpha))
    c.addPath(p)
    c.fillPath()
  }

  func line(_ p: CGPath, _ ink: Int, _ width: CGFloat, _ alpha: CGFloat = 1) {
    c.setStrokeColor(color(ink, alpha))
    c.setLineWidth(width)
    c.addPath(p)
    c.strokePath()
  }

  func wash(_ p: CGPath, _ inks: [Int], _ x: CGFloat, _ y: CGFloat, _ dx: CGFloat, _ dy: CGFloat) {
    c.saveGState()
    c.addPath(p)
    c.clip()
    let g = CGGradient(
      colorsSpace: CGColorSpaceCreateDeviceRGB(),
      colors: inks.map { color($0) } as CFArray, locations: nil)!
    c.drawLinearGradient(
      g, start: CGPoint(x: x, y: y), end: CGPoint(x: x + dx, y: y + dy),
      options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    c.restoreGState()
  }

  // Optical bounds keep accented labels and monospaced serials aligned.
  @discardableResult
  func type(
    _ text: String, _ font: String, _ size: CGFloat, _ ink: Int,
    _ x: CGFloat, _ y: CGFloat, width: CGFloat = 640, align: CGFloat = 0,
    spacing: CGFloat = 0
  ) -> CGFloat {
    let attributes: [NSAttributedString.Key: Any] = [
      .init(kCTFontAttributeName as String): CTFontCreateWithName(font as CFString, size, nil),
      .init(kCTForegroundColorAttributeName as String): color(ink),
      .init(kCTKernAttributeName as String): spacing,
    ]
    let run = CTLineCreateWithAttributedString(
      NSAttributedString(string: text, attributes: attributes))
    let box = CTLineGetBoundsWithOptions(run, .useGlyphPathBounds)
    guard box.width > 0 && box.width.isFinite else { return 0 }
    let scale = min(1, width / box.width)
    c.saveGState()
    c.translateBy(x: x - (box.minX + align * box.width) * scale, y: y + box.midY)
    c.scaleBy(x: scale, y: -1)
    c.textMatrix = .identity
    c.textPosition = .zero
    CTLineDraw(run, c)
    c.restoreGState()
    return box.width * scale
  }

  func printFace(back: Bool) {
    c.saveGState()
    c.setLineCap(.round)
    c.setLineJoin(.round)
    let edge = roundedBox(Self.bounds, 31)
    wash(
      edge, [0xfff9d5, 0xbf8443, 0xffffe0, brass, 0x805039, 0xffed98, ivory],
      135, -80, 370, 540)
    let plate = roundedBox(Self.bounds.insetBy(dx: 3, dy: 3), 28)
    wash(plate, [enamel, alloy, enamel, navy, alloy, enamel], 0, 10, 575, 450)
    line(plate, navy, 2)
    let window = roundedBox(Self.bounds.insetBy(dx: 10, dy: 10), 22)
    c.saveGState()
    c.addPath(window)
    c.clip()
    coast(sunset: back)
    if back { reverse() } else { front() }
    c.restoreGState()
    line(window, navy, 4)
    line(window, ivory, 1.6)
    line(roundedBox(Self.bounds.insetBy(dx: 6, dy: 6), 25), ivory, 0.9, 0.62)
    c.restoreGState()
  }

  // Hand-inked Hoenn coast. The reverse reveals the lighthouse across the bay.
  func coast(sunset: Bool) {
    let sky =
      sunset ? [0x17335c, 0x96709c, 0xf39d80, 0xffde8e] : [0x006784, 0x09b7b8, 0x7bf5cd, 0xffeba0]
    wash(CGPath(rect: Self.bounds, transform: nil), sky, 490, 0, 60, 244)
    let sx: CGFloat = sunset ? 470 : 507
    let sy: CGFloat = sunset ? 203 : 151
    for i in 0..<26 {
      let a = CGFloat(i) * .pi / 13
      fill(
        path(
          sx, sy, [sx + 340 * cos(a), sy + 340 * sin(a)],
          [sx + 340 * cos(a + 0.082), sy + 340 * sin(a + 0.082)]), ivory, 0.082)
    }
    for r: CGFloat in [68, 74, 94, 130, 134, 162] { line(disc(sx, sy, r), ivory, 1, 0.41) }
    fill(disc(sx, sy, 55), 0xfff6b6)
    for i in 0..<3 {
      c.saveGState()
      c.translateBy(x: [377, 525, 535][i], y: [138, 68, 171][i])
      fill(
        path(
          0, 0, [57, -8], [64, -17, 74, -13], [87, -40, 106, -27],
          [118, -34, 126, -16], [150, -20, 162, -6], [194, -2]), ivory, 0.8)
      fill(path(29, 6, [152, 2], [86, 9]), ivory, 0.64)
      c.restoreGState()
    }
    fill(
      path(
        240, 237, [344, 150], [379, 177], [396, 171], [422, 200], [437, 196],
        [471, 222], [537, 187], [553, 199], [628, 132], [650, 222], [640, 270], [240, 270]),
      sunset ? 0x87517a : 0x239392)
    fill(
      path(
        239, 261, [395, 201], [418, 216], [431, 211], [487, 243],
        [575, 211], [640, 184], [640, 282]), sunset ? 0x543965 : 0x126975)
    let water = path(230, 243, [641, 243], [641, 420], [230, 420])
    wash(
      water, sunset ? [0xfba269, 0x914e70, 0x384274, navy] : [0xa3eecc, 0x068f95, navy],
      460, 241, 0, 168)
    for i in 0..<80 {
      let x = CGFloat(i * 83 % 268 + 375)
      let y = CGFloat(i * 37 % 173 + 244)
      let length = CGFloat(i * 43 % 52 + 4)
      fill(path(x, y, [x + length, y - 2], [x + length * 0.4, y + 1]), ivory, 0.44)
    }
    if sunset { lighthouse() }
  }

  func lighthouse() {
    for i in 0..<25 {
      let y = CGFloat(i * 5 + 244)
      let x = 471 + 18 * sin(y)
      let w = CGFloat(30 - i)
      fill(path(x - w, y, [x + w, y - 1], [x + w / 3, y + 2]), brass, 0.84)
    }
    fill(path(562, 139, [339, 95], [357, 137]), ivory, 0.34)
    fill(path(532, 229, [550, 151], [578, 151], [595, 229]), navy)
    let tower = path(537, 224, [553, 152], [575, 152], [588, 224])
    wash(tower, [0xfff6bc, 0xf9a765, 0x85455e, 0x482f54], 548, 164, 31, 2)
    for y: CGFloat in [157, 188] {
      let d = (y - 152) / 5
      fill(path(553 - d, y, [575 + d, y], [578 + d, y + 15], [549 - d, y + 15]), 0xae2442, 0.94)
      fill(path(559, y + 18, [563, y + 18], [563, y + 26], [559, y + 26]), navy)
    }
    fill(path(540, 150, [588, 150], [579, 158], [549, 158]), navy)
    fill(
      path(544, 128, [564, 113], [584, 128], [578, 128], [578, 152], [550, 152], [550, 128]), navy)
    line(path(564, 115, [564, 103]), navy, 3)
    fill(path(554, 130, [574, 130], [574, 146], [554, 146]), brass)
    fill(disc(564, 138, 7), 0xffffe8)
    line(path(542, 150, [542, 142], [586, 142], [586, 150]), navy, 2)
    fill(
      path(
        471, 270, [505, 252], [521, 228], [549, 211], [577, 220], [595, 206],
        [612, 204], [640, 172], [640, 282]), navy)
    fill(
      path(
        483, 266, [507, 253], [523, 230], [549, 214], [532, 237], [536, 246],
        [548, 236], [532, 257]), 0xbc5960)
    for i in 0..<11 {
      let x = CGFloat(584 + 5 * i)
      let y = CGFloat(206 - i * 2 - i * 19 % 15)
      fill(path(x, y, [x + 8, y + 30], [x - 9, y + 30]), navy)
    }
    for (x, y, s): (CGFloat, CGFloat, CGFloat) in [(464, 83, 1), (499, 96, 0.64), (438, 103, 0.5)] {
      fill(
        path(
          x, y, [x - 10 * s, y - 12 * s, x - 23 * s, y - 6 * s],
          [x - 13 * s, y - 6 * s, x, y + 7 * s],
          [x + 4 * s, y - 3 * s, x + 21 * s, y - 15 * s],
          [x + 10 * s, y - 15 * s, x, y]), ivory)
    }
    // Dark, overlapping swells at the foot of the print.
    for i in 0..<3 {
      let y = CGFloat(340 + i * 25)
      let p = path(305, y, [462, y - 81, 474, y + 51, 648, y - 54], [648, 420], [305, 420])
      fill(p, [0x164565, 0x0a394d, navy][i])
      line(path(305, y, [462, y - 81, 474, y + 51, 648, y - 54]), brass, 2, 0.68)
    }
  }
}

extension CardPress {
  fileprivate func banner(_ title: String, width: CGFloat) {
    let ribbon = path(
      0, 26, [115, 16, width, 19], [width - 18, 49], [width - 10, 47],
      [width - 31, 72], [124, 69, 0, 81])
    fill(path(0, 39, [width + 6, 21], [width - 39, 78], [0, 87]), navy, 0.72)
    wash(ribbon, [0xbc1636, 0xf53c36, 0xc90f39], 0, 72, width, -48)
    fill(path(6, 78, [width - 23, 67], [width - 44, 74]), brass)
    fill(path(80, 25, [width + 14, 15], [width - 44, 21]), 0xff7960)
    c.saveGState()
    c.translateBy(x: 50, y: 50)
    c.rotate(by: -0.38)
    prints.draw(.crest, in: c)
    c.restoreGState()
    type(title, displayType, 39, 0x7e1025, 81, 51, width: width - 124, spacing: 0.7)
    type(title, displayType, 39, 0xfffbe9, 80, 48, width: width - 124, spacing: 0.7)
  }

  fileprivate func front() {
    let paper = path(0, 0, [416, 0], [336, 119], [357, 102], [304, 319], [0, 319])
    line(paper, navy, 16, 0.5)
    line(paper, brass, 8)
    wash(paper, [0xfff8de, 0xfffbee, 0xd2f2d7], 70, 14, 199, 285)
    c.saveGState()
    c.addPath(paper)
    c.clip()
    for i in 0..<38 {
      let d = CGFloat(i * 6)
      line(path(0, 157 + d, [155, -8 + d, 213, 398 - d, 410, 7 + d]), sea, 0.8, 0.105)
    }
    c.restoreGState()
    prints.draw(card.female ? .cardB : .cardA, in: c)
    banner(cartridgeText(0x085e_cfab), width: 342)
    type(card.name, displayType, 56, navy, 39, 111, width: 280)
    type("ID No.", labelType, 24, sea, 41, 154, spacing: 1.3)
    type(card.serial, "Menlo-Bold", 25, navy, 114, 154, spacing: 1.8)
    for i in 0..<card.stars {
      let x = 309 - 26 * CGFloat(i)
      let star = CGMutablePath()
      for n in 0..<10 {
        let a = CGFloat(n) * .pi / 5
        let r: CGFloat = n % 2 == 0 ? 13 : 6.3
        let p = CGPoint(x: x + r * sin(a), y: 154 - r * cos(a))
        if n == 0 { star.move(to: p) } else { star.addLine(to: p) }
      }
      star.closeSubpath()
      line(star, 0x98501a, 3)
      wash(star, [0xffffad, 0xffb31b, 0xff7519], x, 144, 0, 20)
    }
    let rows = card.dex == nil ? [0, 2] : [0, 1, 2]
    for (i, row) in rows.enumerated() {
      let step: CGFloat = 132 / CGFloat(rows.count)
      let y = 173 + step * (CGFloat(i) + 0.5)
      line(path(40, y - step / 2, [303, y - step / 2]), sea, 1.2, 0.34)
      symbol(row, 54, y, sea)
      type(["Money", "Pokédex", "Time"][row], labelType, 28, 0x204456, 80, y)
      switch row {
      case 0:
        let w = type(card.money, numberType, 32, navy, 300, y, width: 103, align: 1)
        let x = 278 - w
        // The double stroke of the game's currency sign.
        line(
          path(
            x, y + 10, [x, y - 10], [x + 7, y - 10],
            [x + 15, y - 10, x + 15, y + 2, x + 7, y + 2], [x, y + 2]), navy, 3.7)
        for bar in [y - 5.5, y - 2] { line(path(x - 4, bar, [x + 17, bar]), navy, 1.9) }
      case 1: type(card.dex ?? "", numberType, 32, navy, 300, y, align: 1)
      default:
        let parts = card.time.split(separator: ":")
        type(String(parts[0]), numberType, 32, navy, 248, y, align: 1)
        type(String(parts[1]), numberType, 32, navy, 300, y, align: 1)
      }
    }
    badgeRail()
  }

  // Separate from the printed face so the live clock doesn't re-ink the artwork.
  fileprivate static func colonY(_ card: CardPrint) -> CGFloat { card.dex == nil ? 272 : 283 }

  fileprivate func reverse() {
    let plate = path(0, 0, [439, 0], [398, 176], [417, 160], [369, 420], [0, 420])
    line(plate, navy, 17, 0.52)
    line(plate, brass, 7)
    wash(plate, [0x086260, 0x103246, navy], 0, 14, 329, 380)
    c.saveGState()
    c.addPath(plate)
    c.clip()
    for i in 0..<26 {
      let d = CGFloat(i * 5)
      line(path(-4, 282 + d, [161, 501 - d, 279, 120 + d, 423, 246 + d]), alloy, 0.9, 0.105)
    }
    c.restoreGState()
    banner(card.name + cartridgeText(0x085e_cfa8), width: 421)
    let categories = CardPrint.categories
    for i in card.records.indices {
      let y = CGFloat(111 + i * 50)
      let end = 383 - CGFloat(i * 6)
      let record = card.records[i]
      line(path(39, y + 25, [end, y + 25]), ivory, 1.3, 0.27)
      symbol(i + 3, 54, y, record == nil ? 0x86b9b1 : brass)
      var room = end - 108
      if let record {
        room -= type(record, numberType, 26, brass, end, y, width: 146, align: 1)
      } else {
        line(path(end - 19, y, [end - 3, y]), 0x87afaf, 3)
        room -= 19
      }
      type(
        categories[i], labelType, 26, record == nil ? 0xd4e6df : ivory,
        82, y, width: room)
    }
    type("HOENN", displayType, 43, ivory, 511, 355, align: 0.5, spacing: 3)
    type("ID  " + card.serial, "Menlo-Bold", 19, brass, 511, 386, align: 0.5, spacing: 2)
  }

  fileprivate func symbol(_ index: Int, _ x: CGFloat, _ y: CGFloat, _ ink: Int) {
    c.saveGState()
    c.translateBy(x: x, y: y)
    func pen(_ p: CGPath) { line(p, ink, 2.8) }
    switch index {
    case 0:
      pen(roundedBox(CGRect(x: -13, y: -8, width: 26, height: 19), 3))
      pen(path(-12, -6, [-11, -11], [6, -14], [8, -9]))
      pen(path(13, -3, [4, -3], [1, 1], [4, 5], [13, 5]))
    case 1:
      pen(roundedBox(CGRect(x: -11, y: -13, width: 22, height: 26), 3))
      pen(disc(0, -4, 4.5))
      pen(path(-5, 7, [4, 7]))
    case 2:
      pen(disc(0, 0, 12))
      pen(path(0, -7, [0, 0], [6, 3]))
    case 3:
      pen(path(-8, -12, [8, -12], [7, -1, 5, 5, 0, 5], [-5, 5, -7, -1, -8, -12]))
      pen(path(-9, -9, [-15, -9], [-13, 0, -6, 0]))
      pen(path(9, -9, [15, -9], [13, 0, 6, 0]))
      pen(path(0, 5, [0, 12]))
      pen(path(-6, 12, [6, 12]))
    case 4:
      for _ in 0..<2 {
        pen(path(-10, 11, [9, -8], [10, -12], [5, -11], [-10, 4]))
        pen(path(-12, 2, [-3, 11]))
        c.scaleBy(x: -1, y: 1)
      }
    case 5:
      for _ in 0..<2 {
        pen(path(-12, -4, [11, -4], [4, -11]))
        c.rotate(by: .pi)
      }
    case 6:
      pen(path(0, -13, [12, -6], [12, 7], [0, 14], [-12, 7], [-12, -6], [0, -13]))
      pen(path(-11, -6, [0, 1], [11, -6]))
      pen(path(0, 1, [0, 12]))
    case 7:
      pen(disc(0, -4, 8))
      pen(path(-5, 3, [-10, 13], [0, 9], [10, 13], [5, 3]))
      fill(disc(0, -4, 3), ink)
    default:
      pen(disc(0, 0, 13))
      fill(path(0, -10, [7, 0], [0, 10], [-7, 0]), ink)
    }
    c.restoreGState()
  }
}

extension CardPress {
  fileprivate static func socket(_ i: Int) -> CGPoint {
    CGPoint(x: 145 + 63.5 * CGFloat(i), y: 359)
  }

  fileprivate func badgeRail() {
    let rail = path(0, 309, [640, 309], [640, 416], [0, 416])
    wash(rail, [0x124754, 0x123548, navy], 135, 283, 160, 165)
    line(path(0, 310, [640, 310]), brass, 4)
    line(path(0, 316, [640, 316]), alloy, 1)
    line(path(0, 400, [640, 400]), alloy, 1, 0.52)
    type("BADGES", displayType, 24, ivory, 65, 344, align: 0.5, spacing: 0.6)
    type("\(card.badges.nonzeroBitCount) / 8", numberType, 25, brass, 65, 375, align: 0.5)
    for i in 0..<8 {
      let center = Self.socket(i)
      let earned = card.badges & (1 << i) != 0
      c.saveGState()
      c.translateBy(x: center.x, y: center.y)
      let rim = disc(0, 0, 28)
      fill(disc(0, 2, 29), navy, 0.68)
      if earned {
        wash(rim, [ivory, brass, 0x8f541b, 0xfeb236, ivory], -15, -22, 26, 44)
      } else {
        wash(rim, [0x061826, 0x407278, 0x82b4ab], 0, -27, 0, 55)
      }
      wash(disc(0, 0, 25.8), [0x041020, 0x113647], 0, -24, 0, 41)
      if earned {
        line(disc(0, 0, 23), brass, 1, 0.52)
        prints.draw(PrintedArt.Plate.badges[i], in: c)
      } else {
        for k in 0..<12 {
          c.rotate(by: .pi / 6)
          line(path(0, 21, [0, k % 3 == 0 ? 17 : 20]), 0x6ba4a7, 1.4, 0.62)
        }
        type(String(i + 1), displayType, 24, 0x82aaa9, 0, 0, align: 0.5)
      }
      c.restoreGState()
    }
  }
}

// No wall clock or queued flip animation. A suspended, restored or skipped
// frame can be drawn directly. The game holds its edge while rewriting BGs.
private struct CardMotion {
  let pitch, yaw, lift, zoom, edge, glint, shimmer, spark, edgeLight: CGFloat

  init(_ state: TrainerCardState, reduced: Bool) {
    let t = CGFloat(state.frame % 360) / 360
    let wave = sin(t * 2 * .pi)
    let h = reduced ? 0 : CGFloat(state.fold) / 77
    let turn = h * h * (3 - 2 * h)
    let dim = 1 - CGFloat(state.light) / 31
    let entry = reduced ? 0 : dim * dim
    pitch = (state.back ? -1 : 1) * turn * .pi / 2 - entry * 0.21
    yaw = (reduced ? 0 : 0.036 * wave * (1 - turn)) - 0.08 * entry
    lift = (state.closing ? 24 : 32) * entry - 13 * turn
    zoom = 1 - 0.12 * turn - 0.08 * entry
    edge = max(0, (turn - 0.86) / 0.14)
    // Light travels across the bevel during the game's edge-on pause.
    edgeLight = CGFloat(state.frame % 16) / 16
    let sweep = state.back ? 1 - h : h
    glint = -280 + 1210 * (state.turning ? sweep : min(1, t * 2.4))
    shimmer = reduced ? 0 : (state.turning ? 0.38 * sin(.pi * h) : 0.13)
    spark = reduced ? 0 : pow(max(0, cos(4 * .pi * t)), 28)
  }
}

private struct CardLayout {
  let plate, flip, close: CGRect
  var scale: CGFloat { plate.width / CardPress.size.width }

  init(_ space: CGRect) {
    let room = space.insetBy(dx: 9, dy: 4)
    let size = CardPress.size
    let scale = max(0, min(1, room.width / size.width, (room.height - 48) / size.height))
    let w = size.width * scale
    let h = size.height * scale
    let y = room.midY - h / 2 - 24
    plate = CGRect(x: room.midX - w / 2, y: y, width: w, height: h)
    let button = min(126, room.width * 0.46)
    let gap = min(13, room.width * 0.03)
    flip = CGRect(x: room.midX - gap - button, y: y + h + 4, width: button, height: 44)
    close = CGRect(x: room.midX + gap, y: y + h + 4, width: button, height: 44)
  }
}

#if canImport(UIKit)
  private final class TrainerCardFace: UIView {
    private lazy var prints = PrintedArt(root: content)
    var imprint: CardPrint?
    var back = false

    override func draw(_ rect: CGRect) {
      guard let imprint, let c = UIGraphicsGetCurrentContext() else { return }
      CardPress(c: c, card: imprint, prints: prints).printFace(back: back)
    }
  }

  final class TrainerCardHUD: UIView {
    private let seaLight = CAGradientLayer(), edge = CAGradientLayer(), foil = CAGradientLayer()
    private let edgeLight = CAGradientLayer()
    private let mount = UIControl(), face = TrainerCardFace()
    private let flip = UIButton(type: .custom), close = UIButton(type: .custom)
    private let blink = CAShapeLayer(), spark = CAShapeLayer()
    private let feedback = UIImpactFeedbackGenerator(style: .soft)
    private weak var model: TrainerCard?
    private var space = CGRect.zero

    override init(frame: CGRect) {
      super.init(frame: frame)
      clipsToBounds = true
      backgroundColor = .black
      isHidden = true
      seaLight.type = .radial
      seaLight.startPoint = CGPoint(x: 0.52, y: 0.42)
      seaLight.endPoint = CGPoint(x: 1.18, y: 1.09)
      seaLight.colors = [color(0x14625d), color(0x0b2a3a), color(0x070e19)]
      layer.addSublayer(seaLight)
      edge.colors = [color(ivory), color(0xb47635), color(brass), color(ivory)]
      edge.cornerRadius = 2.5
      edge.masksToBounds = true
      edgeLight.colors = [color(ivory, 0), color(0xffffff), color(ivory, 0)]
      edgeLight.startPoint = CGPoint(x: 0, y: 0.5)
      edgeLight.endPoint = CGPoint(x: 1, y: 0.5)
      edge.addSublayer(edgeLight)
      layer.addSublayer(edge)
      addSubview(mount)
      mount.bounds = CardPress.bounds
      mount.layer.shadowPath = roundedBox(CardPress.bounds, 31)
      mount.layer.shadowOpacity = 0.52
      mount.layer.shadowOffset = CGSize(width: 0, height: 11)
      mount.layer.shadowRadius = 17
      mount.accessibilityIdentifier = "Trainer card face"
      mount.isAccessibilityElement = true
      mount.accessibilityTraits = .button
      mount.accessibilityHint = "Turns the card over."
      mount.addAction(UIAction { [weak self] _ in self?.select(true) }, for: .touchUpInside)
      face.isUserInteractionEnabled = false
      face.frame = CardPress.bounds
      face.isOpaque = false
      face.clipsToBounds = true
      face.layer.cornerRadius = 31
      mount.addSubview(face)
      blink.fillColor = color(navy)
      let dots = CGMutablePath()
      for y: CGFloat in [-5, 5] { dots.addPath(disc(0, y, 2.8)) }
      blink.path = dots
      blink.bounds = CGRect(x: -4, y: -9, width: 8, height: 18)
      face.layer.addSublayer(blink)
      foil.bounds = CGRect(x: 0, y: 0, width: 245, height: 770)
      foil.startPoint = CGPoint(x: 0, y: 0.5)
      foil.endPoint = CGPoint(x: 1, y: 0.5)
      foil.colors = [
        color(0xffffff, 0), color(0x9affdc), color(ivory), color(0xffffff, 0),
        color(0xc2dfff), color(0xffffff, 0),
      ]
      foil.locations = [0, 0.39, 0.53, 0.55, 0.62, 1]
      foil.setAffineTransform(CGAffineTransform(rotationAngle: 0.39))
      face.layer.addSublayer(foil)
      spark.path = path(
        0, -18, [2, -2], [14, 0], [2, 2], [0, 18], [-2, 2],
        [-14, 0], [-2, -2])
      spark.bounds = CGRect(x: -14, y: -18, width: 28, height: 36)
      spark.fillColor = color(0xfffee6)
      spark.shadowOpacity = 0.95
      spark.shadowColor = color(brass)
      spark.shadowRadius = 5
      spark.shadowOffset = .zero
      face.layer.addSublayer(spark)
      for button in [flip, close] {
        let turns = button === flip
        button.setTitle(turns ? "  FLIP" : "  CLOSE", for: .normal)
        button.accessibilityIdentifier = turns ? "Flip trainer card" : "Close trainer card"
        button.titleLabel?.font = UIFont(name: displayType, size: 20) ?? .boldSystemFont(ofSize: 18)
        button.setTitleColor(UIColor(cgColor: color(ivory)), for: .normal)
        button.addAction(UIAction { [weak self] _ in self?.select(turns) }, for: .touchUpInside)
        addSubview(button)
      }
    }

    required init?(coder: NSCoder) { fatalError() }

    private func select(_ turns: Bool) {
      guard model?.page?.ready == true else { return }
      feedback.impactOccurred(intensity: 0.5)
      model?.select(flip: turns)
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
      guard model?.page?.ready == true else { return false }
      return flip.frame.contains(point) || close.frame.contains(point)
        || mount.bounds.contains(mount.convert(point, from: self))
    }

    private func buttons(back: Bool) {
      for button in [flip, close] {
        let isA = (button === flip) != back
        let key = isA ? "A" : "B"
        button.accessibilityLabel = (button === flip ? "Flip" : "Close") + " trainer card, " + key
        button.tintColor = UIColor(cgColor: color(isA ? 0x9bf5c6 : brass))
        button.setImage(
          UIImage(
            systemName: key.lowercased() + ".circle.fill",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 22, weight: .bold)),
          for: .normal)
      }
    }

    func arrange(_ layout: Layout, available: CGRect) {
      frame = layout.mode == .field ? available : layout.screen
      space = available.offsetBy(dx: -frame.minX, dy: -frame.minY)
      if layout.mode == .field {
        // On smaller landscape phones the B button can extend a little
        // beyond the original video gutter. Leave its whole circle free.
        let thumb = min(155, layout.screen.width * 0.235)
        space = space.insetBy(dx: max(0, thumb - (frame.minX - layout.screen.minX)), dy: 0)
      }
      setNeedsLayout()
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      let layout = CardLayout(space)
      seaLight.frame = bounds
      flip.frame = layout.flip
      close.frame = layout.close
      guard let state = model?.page else { return }
      pose(state, layout)
    }

    private func pose(_ state: TrainerCardState, _ layout: CardLayout) {
      let motion = CardMotion(state, reduced: UIAccessibility.isReduceMotionEnabled)
      let fit = layout.scale
      let center = CGPoint(x: layout.plate.midX, y: layout.plate.midY + fit * motion.lift)
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      defer { CATransaction.commit() }
      mount.center = center
      let scale = fit * motion.zoom
      var transform = CATransform3DMakeScale(scale, scale, scale)
      let distance: CGFloat = 1640
      transform.m34 = -1 / distance
      transform = CATransform3DRotate(transform, motion.pitch, 1, 0, 0)
      transform = CATransform3DRotate(transform, motion.yaw, 0, 1, 0)
      // Keep the perspective, but don't tilt either half behind the backdrop.
      transform.m13 = 0
      transform.m23 = 0
      mount.layer.transform = transform
      let rim = layout.plate.width * motion.zoom / (1 - CardPress.size.height / (2 * distance))
      edge.bounds = CGRect(x: 0, y: 0, width: rim, height: 7 * scale)
      edge.position = center
      edge.opacity = Float(motion.edge)
      edgeLight.frame = CGRect(
        x: rim * (motion.edgeLight * 1.4 - 0.4), y: 0,
        width: rim * 0.4, height: edge.bounds.height)
      blink.isHidden = !state.colon || state.back
      foil.position = CGPoint(x: motion.glint, y: 208)
      foil.opacity = Float(motion.shimmer)
      spark.opacity = Float(motion.spark)
      spark.setAffineTransform(CGAffineTransform(scaleX: motion.spark, y: motion.spark))
      // Keep the printed face legible while the cartridge restores Start.
      let light = 0.62 + 0.38 * CGFloat(state.light) / 31
      mount.alpha = motion.edge == 1 ? 0 : light
      seaLight.opacity = Float(light)
      flip.alpha = state.ready ? 1 : light * 0.48
      close.alpha = flip.alpha
      for button in [flip, close, mount] {
        button.isUserInteractionEnabled = state.ready
        button.accessibilityTraits = state.ready ? [.button] : [.button, .notEnabled]
      }
    }

    func update(_ model: TrainerCard?) {
      self.model = model
      guard let model, let state = model.page else {
        isHidden = true
        face.imprint = nil
        return
      }
      let card = CardPrint(state, model.name)
      if card != face.imprint || state.back != face.back {
        face.imprint = card
        face.back = state.back
        face.setNeedsDisplay()
        buttons(back: state.back)
        mount.accessibilityLabel = state.back ? "Trainer card back" : "Trainer card front"
        mount.accessibilityValue = card.description(back: state.back)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        blink.position = CGPoint(x: 256, y: CardPress.colonY(card))
        if state.back {
          spark.position = CGPoint(x: 564, y: 138)
        } else if state.badges != 0 {
          let socket = CardPress.socket(7 - state.badges.leadingZeroBitCount)
          spark.position = CGPoint(x: socket.x - 13, y: socket.y - 15)
        } else {
          spark.position = CGPoint(x: 390, y: 208)
        }
        CATransaction.commit()
      }
      isHidden = false
      pose(state, CardLayout(space))
    }
  }
#endif
