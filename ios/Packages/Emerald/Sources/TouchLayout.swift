import UIKit

extension Layout {
  // The field spans the full display. Panels stop above the home indicator.
  init(world bounds: CGRect, safe: UIEdgeInsets, division: CGRect?) {
    let plain = Layout(bounds, division: division, classic: false)
    mode = plain.mode
    if plain.mode == .portrait {
      screen = CGRect(x: 0, y: 0, width: bounds.width, height: bounds.height - safe.bottom)
      deck = bounds
    } else {
      screen = plain.screen
      deck = plain.deck
    }
  }
}

struct TouchLayout {
  let thumb: CGRect     // stable Move target for accessibility and rehearsals
  let action, menu, item, library, original: CGPoint
  /// Keep panel buttons out of the two navigation targets, even when the
  /// camera cutout makes the left and right landscape insets asymmetric.
  func clear(_ space: CGRect) -> CGRect {
    var top = space.minY
    for center in [library, original] {
      let target = CGRect(x: center.x - 24, y: center.y - 22, width: 48, height: 44)
      if space.intersects(target) { top = max(top, target.maxY + 3) }
    }
    return CGRect(x: space.minX, y: top, width: space.width, height: max(0, space.maxY - top))
  }
  static let small = CGSize(width: 46, height: 42), quiet = CGSize(width: 40, height: 31)

  init(_ bounds: CGRect, safe: UIEdgeInsets, layout: Layout) {
    let split = layout.mode == .book || layout.mode == .table
    let left = max(14, safe.left + 4), right = bounds.width - max(14, safe.right + 4)
    let low = bounds.height - max(16, safe.bottom + 6)
    // Upright, the corners beside the camera housing are free.
    let high = layout.mode == .portrait && safe.top > 40 ? safe.top - 12 : max(12, safe.top + 6) + 16
    switch layout.mode {
    case .portrait:
      thumb = CGRect(x: 0, y: bounds.height * 0.5, width: bounds.width * 0.62, height: bounds.height * 0.5)
    case .field:
      thumb = CGRect(x: 0, y: bounds.height * 0.24, width: bounds.width * 0.44, height: bounds.height * 0.76)
    case .book:
      thumb = CGRect(x: 0, y: bounds.height * 0.4, width: layout.screen.width, height: bounds.height * 0.6)
    case .table:
      thumb = CGRect(x: 0, y: layout.deck.minY, width: bounds.width * 0.55, height: layout.deck.height)
    }
    menu = CGPoint(x: right - 23, y: low - 21)
    item = CGPoint(x: right - 23 - 58, y: low - 21)
    action = CGPoint(x: right, y: low - 21 - (split || layout.mode == .portrait ? 74 : 66))
    // Symmetric landscape margins leave both corner strips available. A
    // one-sided inset can reserve a camera in the corner itself on Duo.
    let gutters = layout.mode == .field && safe.left == safe.right && safe.left >= 48
    original = CGPoint(x: gutters ? bounds.width - safe.right / 2 : right - 26, y: high)
    library = CGPoint(x: gutters ? safe.left / 2 : left + 26, y: high)
  }
}
