import simd

// Turns gestures into the pad the cartridge understands, one emulated frame at
// a time. Touch handlers only leave intentions here. Nothing else presses keys
// while the native controls are in charge.
final class TouchPilot {
  enum Stage: Equatable {
    case walking   // the player is free
    case transition  // Keep the thumb through a field lock without sending input.
    case choosing  // a menu or an answer over the live scene
    case waiting   // the cartridge is speaking

    var acceptsStick: Bool { self == .walking || self == .transition }
  }
  // Direction and length as in Pad. The last push survives until one frame
  // has seen it, so the shortest flick still turns the traveller.
  var push = V2.zero {
    didSet { if push != .zero { flick = push } }
  }
  var sprint = false
  var hop = false
  private(set) var stage = Stage.waiting
  private var flick = V2.zero
  private var taps: Int32 = 0
  private var errand: TouchTarget?
  private var reply = false
  private var origin = V2.zero
  private var frames = 0, gap = 0
  private var steps: (key: Int32, from: SIMD2<Int32>, frames: Int)?
  private var facing: Int32 = 0

  func reset() {
    push = .zero
    flick = .zero
    sprint = false
    hop = false
    taps = 0
    reply = false
    errand = nil
    steps = nil
    facing = 0
  }
  func tap(_ key: Int32) { taps |= key }
  /// A plain A for a scene which waits without a native listener.
  func answer() { reply = true }
  func perform(_ target: TouchTarget, at field: TouchField) {
    errand = target
    origin = V2(Float(field.x), Float(field.z))
    frames = 48
    gap = 0
  }
  // VoiceOver walks one tile per action.
  func step(_ face: Int, at field: TouchField) {
    steps = (directions[face - 1].1, SIMD2(Int32(field.x), Int32(field.z)), 44)
  }

  // Without diagonals, the current axis keeps the thumb until the other wins.
  static func cardinal(_ v: V2, holding old: Int32) -> Int32 {
    guard v != .zero else { return 0 }
    let bias: Float = old == 0 ? 1 : old & 0x30 != 0 ? 0.74 : 1.35
    return abs(v.x) > abs(v.y) * bias ? (v.x > 0 ? 16 : 32) : (v.y > 0 ? 128 : 64)
  }

  func frame(_ profile: EmeraldProfile, stage next: Stage) -> Pad {
    if next != stage {
      stage = next
      if next != .walking { errand = nil; steps = nil }
      flick = .zero
    }
    var pad = Pad()
    pad.taps = taps
    taps = 0
    let aim = push == .zero ? flick : push
    flick = .zero
    defer { reply = false }
    switch stage {
    case .transition:
      facing = 0
      return Pad()
    case .waiting:
      facing = 0
      pad.taps = reply ? 1 : 0
    case .choosing:
      facing = 0  // Every answer is a button. A resting thumb must not pick one.
    case .walking:
      if hop { pad.keys |= 2 }
      if aim != .zero { errand = nil; steps = nil }
      if let (key, from, left) = steps {
        var field = TouchField()
        let arrived = touchFieldRead(&field) && SIMD2(Int32(field.x), Int32(field.z)) != from
        steps = left > 0 && !arrived ? (key, from, left - 1) : nil
        if steps != nil {
          if profile.walksFreely {
            let axis = directions.first { $0.1 == key }!.0
            pad.stick = V2(axis)
          } else { pad.keys |= key }
        }
      } else if profile.walksFreely {
        pad.stick = aim
        if sprint && simd_length(aim) > TouchSteering.turn { pad.keys |= 2 }
        if let target = errand {
          errand = nil
          profile.follow.interact(target, from: origin)
        }
      } else if errand != nil {
        advance(&pad)
      } else {
        drive(aim, &pad, profile)
      }
    }
    return pad
  }

  // Bikes, water, gates and floors which move the player.
  private func drive(_ aim: V2, _ pad: inout Pad, _ profile: EmeraldProfile) {
    facing = Self.cardinal(aim, holding: facing)
    guard facing != 0 else { return }
    if simd_length(aim) < TouchSteering.turn {
      // One frame against another facing is a turn and never a step.
      let face = Int32(directions.firstIndex { $0.1 == facing }! + 1)
      gap -= 1
      if profile.follow.face != face && gap <= 0 {
        pad.keys |= facing
        gap = 12
      }
    } else {
      pad.keys |= facing
      var field = TouchField()
      if sprint, touchFieldRead(&field), !field.acro, !field.mach, !field.surfing, !field.underwater {
        pad.keys |= 2
      }
    }
  }

  private func advance(_ pad: inout Pad) {
    var field = TouchField()
    frames -= 1
    guard let target = errand, frames > 0, touchFieldRead(&field) else {
      errand = nil
      return
    }
    guard field.still else { return }
    if target.kind == TouchEnter {
      pad.keys |= target.key
    } else if (1...4).contains(target.face), field.face != target.face {
      gap -= 1
      guard gap <= 0 else { return }
      pad.keys |= directions[Int(target.face) - 1].1
      gap = 10
    } else {
      pad.taps |= target.key
      errand = nil
    }
  }
}
