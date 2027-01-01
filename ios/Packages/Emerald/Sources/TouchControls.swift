import UIKit
import simd

/// The stick exists only under a thumb. Its open brush ring turns so that the
/// loaded end leads the way, and a full push loads the ring with red.
final class TouchStick: UIView {
  static let reach: CGFloat = 46
  private let wash = CAShapeLayer(), ring = CAShapeLayer(), knob = CAShapeLayer()
  private var angle: CGFloat = .pi / 2

  override init(frame: CGRect) {
    super.init(frame: CGRect(x: 0, y: 0, width: 150, height: 150))
    isUserInteractionEnabled = false
    isHidden = true
    let mid = CGPoint(x: 75, y: 75)
    for shape in [wash, ring, knob] {
      shape.position = mid
      layer.addSublayer(shape)
    }
    wash.path = CGPath(ellipseIn: CGRect(x: -58, y: -58, width: 116, height: 116), transform: nil)
    ring.path = TouchInk.ring(57, weight: 13)
    let dab = TouchInk.grip()
    knob.path = dab
    knob.fillColor = TouchInk.chalk.cgColor
    knob.shadowColor = UIColor.black.cgColor
    knob.shadowOpacity = 0.34
    knob.shadowRadius = 4
    knob.shadowOffset = CGSize(width: 0, height: 3)
    knob.shadowPath = dab
    dye(false)
  }
  required init?(coder: NSCoder) { fatalError() }

  private func dye(_ sprint: Bool) {
    let strong = UIAccessibility.isDarkerSystemColorsEnabled
    wash.fillColor = TouchInk.ink.withAlphaComponent(strong ? 0.6 : 0.24).cgColor
    // Ink like the menu rows, and their red when running.
    ring.fillColor = (sprint ? TouchInk.crimson : TouchInk.ink.withAlphaComponent(0.9)).cgColor
  }
  func show(at point: CGPoint) {
    layer.removeAllAnimations()
    center = point
    isHidden = false
    alpha = 1
    move(.zero, sprint: false)
    guard !UIAccessibility.isReduceMotionEnabled else { return }
    let bloom = CABasicAnimation(keyPath: "transform.scale")
    bloom.fromValue = 0.82
    bloom.toValue = 1
    bloom.duration = 0.12
    bloom.timingFunction = CAMediaTimingFunction(name: .easeOut)
    layer.add(bloom, forKey: "bloom")
  }
  func hide() {
    guard !isHidden else { return }
    UIView.animate(withDuration: 0.13, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
      self.alpha = 0
    } completion: { done in
      if done && self.alpha == 0 { self.isHidden = true }
    }
  }
  func move(_ offset: CGVector, sprint: Bool) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    knob.position = CGPoint(x: 75 + offset.dx, y: 75 + offset.dy)
    if hypot(offset.dx, offset.dy) > 8 { angle = atan2(offset.dy, offset.dx) }
    ring.transform = CATransform3DMakeRotation(angle, 0, 0, 1)
    dye(sprint)
    CATransaction.commit()
  }
}

/// Takes a tap anywhere for "go on", but leaves every button of the views
/// it lies over to them.
final class TouchOnward: UIControl {
  var over = [UIView]()
  override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
    guard super.point(inside: point, with: event) else { return false }
    return !over.contains { !$0.isHidden && $0.hitTest(convert(point, to: $0), with: event) is UIControl }
  }
}

/// Everything a thumb needs while Emerald is a place instead of a screen.
final class TouchControls: UIView {
  let pilot = TouchPilot()
  let pad = UIView()  // The stick's home, for assistive technology and tests
  private let stick = TouchStick()
  private let deed = TouchTag()
  private let menu = TouchMark(.menu, id: "Menu", label: "Menu")
  private let item = TouchMark(.menu, id: "Registered item", label: "Registered item")
  private let shelf = TouchMark(.cartridge, id: "Library", label: "Game library", quiet: true)
  private let original = TouchMark(.word("GBA"), id: "GBA", label: "Original screen", quiet: true)
  var library: (() -> Void)?
  var flip: (() -> Void)?
  /// A tap which belongs to the open dialogue or menu, not to the world.
  var advance: ((Bool) -> Void)?
  /// World to clip for this view's bounds, from the frame on screen.
  var camera: (() -> simd_float4x4)?

  enum Service { case field, panel }
  /// Panels keep the Library and Classic buttons, and own the rest of the screen.
  var serves = Service.field {
    didSet {
      guard oldValue != serves else { return }
      drop()
      let panel = serves == .panel
      pad.isHidden = panel
      if panel {
        shown = nil
        for view in [deed, menu, item] as [UIView] {
          view.isHidden = true
          view.alpha = 0
        }
      }
    }
  }
  override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
    let hit = super.hitTest(point, with: event)
    return serves == .panel && hit === self ? nil : hit
  }
  private var layout: TouchLayout?
  private var field: TouchField?
  private var stage = TouchPilot.Stage.waiting
  private var offered: TouchTarget?
  private var shown: TouchTarget?
  private var seen = 0, missed = 0
  private var registered = -1
  private var quiet = 0

  private struct Thumb {
    let id: Int
    var origin: CGPoint
    let start: CGPoint
    let time: TimeInterval
    var canTap: Bool
    var sprint = false
    var last = CGPoint.zero
  }
  private var thumb: Thumb?
  private var taps = [Int: CGPoint]()
  private var advancing: Int?
  private var heading: Int32 = 0

  private let turn = UISelectionFeedbackGenerator()
  private let press = UIImpactFeedbackGenerator(style: .rigid)
  private let release = UIImpactFeedbackGenerator(style: .soft)
  private let hint = UIImpactFeedbackGenerator(style: .soft)

  override init(frame: CGRect) {
    super.init(frame: frame)
    isMultipleTouchEnabled = true
    isHidden = true
    pad.isUserInteractionEnabled = false
    pad.isAccessibilityElement = true
    pad.accessibilityIdentifier = "Move"
    pad.accessibilityLabel = "Move"
    pad.accessibilityHint = "Drag to walk. Push further to run."
    pad.accessibilityTraits = .allowsDirectInteraction
    addSubview(pad)
    for view in [stick, deed, item, menu, shelf, original] { addSubview(view) }
    deed.accessibilityIdentifier = "Action"
    deed.isHidden = true
    deed.changed = { [weak self] in self?.act($0) }
    for mark in [menu, item, shelf, original] {
      mark.changed = { [weak self] in self?.feel($0) }
    }
    menu.addAction(UIAction { [weak self] _ in self?.pilot.tap(8) }, for: .primaryActionTriggered)
    item.addAction(UIAction { [weak self] _ in self?.pilot.tap(4) }, for: .primaryActionTriggered)
    shelf.addAction(UIAction { [weak self] _ in self?.library?() }, for: .primaryActionTriggered)
    original.addAction(UIAction { [weak self] _ in self?.flip?() }, for: .primaryActionTriggered)
    pad.accessibilityCustomActions = zip([2, 1, 3, 4], ["north", "south", "west", "east"]).map { face, name in
      UIAccessibilityCustomAction(name: "Step \(name)") { [weak self] _ in
        guard let self, let field, stage == .walking else { return false }
        pilot.step(face, at: field)
        return true
      }
    } + [UIAccessibilityCustomAction(name: "Check ahead") { [weak self] _ in self?.check() ?? false }]
  }
  required init?(coder: NSCoder) { fatalError() }

  // MARK: Frame by frame

  func arrange(_ next: TouchLayout) {
    layout = next
    pad.frame = next.thumb
    menu.center = next.menu
    item.center = next.item
    shelf.center = next.library
    original.center = next.original
    place()
  }
  private func place() {
    guard let layout else { return }
    deed.center = CGPoint(x: layout.action.x - deed.bounds.width / 2, y: layout.action.y)
    // Never over the person or thing it is about. Step above it instead.
    guard let shown, shown.object != -1, let m = camera?(),
      let foot = project(Float(shown.x), 0, Float(shown.z), m),
      let head = project(Float(shown.x), 1.5, Float(shown.z), m)
    else { return }
    let half = max(18, (foot.y - head.y) * 0.4)
    let body = CGRect(x: foot.x - half, y: head.y, width: 2 * half, height: foot.y - head.y + 8)
    if deed.frame.insetBy(dx: -8, dy: -8).intersects(body) {
      deed.center.y = max(layout.original.y + 60, body.minY - 12 - deed.bounds.height / 2)
    }
  }

  /// Let go of everything at once, for a change of presentation or a pause.
  func drop() {
    thumb = nil
    taps.removeAll()
    if advancing != nil { advance?(false) }
    advancing = nil
    stick.hide()
    deed.lift()
    heading = 0
    pilot.reset()
  }

  func update(_ field: TouchField?, stage next: TouchPilot.Stage) {
    self.field = field
    let free = next == .walking && field != nil
    if next != stage {
      stage = next
      quiet = 0
      if !next.acceptsStick {
        drop()
      } else if next == .transition {
        // Keep the finger, never a queued interaction with the previous map.
        thumb?.canTap = false
        taps.removeAll()
        pilot.reset()
      } else if var t = thumb {
        steer(&t, to: t.last)
        thumb = t
      }
    }
    quiet += 1
    // A door or a step between maps locks the field for a moment. Do not blink.
    let present = free || ((next == .waiting || next == .transition) && quiet < 14 && !menu.isHidden)
    fade(menu, present)
    if let id = field.map({ Int($0.registered) }), id != registered { register(id) }
    fade(item, present && registered > 0)
    offer(free ? field : nil)
    if free, pad.accessibilityValue == nil { pad.accessibilityValue = "" }
  }

  private func fade(_ view: UIView, _ on: Bool) {
    guard view.isHidden == on || (on && view.alpha == 0) else { return }
    if on {
      view.isHidden = false
      UIView.animate(withDuration: 0.16, delay: 0, options: .allowUserInteraction) { view.alpha = 1 }
    } else {
      view.isHidden = true
      view.alpha = 0
    }
  }

  private func register(_ id: Int) {
    registered = id
    var name = [CChar](repeating: 0, count: 48), detail = [CChar](repeating: 0, count: 256)
    var pixels = [UInt32](repeating: 0, count: 576)
    guard id > 0, marketProductRead(Int32(id), &name, &detail, &pixels) else {
      if id > 0 { registered = 0 }
      return
    }
    let data = pixels.withUnsafeBytes { Data($0) }
    guard let provider = CGDataProvider(data: data as CFData),
      let image = CGImage(
        width: 24, height: 24, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 96,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
        provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    else { return }
    item.glyph = .pixels(image)
    item.accessibilityLabel = String(cString: name).capitalized
  }

  static func title(_ kind: TouchKind) -> String {
    switch kind {
    case TouchTalk: return "Talk"
    case TouchRead: return "Read"
    case TouchPickUp: return "Pick up"
    case TouchOpen: return "Open"
    case TouchPC: return "PC"
    case TouchWatch: return "Watch"
    case TouchPlay: return "Play"
    case TouchPlant: return "Plant"
    case TouchWater: return "Water"
    case TouchPickBerry: return "Pick"
    case TouchCut: return "Cut"
    case TouchSmash: return "Rock Smash"
    case TouchStrength: return "Strength"
    case TouchSurf: return "Surf"
    case TouchClimb: return "Waterfall"
    case TouchDive: return "Dive"
    case TouchSurface: return "Surface"
    default: return "Check"
    }
  }

  // The button follows the way the traveller looks on screen, with the other
  // component of a diagonal as second choice.
  private func pick(_ field: TouchField) -> TouchTarget? {
    let around = [field.around.0, field.around.1, field.around.2, field.around.3]
    func ready(_ face: Int) -> TouchTarget? {
      guard (1...4).contains(face) else { return nil }
      let t = around[face - 1]
      return t.kind == TouchNothing || t.kind == TouchEnter ? nil : t
    }
    let face = looking?() ?? Int(field.face)
    if let t = ready(face) { return t }
    let v = pilot.push
    if thumb != nil, abs(v.x) > 0.3, abs(v.y) > 0.3,
      let t = ready(face > 2 ? (v.y > 0 ? 1 : 2) : (v.x > 0 ? 4 : 3))
    { return t }
    if field.here.kind != TouchNothing { return field.here }
    return field.acro ? TouchTarget(kind: TouchNothing, key: 2, face: 0, x: 0, z: 0, object: -1) : nil
  }
  /// The facing in the picture, which leads the cartridge by a few frames.
  var looking: (() -> Int)?

  private func offer(_ field: TouchField?) {
    let next = field.flatMap(pick)
    if let next {
      let same = offered.map { $0.kind == next.kind && $0.x == next.x && $0.z == next.z && $0.object == next.object } ?? false
      seen = same || shown?.kind == next.kind ? seen + 1 : 1
      offered = next
      missed = 0
    } else {
      offered = nil
      seen = 0
      missed += 1
    }
    if let offered, seen > 4 || shown != nil {
      let fresh = shown == nil || shown!.kind != offered.kind || shown!.object == -1 && offered.object != -1
      shown = offered
      guard fresh else { return }
      deed.write(offered.object == -1 ? "Hop" : Self.title(offered.kind))
      place()
      deed.isHidden = false
      deed.alpha = 1
      deed.layer.removeAllAnimations()
      deed.paint()
      hint.impactOccurred(intensity: 0.32)
      press.prepare()
    } else if shown != nil, field == nil || missed > 5 {
      shown = nil
      deed.lift()
      UIView.animate(withDuration: 0.11, delay: 0, options: .beginFromCurrentState) {
        self.deed.alpha = 0
      } completion: { _ in
        if self.shown == nil { self.deed.isHidden = true }
      }
    }
  }

  // MARK: Acting

  private func feel(_ down: Bool) {
    down ? press.impactOccurred(intensity: 0.6) : release.impactOccurred(intensity: 0.35)
  }
  private func act(_ down: Bool) {
    feel(down)
    guard let shown, let field else {
      pilot.hop = false
      return
    }
    if shown.object == -1 { pilot.hop = down }
    else if down { pilot.perform(shown, at: field) }
  }
  @discardableResult private func check() -> Bool {
    guard let field, stage == .walking else { return false }
    let face = looking?() ?? Int(field.face)
    pilot.perform(
      shown.flatMap { $0.object == -1 ? nil : $0 }
        ?? TouchTarget(kind: TouchNothing, key: 1, face: Int32(face), x: field.x, z: field.z, object: 0),
      at: field)
    return true
  }

  /// Screen point of a place in the world.
  private func project(_ x: Float, _ y: Float, _ z: Float, _ m: simd_float4x4) -> CGPoint? {
    let q = m * SIMD4<Float>(x, y, z, 1)
    guard q.w > 0.01 else { return nil }
    return CGPoint(
      x: CGFloat(0.5 + 0.5 * q.x / q.w) * bounds.width, y: CGFloat(0.5 - 0.5 * q.y / q.w) * bounds.height)
  }
  private func distance(_ p: CGPoint, _ x: Int32, _ z: Int32, height: Float, _ m: simd_float4x4) -> CGFloat? {
    guard let a = project(Float(x), 0, Float(z), m), let b = project(Float(x), height, Float(z), m) else { return nil }
    let d = CGVector(dx: b.x - a.x, dy: b.y - a.y)
    let t = max(0, min(1, ((p.x - a.x) * d.dx + (p.y - a.y) * d.dy) / max(1, d.dx * d.dx + d.dy * d.dy)))
    return hypot(p.x - a.x - d.dx * t, p.y - a.y - d.dy * t)
  }
  private func target(at p: CGPoint) -> TouchTarget? {
    guard let field, stage == .walking, let m = camera?(),
      let foot = project(Float(field.x), 0, Float(field.z), m),
      let side = project(Float(field.x) + 1, 0, Float(field.z), m)
    else { return nil }
    let tile = hypot(side.x - foot.x, side.y - foot.y)
    let reach = max(30, tile * 0.62)
    let around = [field.around.0, field.around.1, field.around.2, field.around.3]
    var best: (CGFloat, TouchTarget)?
    for t in around where t.kind != TouchNothing {
      let height: Float = t.kind == TouchEnter ? 1.7 : t.object > 0 ? 1.35 : 0.8
      if let d = distance(p, t.x, t.z, height: height, m), d < reach, d < best?.0 ?? .infinity { best = (d, t) }
    }
    if let best { return best.1 }
    // The traveller, or the bare ground ahead: hidden things are found by
    // looking, exactly as with A.
    let face = looking?() ?? Int(field.face)
    guard (1...4).contains(face) else { return nil }
    let own = distance(p, field.x, field.z, height: 1.3, m) ?? .infinity
    if field.here.kind != TouchNothing, own < reach { return field.here }
    let ahead = directions[face - 1].0
    let next = distance(p, field.x + ahead.x, field.z + ahead.y, height: 0.4, m) ?? .infinity
    guard min(own, next) < reach else { return nil }
    return TouchTarget(kind: TouchNothing, key: 1, face: Int32(face), x: field.x, z: field.z, object: 0)
  }

  // MARK: Touches

  // A finger is a number, a place and a time, so a rehearsal can play one too.
  func began(_ id: Int, at p: CGPoint, time: TimeInterval) {
    guard serves == .field else { return }
    if !stage.acceptsStick {
      if advancing == nil {
        advancing = id
        advance?(true)
      }
    } else if thumb == nil {
      // Buttons receive their own touches. Anywhere else can start a drag.
      thumb = Thumb(id: id, origin: p, start: p, time: time, canTap: stage == .walking, last: p)
      stick.show(at: p)
      press.impactOccurred(intensity: 0.4)
      turn.prepare()
    } else if stage == .walking {
      taps[id] = p
    }
  }
  func moved(_ id: Int, to p: CGPoint) {
    guard var t = thumb, t.id == id else { return }
    t.last = p
    steer(&t, to: p)
    thumb = t
  }
  private func steer(_ t: inout Thumb, to p: CGPoint) {
    var d = CGVector(dx: p.x - t.origin.x, dy: p.y - t.origin.y)
    var r = hypot(d.dx, d.dy)
    if r >= 9 { t.canTap = false }
    // The ring follows a thumb that outruns it, so a reversal answers at once.
    let slack = TouchStick.reach + 12
    if r > slack {
      t.origin.x += d.dx * (1 - slack / r)
      t.origin.y += d.dy * (1 - slack / r)
      d = CGVector(dx: p.x - t.origin.x, dy: p.y - t.origin.y)
      r = slack
      stick.center = t.origin
    }
    t.sprint = r > (t.sprint ? 31 : 37)
    let shown = min(1, TouchStick.reach / max(r, 0.01))
    stick.move(CGVector(dx: d.dx * shown, dy: d.dy * shown), sprint: t.sprint && field?.shoes == true)
    guard stage == .walking else { return }
    pilot.sprint = t.sprint
    let push = Self.shape(d)
    pilot.push = push
    let key = push == .zero ? 0 : TouchPilot.cardinal(push, holding: heading)
    if key != heading {
      heading = key
      if key != 0 {
        turn.selectionChanged()
        turn.prepare()
      }
    }
  }

  /// Points of travel to a stick vector: rest, look, walk, run.
  static func shape(_ d: CGVector) -> V2 {
    let r = hypot(d.dx, d.dy)
    guard r > 8 else { return .zero }
    var angle = atan2(d.dy, d.dx)
    // Straight ahead is easy to hold. Diagonals stay free.
    let quarter = CGFloat.pi / 2, near = (angle / quarter).rounded() * quarter
    let off = angle - near, snap = 0.17, open = 0.42
    if abs(off) < snap { angle = near }
    else if abs(off) < open { angle = near + (off > 0 ? 1 : -1) * open * (abs(off) - snap) / (open - snap) }
    let length: CGFloat = r < 17 ? 0.16 : min(1, 0.13 + 0.87 * (0.5 + 0.5 * (r - 17) / 14))
    return V2(Float(cos(angle) * length), Float(sin(angle) * length))
  }

  func ended(_ id: Int, at p: CGPoint, time: TimeInterval, cancelled: Bool = false) {
    if id == advancing {
      advancing = nil
      advance?(false)
    } else if let t = thumb, t.id == id {
      thumb = nil
      pilot.push = .zero
      pilot.sprint = false
      heading = 0
      stick.hide()
      if !cancelled { release.impactOccurred(intensity: 0.25) }
      if !cancelled, t.canTap, time - t.time < 0.3, hypot(p.x - t.start.x, p.y - t.start.y) < 9 {
        touchWorld(at: p)
      }
    } else if let start = taps.removeValue(forKey: id), !cancelled, hypot(p.x - start.x, p.y - start.y) < 16 {
      touchWorld(at: p)
    }
  }
  private func touchWorld(at p: CGPoint) {
    guard let field, let target = target(at: p) else { return }
    feel(true)
    pilot.perform(target, at: field)
  }
  private func each(_ touches: Set<UITouch>, _ act: (Int, CGPoint, TimeInterval) -> Void) {
    for t in touches { act(ObjectIdentifier(t).hashValue, t.location(in: self), t.timestamp) }
  }
  override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
    each(touches) { began($0, at: $1, time: $2) }
  }
  override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
    each(touches) { id, p, _ in moved(id, to: p) }
  }
  override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
    each(touches) { ended($0, at: $1, time: $2) }
  }
  override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
    each(touches) { ended($0, at: $1, time: $2, cancelled: true) }
  }
}
