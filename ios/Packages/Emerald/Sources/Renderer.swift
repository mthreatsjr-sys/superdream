#if EMERALD_PACKAGE
import CartridgeUI
#endif
import MetalKit
import simd
import MetalCore
import Meadow

private typealias Mat = simd_float4x4

private func lookAt(_ eye: V3, _ focus: V3) -> Mat {
  let z = normalize(eye - focus)
  let x = normalize(cross(V3(0, 1, 0), z))
  let y = cross(z, x)
  return Mat(rows: [V4(x, -dot(x, eye)), V4(y, -dot(y, eye)), V4(z, -dot(z, eye)), V4(0, 0, 0, 1)])
}
// Keep the shadow texel grid and depth range fixed while the camera walks
// across a room. Include the walls and the same vertical band as fitShadow.
// Larger interiors still need the moving field projection.
private func roomLight(width: Int, height: Int) -> Mat? {
  let size = V3(Float(width), 0, Float(height))
  let center = (size - V3(1, 0, 1)) * 0.5 + V3(0, 2, 0)
  let view = lookAt(center + V3(32.4, 20, 8.6), center)
  let bounds = size + V3(3, 6, 3)
  let axes = view.transpose.columns
  func span(_ axis: V4) -> Float {
    dot(abs(V3(axis.x, axis.y, axis.z)), bounds)
  }
  let x = span(axes.0), y = span(axes.1)
  guard x <= 38, y <= 33, span(axes.2) <= 64 else { return nil }
  return Mat(rows: [
    V4(2 / x, 0, 0, 0), V4(0, 2 / y, 0, 0), V4(0, 0, -1 / 72, 0), V4(0, 0, 0, 1),
  ]) * view
}

private let sun: Mat = {
  let center = V3(10, 0, 9)
  let ortho = Mat(rows: [
    V4(2 / 43.0, 0, 0, -9 / 43.0), V4(0, 1 / 17.0, 0, 0), V4(0, 0, -1 / 60.0, 0), V4(0, 0, 0, 1),
  ])
  return ortho * lookAt(center + V3(32.4, 20, 8.6), center)
}()
private let meadowLight: Mat = {
  let origin = V3(10, 0, 15)
  let projection = Mat(rows: [
    V4(2 / 17, 0, 0, 0), V4(0, 2 / 14, 0, 0), V4(0, 0, -1 / 40, 0), V4(0, 0, 0, 1),
  ])
  return projection * lookAt(origin + V3(9, 19, -10), origin)
}()
/// Meadow uniforms followed by data for the two title-specific material channels.
private struct Frame: FrameUniforms {
  static let encounterLens: Float = 2.58
  var common = MeadowFrame()
  var dojo = V4.zero
  var falls = (V4.zero, V4.zero, V4.zero)
  var tide = V4.zero, bather = V4.zero
  var sea = V4(1, 0, 0, 0)  // enlargement of the space being drawn, level of the water
  mutating func ground(_ poses: [Int32: Pose], event: Encounter?) {
    var count = 0
    if let capture = event?.duel.capture, let ball = poses[401] {
      common.contacts.0 = capture.shadow(ball)
      count = 1
    }
    let ids: [Int32] =
      event?.inBattle == true
      ? [event!.allySlot, event!.foeSlot, 8135, 410] : [277, 280, 283, 288, 255, 410, 400]
    for id in ids {
      guard let p = poses[id], p.scale > 0 else { continue }
      let radius: Float = (id == 288 || (event?.foeSlot == id && event?.foe.species == 288) ? 0.57 : id == 400 ? 0.47 : 0.35) * p.scale
      let shadow = V4(
        p.position.x, p.position.y, 1 / (radius * radius), 0.71 / (1 + 4 * max(0, p.lift)))
      switch count {
      case 0: common.contacts.0 = shadow
      case 1: common.contacts.1 = shadow
      default:
        common.contacts.2 = shadow
        return
      }
      count += 1
    }
  }
  // The same view of a floor enlarged about the middle of the lane.
  func scaled(_ k: Float) -> Frame {
    guard k != 1 else { return self }
    var f = self
    let c = V3(BattleStage.origin.x, 0, BattleStage.origin.y)
    let grow = Mat(rows: [
      V4(k, 0, 0, c.x * (1 - k)), V4(0, k, 0, 0), V4(0, 0, k, c.z * (1 - k)), V4(0, 0, 0, 1),
    ])
    func inside(_ p: V4) -> V4 {
      V4((p.x - c.x) / k + c.x, p.y / k, (p.z - c.z) / k + c.z, p.w)
    }
    func mark(_ p: V4, _ last: Float) -> V4 {
      V4((p.x - c.x) / k + c.x, (p.y - c.z) / k + c.z, p.z, p.w * last)
    }
    func contact(_ p: V4) -> V4 {
      let q = mark(p, 1)
      return V4(q.x, q.y, p.z * k * k, p.w)
    }
    f.common.clip = common.clip * grow
    f.common.light = common.light * grow
    f.common.eye = inside(common.eye)
    f.common.contacts = (contact(common.contacts.0), contact(common.contacts.1), contact(common.contacts.2), contact(common.contacts.3))
    f.common.impact.source = inside(common.impact.source)
    f.common.impact.impulse.w /= k
    let t = common.turf.tracks
    f.common.turf.tracks = (mark(t.0, 1 / k), mark(t.1, 1 / k), mark(t.2, 1 / k), mark(t.3, 1 / k),
                     mark(t.4, 1 / k), mark(t.5, 1 / k), mark(t.6, 1 / k), mark(t.7, 1 / k))
    f.common.turf.fronts = (inside(common.turf.fronts.0), inside(common.turf.fronts.1), inside(common.turf.fronts.2))
    f.sea.x = k
    return f
  }
  init(_ pos: V2, _ aspect: Float, _ time: Float, lead: Float = 0, region: Region? = nil, liveRoom: Bool = false) {
    func smoothstep(_ a: Float, _ b: Float, _ v: Float) -> Float {
      let t = min(1, max(0, (v - a) / (b - a)))
      return t * t * (3 - 2 * t)
    }
    func lane(_ x: Float, _ y: Float, _ width: Float) -> Float {
      (1 - smoothstep(width, width + 3.55, abs(pos.x - x)))
        * (1 - smoothstep(0.25, 4.8, abs(pos.y - y)))
    }
    var blocking = max(lane(4, 4.45, 2.45), lane(15, 4.45, 2.45), lane(6, 12.45, 3.5))
    if let region {
      blocking = region.indoor ? 0.57 : 0
      for door in region.buildings where door.count >= 2 {
        blocking = max(blocking, lane(door[0], door[1] - 3.1, 2.3))
      }
    }
    let tilt: Float = 0.76 + 0.326 * blocking
    let fieldScale = sqrt(min(2.22, max(0.97, 1.05 / aspect)))
    // Keep the tall viewport from pulling too far outside a live room.
    let scale = liveRoom ? min(fieldScale, 1.15) : fieldScale
    // Expand the visible tile span without moving the clipping or interaction grid.
    let radius = (region?.indoor == true ? 11.9 : 13.6) * scale
    let centerX = Float(region?.width ?? 20) * 0.5 - 0.5
    // Ease the horizontal bias to zero at connected east/west edges.
    var offset = min(0.78, max(-0.78, (centerX - pos.x) * 0.11)) * min(1, aspect)
    if let map = region {
      if map.links.contains(where: { $0.x < 0 && $0.z == 0 }) { offset *= smoothstep(0, 5, pos.x) }
      if map.links.contains(where: { $0.x > 0 && $0.z == 0 }) {
        offset *= smoothstep(0, 5, Float(map.width - 1) - pos.x)
      }
      // The ferry channels meet off-centre. Aiming at the new map's
      // midpoint at the border would jerk the camera sideways by a tile.
      if Ferry.serves(map.id) {
        let edge = min(pos.x, pos.y, Float(map.width - 1) - pos.x, Float(map.height - 1) - pos.y)
        offset *= smoothstep(0, 6, edge)
      }
    }
    var target = V3(pos.x + lead + offset, 0.96, pos.y - 0.64)
    if liveRoom, let region {
      // Aim into the room near the rear wall, easing back to the player
      // at the threshold. Dialogue and walking share the same sightline.
      let rear = 1 - smoothstep(2, Float(max(3, region.height - 1)), pos.y)
      target = V3(target.x, 0.3, pos.y + rear * (1 + smoothstep(1, 1.32, fieldScale)))
    }
    let e = target + V3(0, radius * sin(tilt), radius * cos(tilt))
    let t: Float = 1 / (0.38 * scale)
    let proj = Mat(rows: [
      V4(t / aspect, 0, 0, 0), V4(0, t, 0, 0), V4(0, 0, -1.0004, -0.1), V4(0, 0, -1, 0),  // 0.1 to 250
    ])
    common.light = sun
    common.clip = proj * lookAt(e, target)
    common.eye = V4(e, 0)
    common.player = V4(pos.x, pos.y, time, aspect)
  }
}
// The person the player faces or talks to. A crown opens for both of them: one
// opening closes before the next begins, so nothing pops while people walk by.
private struct Company {
  private var id: Int32?
  private var place = V2.zero
  private var open: Float = 0
  private var last = 0.0
  mutating func follow(_ poses: [Int32: Pose], time: Double) -> V4 {
    guard let hero = poses[255] else { return .zero }
    let step = Float(min(0.1, max(0, time - last)))
    last = time
    let ahead = V2(sin(hero.yaw), cos(hero.yaw))
    func rank(_ p: Pose) -> Float {
      let d = p.position - hero.position, r = simd_length(d)
      return r < 3 ? r - 0.9 * dot(d, ahead) / max(r, 0.01) : .infinity
    }
    let near = poses.filter { $0.key >= 1000 && $0.value.scale > 0 }.min { rank($0.value) < rank($1.value) }
    let next = near.flatMap { rank($0.value) < .infinity ? $0.key : nil }
    if id != next && open < 0.02 { id = next }
    if let id, let p = poses[id] { place = p.position }
    open += ((id != nil && id == next ? 1 : 0) - open) * (1 - exp(-7 * step))
    // The radius is far too small for this entry to draw a shadow of its own.
    return V4(place.x, place.y, 1e9, open)
  }
}
extension DialogueSession {
  /// A menu lies over the field.
  fileprivate var covered: Bool {
    startMenu.page != nil || party.page != nil || bag.page != nil || market.page != nil || book.state != nil
      || storage.page != nil || trainerCard.page != nil || tactics.page != nil || summary.page != nil
  }
}
/// Depth of field, laid out as in Field.metal.
private let focusStrength: Float = 2
private struct Chunk: Decodable {
  let skin: Int?
  let start, count, vertex, stride, poses, tex: Int
  let material, actor: UInt32
  let left, right, near, far, top: Float
  /// Land and water, which no building takes along. The picture on a signboard is no land.
  var ground: Bool { [6, 7, 10, 11].contains(material) || material == 1 && (abs(far - near) > 0.01 || top < 0.3) }
  func visible(_ planes: [V4]) -> Bool {
    for p in planes {
      let x = p.x < 0 ? left : right
      let z = p.z < 0 ? near : far
      if p.x * x + p.y * (p.y < 0 ? -0.2 : top) + p.z * z + p.w < -0.32 { return false }
    }
    return true
  }
}
private struct Scene: Decodable {
  let grip: [[Float]]?
  var rigs: [String: [RescueJoint]]?
  let chunks: [Chunk], textures, bytes: Int

  func shore(_ buffer: MTLBuffer) throws -> SurfaceMesh {
    guard buffer.storageMode == .shared else { throw Renderer.Failure.resource }
    let patches = chunks.filter { $0.actor == 0 && $0.poses == 1 }.map {
      ArenaSurface.Patch(
        material: $0.material, vertex: $0.vertex, stride: $0.stride, start: $0.start,
        count: $0.count)
    }
    let data = UnsafeRawBufferPointer(start: buffer.contents(), count: buffer.length)
    guard let shore = ArenaSurface.strand(patches, bytes: data) else {
      throw Renderer.Failure.resource
    }
    return shore
  }
}
/// Heavy surfaces that only some scenes use: enum SurfaceGroup in Field.metal, the same bits.
struct SurfaceGroups: OptionSet, Hashable {
  let rawValue: UInt32
  static let canopy = Self(rawValue: 1 << 0)
  static let stone = Self(rawValue: 1 << 1)
  static let cavern = Self(rawValue: 1 << 2)
  static let quay = Self(rawValue: 1 << 3)
  static let ice = Self(rawValue: 1 << 4)
  static let onsen = Self(rawValue: 1 << 5)
  static let crown = Self(rawValue: 1 << 6)
  static let dojo = Self(rawValue: 1 << 7)
  static let balance = Self(rawValue: 1 << 8)
  static let turbine = Self(rawValue: 1 << 9)
  static let rocket = Self(rawValue: 1 << 10)
  static let orbit = Self(rawValue: 1 << 11)
  static let strand = Self(rawValue: 1 << 12)
  static let league = Self(rawValue: 1 << 13)
  var usesShore: Bool { isEmpty || self == .strand || self == .league }
  init(rawValue: UInt32) { self.rawValue = rawValue }
  init(_ arena: Encounter.Arena?) {
    switch arena {
    case .canopyArena: self = .canopy
    case .stoneArena: self = .stone
    case .cavernArena: self = .cavern
    case .quayArena: self = .quay
    case .iceArena: self = .ice
    case .onsenArena: self = .onsen
    case .crownArena: self = .crown
    case .dojoArena: self = .dojo
    case .balanceArena: self = .balance
    case .turbineArena: self = .turbine
    case .rocketArena: self = .rocket
    case .orbitArena: self = .orbit
    case .strandArena: self = .strand
    case .leagueArena: self = .league
    case nil: self = []
    }
  }
}
/// The pipelines of the field, one set for each combination of surface groups in use.
/// A first build takes seconds, so it runs beside the game. Metal keeps the result for
/// later launches.
final class FieldShaders: @unchecked Sendable {
  struct Material: Hashable {
    let kind: UInt32
    let cuts: Bool
  }
  struct Set {
    let field, solidField, shadow, solidShadow: MTLRenderPipelineState
    let shore: MTLRenderPipelineState?
    var materials = [Material: MTLRenderPipelineState]()
    var character, dryStone, quarry: MTLRenderPipelineState?
  }
  private let gpu: RenderDevice
  private let lock = NSCondition()
  private var sets = [SurfaceGroups: Set](), begun = Swift.Set<SurfaceGroups>(), failed = Swift.Set<SurfaceGroups>()
  /// Pictures from a script must not depend on how fast shaders build. -ColdStart shows what a phone does.
  #if targetEnvironment(macCatalyst)
    private let patient = !ProcessInfo.processInfo.arguments.contains("-ColdStart")
  #else
    private let patient = false
  #endif

  // Only the field builds the two shadow pipelines. All arenas also need
  // those exact passes, even when a restore starts both loads on one tick.
  private let fieldReady = DispatchGroup()

  private let hasInk: Bool
  init(_ gpu: RenderDevice, hasInk: Bool = false) {
    self.gpu = gpu
    self.hasInk = hasInk
    build([])
  }

  func build(_ groups: SurfaceGroups) {
    lock.lock()
    let begin = begun.insert(groups).inserted
    if begin && groups.isEmpty { fieldReady.enter() }
    lock.unlock()
    guard begin else { return }

    let queue = DispatchQueue.global(qos: .userInitiated)
    queue.async { [self] in
      let start = CACurrentMediaTime()
      // In the League the lighting only changes cutout materials 6, 13
      // and 14. Its solid and shore passes are identical to the field.
      let league = groups == .league
      let parts: [(fragment: String?, cuts: Bool, shadow: Bool)] = [
        ("shade", true, false), ("shade", false, false),
        ("castShadow", true, true), (nil, true, true),
        ("shadeShore", false, false),
      ]
      let needed = parts.indices.filter { i in
        if parts[i].shadow && !groups.isEmpty { return false }
        if league && i != 0 { return false }
        return i != 4 || groups.usesShore
      }
      @Sendable func compile(_ index: Int) -> MTLRenderPipelineState? {
        let pass = parts[index]
        do {
          return try pipeline(groups, pass.fragment, cuts: pass.cuts, shadow: pass.shadow)
        } catch {
          NSLog("Field shader %x.%d failed: %@", groups.rawValue, index, String(describing: error))
          return nil
        }
      }
      var made = [MTLRenderPipelineState?](repeating: nil, count: parts.count)
      made.withUnsafeMutableBufferPointer { buffer in
        let output = UncheckedSendable(buffer)
        DispatchQueue.concurrentPerform(iterations: needed.count) { i in
          let index = needed[i]
          output.value[index] = compile(index)
        }
      }
      // A compiler service interruption must not poison this game session.
      // Retry missing passes once in isolation after the initial burst. Keep
      // successful work and never ask the display link to compile or wait.
      for index in needed where made[index] == nil {
        made[index] = compile(index)
      }

      // Compilation can finish in either order. Never block a Metal worker
      // or the render loop waiting for the shared shadow or solid passes.
      let publish: @Sendable () -> Void = { [self, made] in
        lock.lock()
        let field = sets[[]]
        if let a = made[0], let b = league ? field?.solidField : made[1],
          let c = made[2] ?? field?.shadow, let d = made[3] ?? field?.solidShadow
        {
          sets[groups] = Set(
            field: a, solidField: b, shadow: c, solidShadow: d,
            shore: league ? field?.shore : made[4])
        } else {
          failed.insert(groups)
        }
        lock.broadcast()
        lock.unlock()
        #if DEBUG
          NSLog(
            "Field shaders %x built in %.0f ms", groups.rawValue,
            (CACurrentMediaTime() - start) * 1000)
        #endif
        if groups == .stone { specializeStone() }
      }
      if groups.isEmpty {
        publish()
        fieldReady.leave()
        specializeScenery()
      } else {
        fieldReady.notify(queue: queue, execute: publish)
      }
    }
  }

  var stoneReady: Bool {
    lock.lock()
    defer { lock.unlock() }
    guard let stone = sets[.stone], stone.quarry != nil, sets[[]]?.character != nil
    else { return false }
    return stone.materials[Material(kind: 62, cuts: true)] != nil
      && stone.materials[Material(kind: 62, cuts: false)] != nil
  }

  // Fixed material lets the GPU discard unrelated branches of the
  // procedural court shader. Keep the general pipeline while each builds.
  private func specializeStone() {
    for cuts in [false, true] {
      let key = Material(kind: 62, cuts: cuts)
      guard
        let shader = try? pipeline(.stone, "shade", cuts: cuts, shadow: false, material: key.kind)
      else { continue }
      lock.lock()
      sets[.stone]?.materials[key] = shader
      lock.unlock()
    }
    // The raw bank covers the horizon in the low shot. Its only
    // mode is 3, so its pipeline omits masonry, crystal and paving.
    let quarry = try? pipeline(
      .stone, "shade", cuts: true, shadow: false, material: 62, quarry: true)
    lock.lock()
    sets[.stone]?.quarry = quarry
    lock.unlock()
  }

  // The general pipeline is available first. Restrict the extra compilations
  // to the dominant surfaces of the ordinary field and the battle meadow.
  private func specializeScenery() {
    // Character lighting ignores the surface group. Publish this brush
    // for all arenas before the optional terrain shaders are ready.
    let character = try? pipeline([], "shade", cuts: true, shadow: false, material: 8)
    lock.lock()
    sets[[]]?.character = character
    lock.unlock()
    let keys: [Material] = [
      .init(kind: 10, cuts: false), .init(kind: 0, cuts: true), .init(kind: 11, cuts: false),
      .init(kind: 0, cuts: false), .init(kind: 3, cuts: false), .init(kind: 5, cuts: false),
    ]
    var made = [Material: MTLRenderPipelineState]()
    for key in keys {
      made[key] = try? pipeline([], "shade", cuts: key.cuts, shadow: false, material: key.kind)
    }
    let stone = try? pipeline([], "shade", cuts: false, shadow: false, dryStone: true)
    lock.lock()
    sets[[]]?.materials = made
    sets[[]]?.dryStone = stone
    lock.unlock()
  }

  /// Nil until it is built.
  func set(_ groups: SurfaceGroups) -> Set? {
    build(groups)
    lock.lock()
    defer { lock.unlock() }
    while patient, sets[groups] == nil, !failed.contains(groups) { lock.wait() }
    var ready = sets[groups]
    if !groups.isEmpty { ready?.character = sets[[]]?.character }
    return ready
  }

  /// The field owns the shadow passes used by all other scenes. Restart it
  /// before notifying a dependent arena, without evicting any ready pipeline.
  func retry(_ groups: SurfaceGroups) {
    lock.lock()
    let needsField = failed.remove([]) != nil
    let needsGroup = !groups.isEmpty && failed.remove(groups) != nil
    if needsField { begun.remove([]) }
    if needsGroup { begun.remove(groups) }
    lock.unlock()
    if needsField { build([]) }
    if needsGroup { build(groups) }
  }

  func compilationFailed(_ groups: SurfaceGroups) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    return failed.contains(groups)
  }

  private struct UncheckedSendable<T>: @unchecked Sendable {
    let value: T
    init(_ value: T) { self.value = value }
  }
  private func pipeline(
    _ groups: SurfaceGroups, _ fragment: String?, cuts: Bool, shadow: Bool, material: UInt32? = nil,
    dryStone: Bool = false, quarry: Bool = false
  ) throws -> MTLRenderPipelineState {
    let constants = MTLFunctionConstantValues()
    var cuts = cuts, bits = groups.rawValue
    constants.setConstantValue(&cuts, type: .bool, index: 0)
    constants.setConstantValue(&bits, type: .uint, index: 1)
    if hasInk && fragment == "shade" {
      var enabled = true
      constants.setConstantValue(&enabled, type: .bool, index: 6)
    }
    if var material { constants.setConstantValue(&material, type: .uint, index: 3) }
    if quarry {
      var raw = true
      constants.setConstantValue(&raw, type: .bool, index: 5)
    }
    if dryStone {
      var stone = true
      constants.setConstantValue(&stone, type: .bool, index: 4)
    }
    return try gpu.makePipeline(vertex: "fieldVertex", fragment: fragment,
      samples: shadow ? 1 : gpu.canvas.samples, color: shadow ? .invalid : .bgra8Unorm_srgb,
      depth: shadow ? TownAssets.shadowFormat : .depth32Float, constants: constants)
  }
}

// An empty tile and the clear value of the moving pass are identical. Keep
// the mask on the same queue as both passes, with no readback or CPU wait.
private final class ShadowTiles {
  private let classify: MTLComputePipelineState
  private let draw: MTLRenderPipelineState
  private let tiles: MTLBuffer
  private let side: Int
  private(set) var ready = false

  init?(_ device: MTLDevice, _ lib: MTLLibrary, _ depth: MTLRenderPipelineDescriptor, size: Int) {
    guard size > 0, size % 32 == 0,
      let function = lib.makeFunction(name: "stillCoverage"),
      let classify = try? device.makeComputePipelineState(function: function),
      classify.threadExecutionWidth == 32, let vertex = lib.makeFunction(name: "stillTileVertex")
    else { return nil }
    let side = size / 32
    depth.vertexFunction = vertex
    guard let draw = try? device.makeRenderPipelineState(descriptor: depth),
      let tiles = device.makeBuffer(length: side * side, options: .storageModePrivate)
    else { return nil }
    (self.classify, self.draw, self.tiles, self.side) = (classify, draw, tiles, side)
  }

  func mark(_ map: MTLTexture, on commands: MTLCommandBuffer) {
    ready = false
    guard let mark = commands.makeComputeCommandEncoder() else { return }
    mark.setComputePipelineState(classify)
    mark.setTexture(map, index: 0)
    mark.setBuffer(tiles, offset: 0, index: 0)
    mark.dispatchThreadgroups(
      MTLSize(width: side, height: side, depth: 1),
      threadsPerThreadgroup: MTLSize(width: 32, height: 1, depth: 1))
    mark.endEncoding()
    ready = true
  }

  func restore(_ enc: MTLRenderCommandEncoder) {
    var width = UInt32(side)
    enc.setRenderPipelineState(draw)
    enc.setVertexBuffer(tiles, offset: 0, index: 0)
    enc.setVertexBytes(&width, length: 4, index: 1)
    enc.drawPrimitives(
      type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: side * side)
  }
}

extension RegionChunk {
  fileprivate var castsRegionShadow: Bool {
    ![1, 6, 7, 48, 49].contains(material)
  }
}

final class Renderer {
  private var palettes = [Int32: [Mat]]()
  private var regions = RegionStream()
  private var horizon = Horizon()
  private var livePart: Horizon.Part?
  private var fieldParts: [Horizon.Part] {
    if let livePart { return [livePart] }
    return regions.loaded.map {
      Horizon.Part(map: $0.map, vertices: $0.vertices, offset: $0.offset, veil: horizon.veil($0.map.id, clock))
    } + horizon.parts
  }
  private var useRegions = false
  private var clock = 0.0
  private var outdoors = false
  private var actorAliases = [UInt32: [Int32]]()
  private var town: TownAssets?
  private var rescue: TownAssets?
  private var rescueActive = false
  private var court: TownAssets?
  private var courtID: Encounter.Arena?
  private var expectedCourt: PreparedModel?
  private var approachingBattle = false
  private var enteringFighters = [URL: PreparedModel]()
  private var fighters = [URL: TownAssets]()
  private enum FacialPose {
    case atlas(V2)
    case muzzle(V2)
  }
  private var expressions = [Int32: [FacialPose]]()
  private var statDrop: (owner: UInt32, attack: UInt8, start: UInt32?)?
  private var downward: (slot: Int32, height: Float)?
  private var shines = [Int32: (clock: Float, tall: Float, long: Bool)]()
  private var people = [URL: TownAssets]()
  private var doorway: Int32?
  private var arriving = [URL: PreparedModel]()
  private var humanPoses = [ObjectIdentifier: [Int32]]()

  // The cartridge retires an actor as it leaves the active object window.
  // Walking back can bring the same outfit back almost immediately. Keep a
  // small reserve outside the visible dictionary so hidden actors never draw.
  private var spareModels: [(url: URL, pack: TownAssets, bytes: Int)] = []

  private func person(_ url: URL, town: TownAssets) -> TownAssets? {
    if let i = spareModels.firstIndex(where: { $0.url == url }) {
      return spareModels.remove(at: i).pack
    }
    if let task = arriving[url], task.finished.wait(timeout: .now()) == .success, let pack = task.model {
      return pack
    }
    return try? TownAssets(gpu.queue.device, root: url, lighting: town)
  }

  private func keep(_ pack: TownAssets, at url: URL) {
    let budget = 16 * 1024 * 1024
    // Shadow, probes and maps[0] are shared with the field.
    let bytes = pack.maps.dropFirst().reduce(
      max(pack.vertices.allocatedSize, pack.vertices.length)
    ) {
      $0 + $1.allocatedSize
    }
    guard bytes <= budget else { return }
    while spareModels.count >= 4 || spareModels.reduce(bytes, { $0 + $1.bytes }) > budget {
      spareModels.removeFirst()
    }
    spareModels.append((url, pack, bytes))
  }

  private func retirePeople() {
    guard people.count != humanPoses.count else { return }
    for (url, pack) in people where humanPoses[ObjectIdentifier(pack)] == nil {
      people[url] = nil
      keep(pack, at: url)
    }
  }

  // One background load at a time. The game thread reads the result
  // only after the worker leaves its group. Never wait for a hint.
  private final class PreparedModel {
    private static let queue = DispatchQueue(label: "field.model", qos: .utility)
    let url: URL
    let finished = DispatchGroup()
    private(set) var model: TownAssets?

    init(_ url: URL, device: MTLDevice, lighting: TownAssets) {
      self.url = url
      Self.queue.async(group: finished) { [weak self, weak lighting] in
        guard let self, let lighting else { return }
        model = try? TownAssets(device, root: url, lighting: lighting)
      }
    }
  }
  private var approaching: PreparedModel?
  private var lastTile: SIMD3<Int32>?

  // The warp target is known before the door opens. Wait for its
  // event header before requesting up to four plain costumes. Only
  // an exact URL match on a live pose can use one of these models.
  private func expectWarp(_ destination: Int32, _ town: TownAssets) {
    if regions.expect(destination) {
      horizon.expect(destination, gpu.queue.device)
      Grove.expectWarp(destination, gpu.queue.device)
      doorway = destination
      arriving.removeAll()
    }
    if doorway == Region.town, let grove = Grove.residentTown(gpu.queue.device) {
      town.prepareWood(grove)
    }
    if let doorway, regionPlace() == doorway {
      self.doorway = nil
      if regionMap() != doorway {
        for url in HumanCatalog.arrivals() {
          guard people[url] == nil, !unavailable.contains(url),
            !spareModels.contains(where: { $0.url == url }) else { continue }
          arriving[url] = PreparedModel(url, device: gpu.queue.device, lighting: town)
          if arriving.count == 4 { break }
        }
      }
    }
  }

  private func expectPeople(_ map: Int32, _ player: V2, _ town: TownAssets) {
    guard let x = Int16(exactly: player.x.rounded()), let z = Int16(exactly: player.y.rounded())
    else {
      return
    }
    let tile = SIMD3(Int32(x), Int32(z), map)
    guard let previous = lastTile, previous.z == map else {
      approaching = nil
      spareModels.removeAll()
      lastTile = tile
      return
    }
    if let task = approaching {
      guard task.finished.wait(timeout: .now()) == .success else { return }
      approaching = nil
      if let pack = task.model, people[task.url] == nil,
        !spareModels.contains(where: { $0.url == task.url })
      {
        keep(pack, at: task.url)
      }
    }
    guard tile != previous else { return }
    let heading = SIMD2((tile.x - previous.x).signum(), (tile.y - previous.y).signum())
    lastTile = tile
    // Leave room for a returning character before starting any speculation.
    guard spareModels.count < 3, spareModels.reduce(0, { $0 + $1.bytes }) < 8 * 1024 * 1024,
      let url = HumanCatalog.approaching(
        map, at: SIMD2(tile.x, tile.y), heading: heading,
        skip: { url in
          people[url] != nil || unavailable.contains(url) || spareModels.contains { $0.url == url }
        })
    else { return }
    approaching = PreparedModel(url, device: gpu.queue.device, lighting: town)
  }

  private var replaced = Set<Int32>()
  private var unavailable = Set<URL>()
  private var fighterPoses = [ObjectIdentifier: [Int32]]()
  var supportsRescue: Bool { rescue != nil }
  private let gpu: RenderDevice
  var originalRect = CGRect(x: 0, y: 0, width: 1, height: 1)
  /// The hardware and the black round the camera hide everything but the original picture.
  var framed = false
  var focusFraction = V2(repeating: 1)
  /// Frosted glass beyond the focus, for controls that need a quiet ground.
  var glass = true
  private(set) var camera = matrix_identity_float4x4  // World to clip, as last drawn
  private var backdrop: MTLTexture?
  private var ink = BattleInk()
  private var furniture = BattleInk()
  private var battleMotion = BattleMotion()

  /// Continuous single-battle shots and the two send-outs share a lens.
  /// Doubles have their own reader and camera below.
  func movingBattle(_ game: Session) -> Encounter? {
    guard let event = (game.profile as? EmeraldProfile)?.encounter,
      event.inBattle, event.take == nil, event.finish == nil, event.duel.capture == nil,
      !game.pair.active, !transform.active, !UIAccessibility.isReduceMotionEnabled,
      case .town(_, let poses) = game.presentation
    else { return nil }
    if let beat = event.shot {
      guard !beat.collapse, poses[event.allySlot] != nil, poses[event.foeSlot] != nil
      else { return nil }
    } else {
      // Use the extra camera and throw samples only after every specialized
      // stone and character shader is ready. Keep the original poses while loading.
      if let arena = event.arena {
        guard arena == .stoneArena, shaders.stoneReady else { return nil }
      }
      // Mirror the wild and trainer pans in compose and composeBattle.
      // A cartridge may wait indefinitely at a prompt after the pan stops.
      let pan = event.releaseFrame == 0 && event.entrance <= (event.trainerOpening ? 334 : 140)
      guard event.wallyIntro == nil, pan || event.sending || (event.foeThrow ?? -1) >= 0
      else { return nil }
    }
    return event
  }
  private var pairMotion = PairMotion()

  func movingPair(_ game: Session) -> Bool {
    !game.original && game.pair.inMotion && !game.pairStage.isEmpty
      && !transform.active && !UIAccessibility.isReduceMotionEnabled
  }

  private var company = Company()
  private let gateDrawer = AirGate.Drawer()
  private let orbitDrawer = OrbitGym.Drawer()
  private let iceDrawer = IceGym.Drawer()
  // The solid variants never discard, so hidden pixels cost nothing.
  private let inkPipeline, inkDepth, classic: MTLRenderPipelineState
  private let optics: MeadowOptics
  private let shaders: FieldShaders
  private let brush: Grove.Brush?
  private var wind: Wind?, life: Life
  #if targetEnvironment(macCatalyst)
    /// A checkpoint is independent of the previous camera, weather and
    /// motion. In particular it must never dissolve in from a distant map.
    func resetForCheckpoint() {
      horizon = Horizon()
      company = Company()
      wind = Wind(gpu.queue.device, gpu.library)
      life = Life(gpu.queue.device)
      needsShadow = true
      stillFor = nil
    }
  #endif
  private var meadows = [(grove: Grove, offset: V2)](), airy = false
  private let diveLens: MTLRenderPipelineState
  private var focusBand: V2?, focusAmount: Float = 0, focusBattle = false
  private var focus: MeadowFocus?
  private let takeStage: TakeStage
  private var takeFrame: TakeFrame?
  private var canvas: RenderCanvas { gpu.canvas }
  private var shadowSpan = V2.zero
  // For fixed scenery in the field and battle meadow, reuse the sun depth.
  private enum Cast { case all, still, moving }
  private var stillTiles: ShadowTiles?
  private var stillMap: MTLTexture?, stillCopy: MTLRenderPipelineState?, stillAlways: MTLDepthStencilState?
  private enum StaticShadow: Equatable {
    case meadow
    case field([Float])
  }
  // The player at the last drawing, and how far their gap in the crowns leans
  private var stillFor: StaticShadow?
  private var gap = V3.zero
  private var softened = false  // The backdrop has its blurred levels
  // Most streamed chunks belong to scenery beyond the camera and the sun.
  // Cull short runs together without changing the packet's drawing order.
  private final class RegionBatch {
    let chunks: ArraySlice<RegionChunk>
    let low, high: V3

    init(live: [RegionChunk]) {
      chunks = live[...]
      low = .zero
      high = .zero
    }

    init(_ chunks: ArraySlice<RegionChunk>) {
      self.chunks = chunks
      var lo = V3(repeating: .infinity)
      var hi = -lo
      for chunk in chunks {
        let r = abs(chunk.radius)
        let top = chunk.top + (chunk.y ?? 0)
        lo = simd_min(lo, V3(chunk.x - r, min(-1, top), chunk.z - r))
        hi = simd_max(hi, V3(chunk.x + r, max(-1, top), chunk.z + r))
      }
      // Keep a small margin for rounding. Individual chunks still use
      // the original exact test, including the water bank.
      low = lo - 0.1
      high = hi + 0.1
    }

    static func batches(_ chunks: [RegionChunk]) -> [RegionBatch] {
      let count = UInt16.bitWidth
      return stride(from: 0, to: chunks.count, by: count).map {
        RegionBatch(chunks[$0..<min($0 + count, chunks.count)])
      }
    }

    // A static color batch has at most sixteen chunks. A material 6
    // patch can be grass, ash or dry stalks. Reading its vertex colors
    // can fault in many pages, so classify it only when it comes into view.
    private var checked: UInt16 = 0, hidden: UInt16 = 0
    func overgrown(_ index: Int, in mesh: MTLBuffer) -> Bool {
      let bit = UInt16(1) << (index - chunks.startIndex)
      if checked & bit == 0 {
        checked |= bit
        if Grove.replacesGrass(chunks[index], in: mesh) { hidden |= bit }
      }
      return hidden & bit != 0
    }

    func visible(_ planes: [V4], _ offset: V2, _ bank: Float) -> Bool {
      let shift = V3(offset.x, 0, offset.y)
      let a = low + shift
      let b = high + shift + V3(0, bank, 0)
      for p in planes {
        let n = V3(p.x, p.y, p.z)
        let near = simd_max(a * n, b * n)
        if near.x + near.y + near.z + p.w < 0 { return false }
      }
      return true
    }
  }

  // Resolve legacy plant replacements once per immutable mesh. Do not keep
  // a streamed buffer alive.
  private struct RegionDraws {
    weak var mesh: MTLBuffer?
    let planted: Bool
    let color, shadow: [RegionBatch]
  }
  private var ordered = [Int32: RegionDraws]()

  private func regionBatches(_ part: Horizon.Part, planted: Bool, casting: Bool) -> [RegionBatch] {
    let key = part.map.key
    if let known = ordered[key], known.mesh === part.vertices, known.planted == planted {
      return casting ? known.shadow : known.color
    }
    let color: [RegionChunk]
    if planted {
      color = part.map.chunks.filter { $0.material != 2 && $0.material != 5 }
    } else {
      // Leaves go last, over the solid geometry that already hides most of them.
      color =
        part.map.chunks.filter { $0.material != 2 } + part.map.chunks.filter { $0.material == 2 }
    }
    let runs = RegionDraws(
      mesh: part.vertices, planted: planted,
      color: RegionBatch.batches(color),
      shadow: RegionBatch.batches(color.filter { $0.castsRegionShadow }))
    ordered = ordered.filter { $0.value.mesh != nil }
    ordered[key] = runs
    return casting ? runs.shadow : runs.color
  }

  let transform: Transform
  private let surfaceInk: MTLBuffer?
  private let legend: LegendStage
  private var video: [MTLTexture] = []
  private var slot = 0, needsShadow = true
  private var statsStart = 0.0, frames = 0
  enum Failure: Error { case resource }
  init(_ device: MTLDevice) throws {
    let gpu = try RenderDevice(device)
    self.gpu = gpu
    try MeadowStyle.validateLayout()
    guard MemoryLayout<Frame>.stride == 576,
          MemoryLayout<Frame>.offset(of: \.dojo) == 464 else { throw RenderDevice.Failure.invalidLayout }
    let samples = gpu.canvas.samples
    // One immutable 800-byte sheet per renderer. Leave its argument out of
    // the pipeline entirely when the generation has no decorative overlay.
    if let uniforms = Markings.current?.uniforms {
      guard
        let ink = uniforms.withUnsafeBytes({ data in
          device.makeBuffer(
            bytes: data.baseAddress!, length: data.count, options: .storageModeShared)
        })
      else { throw Failure.resource }
      surfaceInk = ink
    } else {
      surfaceInk = nil
    }
    transform = Transform(
      device, gpu.library, samples: samples, shadow: TownAssets.shadowFormat,
      hasInk: surfaceInk != nil)
    shaders = FieldShaders(gpu, hasInk: surfaceInk != nil)
    inkPipeline = try MeadowStyle.pipeline(.ink(fragment: "inkFragment"), on: gpu)
    inkDepth = try MeadowStyle.pipeline(.inkDepth(fragment: "inkDepth"), on: gpu)
    optics = try MeadowOptics(gpu)
    takeStage = try TakeStage(device, gpu.library, samples: samples)
    classic = try gpu.makePipeline(vertex: "screenVertex", fragment: "classic",
                                    samples: 1, depth: .invalid)
    diveLens = try gpu.makePipeline(vertex: "screenVertex", fragment: "diveLens", samples: 1, depth: .invalid)
    let lib = gpu.library
    legend = LegendStage(device, lib, samples: samples)
    if Plants.shared(device) != nil {
      brush = try? Grove.Brush(gpu.queue, lib, samples: samples, shadow: TownAssets.shadowFormat)
    } else {
      brush = nil
    }
    wind = Wind(device, lib)
    life = Life(device)
    let descriptor = MTLDepthStencilDescriptor()
    descriptor.depthCompareFunction = .always
    descriptor.isDepthWriteEnabled = true
    stillAlways = device.makeDepthStencilState(descriptor: descriptor)
    let still = MTLRenderPipelineDescriptor()
    still.vertexFunction = lib.makeFunction(name: "stillVertex")
    still.fragmentFunction = lib.makeFunction(name: "stillShadow")
    still.depthAttachmentPixelFormat = TownAssets.shadowFormat
    stillCopy = try? device.makeRenderPipelineState(descriptor: still)
    stillTiles = ShadowTiles(device, lib, still, size: TownAssets.shadowSize)
    Region.packs = Packs.self
    NotificationCenter.default.addObserver(
      forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main
    ) { [weak self] _ in
      self?.regions.trim()
      self?.horizon.trim()
      self?.approaching = nil
      self?.doorway = nil
      self?.arriving.removeAll()
      self?.expectedCourt = nil
      self?.enteringFighters.removeAll()
      self?.spareModels.removeAll()
      self?.ordered.removeAll()
      self?.stillMap = nil
      self?.stillFor = nil
    }
  }
  func prepare(_ item: Cartridge) -> Enhancement? {
    takeFrame = nil
    takeStage.reset()
    livePart = nil
    ordered.removeAll()
    backdrop = nil
    stillFor = nil
    court = nil
    courtID = nil
    expectedCourt = nil
    approachingBattle = false
    nearby = nil
    people.removeAll()
    horizon.trim()
    doorway = nil
    arriving.removeAll()
    approaching = nil
    lastTile = nil
    spareModels.removeAll()
    humanPoses.removeAll()
    unavailable.removeAll()
    replaced.removeAll()
    fighters.removeAll()
    enteringFighters.removeAll()
    fighterPoses.removeAll()
    guard let entry = item.enhancement else {
      rescue = nil
      town = nil
      regions = RegionStream()
      horizon = Horizon()
      return nil
    }
    switch entry.pack {
    case .littleroot:
      guard prepareTown() else { return nil }
      #if EMERALD_PACKAGE || targetEnvironment(macCatalyst)
        if let town, town.sea != nil {
          let device = gpu.queue.device, textures = town.maps.count
          return Enhancement(pack: entry.pack, manifest: entry.manifest, label: entry.label) {
            let profile = entry.makeProfile()
            (profile as? EmeraldProfile)?.terrain = LiveTerrain(url: item.url, device: device, textures: textures)
            return profile
          }
        }
      #endif
      return entry
    }
  }
  private func prepareTown() -> Bool {
    if town == nil {
      do {
        town = try TownAssets(gpu.queue.device, stays: true)
        rescue = try? TownAssets(gpu.queue.device, root: content.appendingPathComponent("rescue"), lighting: town, stays: true)
        needsShadow = true
      } catch { NSLog("Could not load scenery · %@", String(describing: error)) }
    }
    return town != nil
  }
  private func videoFrame() -> MTLTexture {
    let w = Int(gameWidth())
    let h = Int(gameHeight())
    if video.first?.width != w || video.first?.height != h {
      video.removeAll()
      for _ in 0..<3 {
        video.append(
          gpu.queue.device.makeTexture(
            descriptor: .texture2DDescriptor(
              pixelFormat: .rgba8Unorm_srgb, width: w, height: h, mipmapped: true))!)
      }
    }
    let image = video[slot]
    slot = (slot + 1) % 3
    image.replace(
      region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: gameVideo(),
      bytesPerRow: w * 4)
    return image
  }
  /// Arena surfaces that shade() never cuts, so hidden pixels can be skipped. Not in the list:
  /// treetops, the quarry walls, cavern and ice. Mauville trims the plants on its near walls.
  private func courtIsWhole(_ kind: UInt32) -> Bool {
    switch kind {
    case 44...46: return courtID != .turbineArena
    case 41...47, 66, 67, 70...77, 80...83: return true
    default: return false
    }
  }
  /// The meshes a building may be part of, for Transform.
  private func standing() -> [(id: Int32, mesh: MTLBuffer, offset: V2)] {
    guard useRegions else { return town.map { [(0, $0.vertices, .zero)] } ?? [] }
    var out: [(id: Int32, mesh: MTLBuffer, offset: V2)] = fieldParts.map { ($0.map.id, $0.vertices, $0.offset) }
    if let town, let offset = regions.townOffset { out.append((0, town.vertices, offset)) }
    return out
  }
  /// Their triangles near a place, except for land, water and single trees. Mirrors drawScene.
  private func pieces(_ at: V2) -> [TransformGroup.Key: TransformGroup.Part] {
    var out = [TransformGroup.Key: TransformGroup.Part]()
    func add(_ mesh: MTLBuffer, _ vertex: Int, _ start: Int, _ count: Int, _ shift: V2, _ middle: V2, _ radius: Float) {
      guard simd_distance(middle, at) < radius + Float(TransformSpan) * 0.7 else { return }
      out[.init(mesh: ObjectIdentifier(mesh), vertex: vertex, shift: shift), default: .init(mesh: mesh, runs: [:])].runs[start] = count
    }
    if useRegions {
      for part in fieldParts {
        for chunk in part.map.chunks where chunk.yaw == 0 && chunk.scale == 1 && ![1, 6, 7].contains(chunk.material) {
          let shift = V2(part.offset.x + chunk.x, part.offset.y + chunk.z)
          add(part.vertices, chunk.vertex, chunk.start, chunk.count, shift, shift, chunk.radius)
        }
      }
    }
    guard let town, !useRegions || regions.townOffset != nil else { return out }
    let shift = useRegions ? regions.townOffset! : .zero
    for chunk in town.scene.chunks where chunk.actor == 0 && !chunk.ground {
      add(town.vertices, chunk.vertex, chunk.start, chunk.count, shift,
          shift + V2(chunk.left + chunk.right, chunk.near + chunk.far) / 2, max(chunk.right - chunk.left, abs(chunk.far - chunk.near)) / 2)
    }
    return out
  }
  private func drawScene(
    _ enc: MTLRenderCommandEncoder, _ shaders: FieldShaders.Set, _ frame: inout Frame, _ poses: [Int32: Pose],
    gates: AirGate?, orbit: OrbitGym?, statues: [V2] = [], ice: IceGym?, ash: AshField?, road: RoadDeck?, quiet: Bool, casting: Bool, cast: Cast = .all
  ) {
    guard let town else {
      enc.endEncoding()
      return
    }
    if cast == .moving, let stillMap, let stillCopy, let stillAlways {
      enc.setDepthStencilState(stillAlways)
      enc.setFragmentTexture(stillMap, index: 0)
      if let stillTiles, stillTiles.ready {
        stillTiles.restore(enc)
      } else {
        enc.setRenderPipelineState(stillCopy)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
      }
    }
    // Crowns part their branches around the player: the same region as in fieldVertex.
    // Taken from the last drawing of the kept shadows, so that every crown is in exactly one of the two.
    func stands(_ chunk: RegionChunk, _ x: Float, _ z: Float) -> Bool {
      if chunk.material > 40 && chunk.material < 48 || chunk.material == 34 { return false }
      return abs(x - gap.x) > 3.95 + chunk.radius || abs(z - gap.y - 2.1 * gap.z) > 5.8 + chunk.radius
    }
    var packs: [TownAssets] = rescueActive ? [town, rescue!] : [town]
    let landed = poses[FlightArrival.shell] != nil
    if landed, !rescueActive, let rescue { packs.append(rescue) }
    if let court { packs.append(court) }
    if !fighterPoses.isEmpty { packs.append(contentsOf: fighters.values) }
    if !humanPoses.isEmpty { packs.append(contentsOf: people.values) }
    let bake = town.bake
    let sunMap = town.shadow.texture
    transform.open(enc, casting: casting)
    if !casting, let surfaceInk { enc.setFragmentBuffer(surfaceInk, offset: 0, index: 13) }
    let cutting = transform.pipeline(casting: casting, cuts: true) ?? (casting ? shaders.shadow : shaders.field)
    let solid = transform.pipeline(casting: casting, cuts: false) ?? (casting ? shaders.solidShadow : shaders.solidField)
    // The painted meadow. While the picture turns over it needs its other pipelines.
    let turning = transform.pipeline(casting: casting, cuts: true) != nil
    let strokes = turning ? brush?.flip : brush?.plain
    let veiled = turning ? brush?.flip : brush?.veiled
    if !casting { brush?.bindPigments(enc) }
    var air = airy ? wind?.air ?? Wind.Air() : Wind.Air()
    if let clouds = wind?.clouds {
      enc.setVertexBuffer(clouds, offset: 0, index: 8)
      enc.setFragmentBuffer(clouds, offset: 0, index: 8)
    } else {
      // Keep the origin outside the entire scene. cloudValue then hashes
      // directly without reading a table if its allocation ever failed.
      var missing = SIMD4<Float>(repeating: -1e20)
      enc.setVertexBytes(&missing, length: 16, index: 8)
      enc.setFragmentBytes(&missing, length: 16, index: 8)
    }
    enc.setVertexBytes(&air, length: 32, index: 7)
    enc.setFragmentBytes(&air, length: 32, index: 7)
    if let wind {
      enc.setVertexTexture(wind.map, index: 6)
      enc.setFragmentTexture(wind.map, index: 6)
    }
    let solo = !casting && !transform.active && (takeFrame?.screen.backdrop ?? 0) > 0
    if solo, let take = takeFrame { takeStage.open(enc, take.screen, take.cue, take.court) }
    enc.setRenderPipelineState(cutting)
    var whole = false, afloat = false
    // The material variants omit vehicles, waterfalls, and scripted changes
    // of lighting in shade(). Those effects always use the general pass.
    let daylight =
      !casting && !turning && !transform.active && frame.dojo.w == 0
      && frame.common.turf.direction.z > -2 && frame.common.eye.w != 0.75
    let ordinary = daylight && frame.falls.0.y <= 0 && frame.falls.1.y <= 0
    // Mirrors the discards in shade() and castShadow().
    // Only a crown close to the player can open. The others stay solid, so that
    // they still hide what is behind them for free.
    func opens(_ draw: MeadowDraw) -> Bool {
      draw.flags.x == 5 && simd_length(V2(draw.pose.x - frame.common.player.x, draw.pose.y - frame.common.player.y)) < 10
    }
    // Houses, ground and grass that shade() never cuts, by where they lie in their own pack: clear of
    // the northern edge of the town, where the next map cuts in, and of the corner a battle opens.
    func uncut(_ draw: MeadowDraw, _ span: ClosedRange<Float>?, noTrees: Bool = false) -> Bool {
      guard let span, !turning, draw.flags.z == 0, draw.action.w != -29 else { return false }
      return (draw.action.z == 0 || draw.action.z == 2 && span.lowerBound > -0.3)
        && (noTrees || [1, 4, 7, 10, 11].contains(draw.flags.x) || draw.flags.x == 0 && (frame.common.eye.w < 1 || frame.common.eye.w > 1 && span.upperBound < 11.5))
    }
    func choose(_ draw: MeadowDraw, span: ClosedRange<Float>? = nil, noTrees: Bool = false) {
      let kind = draw.flags.x, clear = uncut(draw, span, noTrees: noTrees)
      if 48...49 ~= kind, draw.flags.z == 0, let shore = transform.shore ?? shaders.shore {
        if !afloat { enc.setRenderPipelineState(shore) }
        afloat = true
        return
      }
      let plain = kind != 2 && draw.action.w != -29 && (casting ? draw.action.z != 2 || clear :
        // Nature surfaces are whole. Crowns near the player and the new foliage (52 to 54) may be opened.
        kind > 40 && kind < 48 && draw.flags.z == 0
          || clear || draw.action.z == 1 && draw.motion.w == 0 && !opens(draw) && ![8, 26, 52, 53, 54].contains(kind) && frame.common.eye.w < 1 && draw.expression.z == 0)
      if plain != whole || afloat { enc.setRenderPipelineState(plain ? solid : cutting) }
      whole = plain
      afloat = false
    }
    enc.setDepthStencilState(gpu.depth)
    frame.bind(enc, casting: casting)
    if !casting {
      enc.setFragmentTexture(bake, index: 1)
      enc.setFragmentTexture(sunMap, index: 2)
      enc.setFragmentTexture(town.maps.count > 1 ? town.maps[1] : bake, index: 4)
      enc.setFragmentTexture(rescue?.probes ?? town.probes, index: 3)
    }
    // Grove.draw reuses slots 4 and 5 for leaf centers and UInt16 tree IDs.
    // Switching pipelines leaves those bindings in place, even for unskinned terrain.
    func bindFieldSkinDefaults() {
      var identity = matrix_identity_float4x4
      enc.setVertexBuffer(town.vertices, offset: 0, index: 4)
      enc.setVertexBytes(&identity, length: MemoryLayout<simd_float4x4>.stride, index: 5)
    }
    bindFieldSkinDefaults()
    let c = (casting ? frame.common.light : frame.common.clip).transpose
    let planes = [c[3] + c[0], c[3] - c[0], c[3] + c[1], c[3] - c[1]] + (casting ? [] : [c[2]])
    if useRegions {
      let bank: Float = frame.falls.0.y > 0 || frame.falls.1.y > 0 ? 3.6 : 0
      // The ordinary solid brush omits waterfallLight. Keep the full shader
      // on the banks, including the wet stone beyond the spray. The margin
      // exceeds the shader's 2.8, 1.2 and 1.7 by at least a fifth of a tile.
      // Both pipelines use fieldVertex, including the folded ground.
      let stone = daylight ? shaders.dryStone : nil
      func dry(_ fall: V4, _ x: Float, _ z: Float, _ radius: Float) -> Bool {
        fall.y <= 0 || abs(x - fall.x) > radius + fall.y + 3
          || z + radius < fall.z - 1.5 || z - radius > fall.w + 2
      }
      for part in fieldParts {
        let mesh = part.vertices
        let offset = part.offset
        let key = part.map.key
        var currentTexture = -1
        let grove = strokes == nil || livePart != nil ? nil : Grove.named(Grove.name(key), gpu.queue.device)
        // Live chunks can change every span with a grid update, and already have leaves last.
        let batches =
          livePart.map { [RegionBatch(live: $0.map.chunks)] }
          ?? regionBatches(part, planted: grove != nil, casting: casting)
        for batch in batches where livePart != nil || batch.visible(planes, offset, bank) {
          for index in batch.chunks.indices {
            let chunk = batch.chunks[index]
            if livePart != nil && casting && !chunk.castsRegionShadow { continue }
            let water = 48...49 ~= chunk.material
            let x = offset.x + chunk.x
            let z = offset.y + chunk.z
            let r = chunk.radius
            if planes.contains(where: { p in
              p.x * x + p.z * z + p.w + (abs(p.x) + abs(p.z)) * r
                + max(-p.y, p.y * (chunk.top + (chunk.y ?? 0) + bank)) < 0
            }) {
              continue
            }
            if cast != .all, stands(chunk, x, z) != (cast == .still) { continue }
            if grove != nil, chunk.material == 6, batch.overgrown(index, in: mesh) { continue }
            guard town.maps.indices.contains(chunk.tex) else { continue }
            if chunk.tex != currentTexture {
              currentTexture = chunk.tex
              enc.setFragmentTexture(town.maps[currentTexture], index: 0)
            }
            if 41...49 ~= chunk.material, currentTexture != -2, let sea = town.sea {
              enc.setFragmentTexture(sea, index: 0)
              currentTexture = -2
            }
            var draw = MeadowDraw(
              flags: .init(chunk.material, chunk.tex > 0 ? 1 : 0, 0, casting ? 1 : 0))
            // Value 4 asks Field.metal to paint the rocks.
            draw.pose = V4(x, z, chunk.yaw, grove == nil ? 0 : 4)
            draw.motion.y = chunk.scale
            draw.motion.x = chunk.y ?? 0
            draw.motion.w = casting ? 0 : part.veil
            if water, let at = part.map.at {
              draw.action.x = at[0] - offset.x
              draw.action.y = at[1] - offset.y
            }
            draw.action.z = 1
            if part.map.id == RoadDeck.map, let road {
              draw.expression = road.surface(material: chunk.material)
            }
            if key == AshField.map,
              !AshField.prepare(
                ash, x: chunk.x, z: chunk.z, flags: &draw.flags,
                action: &draw.action, expression: &draw.expression, quiet: quiet)
            {
              continue
            }
            if part.map.id == Region.route && chunk.material == 1 {
              draw.action.y = offset.y + Float(part.map.height)
              draw.action.x = 1
            }
            choose(draw)
            let painted = grove?.soil == true && chunk.material == 1
            let dryStone =
              whole && draw.flags.x == 0 && stone != nil
              && (ordinary || dry(frame.falls.0, x, z, r) && dry(frame.falls.1, x, z, r))
            if dryStone, let stone {
              enc.setRenderPipelineState(stone)
            } else if painted, let strokes {
              enc.setRenderPipelineState(part.veil == 0 ? strokes.soil : veiled!.soil)
              grove!.seat(enc, offset, veil: part.veil, cut: false, sun: sunMap)
            }
            defer {
              if dryStone || painted { enc.setRenderPipelineState(whole ? solid : cutting) }
              if painted { enc.setFragmentTexture(rescue?.probes ?? town.probes, index: 3) }
            }
            transform.tag(
              enc, mesh: mesh, vertex: chunk.vertex, start: chunk.start, count: chunk.count,
              at: V2(x, z),
              radius: r, shift: V2(x, z), whole: chunk.yaw != 0 || chunk.scale != 1,
              land: [1, 6, 7].contains(chunk.material))
            draw.encode(
              enc,
              mesh: MeshSlice(
                vertices: mesh, offset: chunk.vertex, nextOffset: chunk.vertex,
                indices: mesh, indexOffset: chunk.start, count: chunk.count))
          }
        }
        if let grove, let strokes, cast != .still {
          let height = Float(part.map.height)
          grove.draw(enc, part.veil == 0 || casting ? strokes : veiled!, offset: offset, veil: part.veil, flip: turning ? transform : nil, eye: V3(frame.common.eye.x, frame.common.eye.y, frame.common.eye.z), player: V2(frame.common.player.x, frame.common.player.y),
            planes: planes, sun: sunMap, casting: casting, clipZ: offset.y - 0.5...offset.y + height + 0.2)
          enc.setRenderPipelineState(cutting)
          bindFieldSkinDefaults()
          whole = false
          afloat = false
        }
      }
    }
    let meadow = strokes == nil || court != nil || (!useRegions && rescueActive) ? nil : Grove.named("town", gpu.queue.device)
    func paintTownPlants() {
      guard let meadow, let strokes, cast != .still, !useRegions || regions.townOffset != nil else { return }
      let o = useRegions ? regions.townOffset! : .zero
      meadow.draw(enc, strokes, offset: o, veil: 0, flip: turning ? transform : nil, eye: V3(frame.common.eye.x, frame.common.eye.y, frame.common.eye.z), player: V2(frame.common.player.x, frame.common.player.y),
        planes: planes, sun: sunMap, casting: casting, clipZ: o.y - 1...o.y + 60)
      enc.setRenderPipelineState(cutting)
      bindFieldSkinDefaults()
      whole = false
      afloat = false
    }
    // Opening branches can discard fragments. In the ordinary town view,
    // put solid houses and terrain in depth first so they can hide leaves.
    let plantsLast = !turning && !transform.active && !casting && !solo && !rescueActive
    if !plantsLast { paintTownPlants() }
    for pack in packs {
      var planes = planes
      if pack === court {
        // Its rings are painted on the authored marks. Draw it in that space.
        let local = frame.scaled(spread)
        let c = local.common.clip.transpose
        planes = [c[3] + c[0], c[3] - c[0], c[3] + c[1], c[3] - c[1], c[2]]
        local.bind(enc, casting: casting)
      }
      defer {
        if pack === court {
          frame.bind(enc, casting: casting)
        }
      }
      let vertices = pack.vertices
      let maps = pack.maps
      var texture = -1
      let clearing = frame.common.eye.w > 1 && pack.scene.chunks.contains { $0.material == 10 }
      for (number, chunk) in pack.scene.chunks.enumerated() {
        if landed, !rescueActive, pack === rescue, chunk.actor != 401 { continue }
        if cast != .all {
          let stationary = chunk.actor == 0 && (useRegions || pack === rescue)
          if stationary != (cast == .still) { continue }
        }
        let kept = pack === town && meadow != nil
        if kept && meadow!.gone.contains(number) { continue }
        if chunk.material == 10 || chunk.material == 11 {
          if !clearing || (casting && chunk.material == 10) { continue }
        } else if clearing && chunk.material == 1 {
          continue
        }
        if chunk.actor == 0 {
          if solo { continue }
          if court != nil && (pack === rescue || pack === town) { continue }
          if useRegions {
            if pack !== town || regions.townOffset == nil || chunk.far < -0.5 { continue }
          } else if rescueActive && pack === town {
            continue
          }
        }
        let ids: [Int32]
        if landed, pack === rescue, chunk.actor == 401 {
          ids = [FlightArrival.shell]
        } else if let actors = humanPoses[ObjectIdentifier(pack)] {
          ids = actors
        } else if let species = fighterPoses[ObjectIdentifier(pack)] {
          ids = species
        } else {
          if let actors = actorAliases[chunk.actor] {
            ids = actors.filter { !replaced.contains($0) }
          } else {
            if replaced.contains(Int32(chunk.actor)) { continue }
            ids = [Int32(chunk.actor)]
          }
        }
        for id in ids {
          var draw = MeadowDraw(
            flags: .init(chunk.material, chunk.tex > 0 ? 1 : 0, chunk.actor, casting ? 1 : 0))
          var count = chunk.count
          var a = chunk.vertex
          var b = a
          if chunk.actor > 0 {
            guard var p = poses[id] else { continue }
            // A hard shadow on the distant seabed reads as a hovering ball.
            if casting, id == 401, p.action.z == -1 { continue }
            draw.action = p.action
            if let skin = chunk.skin, let joints = palettes[id], !joints.isEmpty {
              let eyes =
                (chunk.actor == 277 && chunk.tex == 2) || (chunk.actor == 280 && chunk.tex == 4)
                || (chunk.actor == 283 && chunk.tex == 6) || (chunk.actor == 288 && chunk.tex == 7)
              draw.action = V4(
                eyes ? p.eyes.x : 0, eyes ? p.eyes.y : 0, p.action.z == -29 ? -29 : 0, 1)
              MeshSlice.bindSkin(enc, buffer: vertices, offset: skin, joints: joints)
            }
            if let face = expressions[id], face.indices.contains(chunk.tex) {
              switch face[chunk.tex] {
              case .atlas(let uv):
                draw.expression = V4(uv.x, uv.y, 0, 0)
              case .muzzle(let weight):
                // Skinned mode 2 uses the action channels for tension and jaw opening.
                if draw.action.w == 1 { draw.action = V4(weight.x, weight.y, draw.action.z, 2) }
              }
            }
            if useRegions { p.lift += p.ground(regions.ground) }
            road?.place(&p, id: id, expression: &draw.expression)
            draw.motion = V4(p.lift, p.scale, p.tilt, p.flash)
            if !casting, let shine = shines[id] {
              draw.expression.w =
                shine.clock > 1 ? 1 + (shine.clock - 1) * ArtDirection.sweep : shine.clock
              if draw.action.w > 0 { draw.action.z = shine.tall }
              if shine.long, draw.action.w > 0 { draw.expression.w += 2048 }
            }
            if !casting, let sweep = downward, sweep.slot == id {
              draw.expression.z = -10 - sweep.height
            }
            if chunk.poses > 1 { draw.motion.w = 1 - p.weight }
            if id == 255, p.graphic == 137 || p.graphic == 138 {
              draw.motion.w = 0  // No idle glance twisting the rod away from the line.
              count = Fishing.tackleCount(
                count, stride: chunk.stride, poses: chunk.poses, texture: chunk.tex)
            }
            draw.pose = V4(
              p.position.x, p.position.y, chunk.actor == 5 || chunk.actor == 6 ? 0 : p.yaw, 0)
            if chunk.actor == 410 || chunk.actor == 8135 {
              let sample = min(Float(chunk.poses - 1), max(0, p.phase))
              let k = min(chunk.poses - 2, Int(sample))
              a += k * chunk.stride
              b += (k + 1) * chunk.stride
              draw.pose.w = sample - Float(k)
            } else if chunk.poses > 1 {
              let n = chunk.poses - 1
              let cycle = p.phase / (2 * Float.pi)
              let frameIndex = (cycle - floor(cycle)) * Float(n)
              let k = Int(frameIndex) % n
              if p.weight < 0.97 {
                b += chunk.stride * (1 + (Int(frameIndex.rounded()) % n))
                draw.pose.w = p.weight
              } else {
                a += chunk.stride * (1 + k)
                b += chunk.stride * (1 + (k + 1) % n)
                draw.pose.w = frameIndex - floor(frameIndex)
              }
            }
          } else {
            if casting && [1, 6, 7].contains(chunk.material) { continue }
            if casting && pack === court && (courtID == .canopyArena || courtID == .orbitArena || courtID == .iceArena || courtID == .leagueArena || courtID == .crownArena || courtID == .quayArena || courtID == .rocketArena) && chunk.material == 14 { continue }
            if useRegions, let offset = regions.townOffset {
              draw.pose = V4(offset.x, offset.y, 0, 0)
              draw.action.z = 2
              if !chunk.visible(
                  planes.map { $0 + V4(0, 0, 0, $0.x * offset.x + $0.z * offset.y) })
              {
                continue
              }
            } else if !casting && !chunk.visible(planes) {
              continue
            }
          }
          if texture != chunk.tex {
            texture = chunk.tex
            enc.setFragmentTexture(maps[texture], index: 0)
          }
          if kept && chunk.actor == 0 {
            draw.pose.w = meadow!.stones.contains(number) ? 3 : chunk.material == 5 || meadow!.leafy.contains(number) ? 2 : 1
          }
          let painted = kept && chunk.actor == 0 && meadow!.ground.contains(number)
          let wood = kept && !painted && !transform.active && !turning && chunk.actor == 0 && draw.action.z != 1
            && (chunk.material == 3 || chunk.material == 5)
            ? pack.woodIndices(number, hedges: chunk.material == 5 && draw.pose.w == 2) : nil
          if wood?.count == 0 { continue }
          let span = chunk.actor == 0 && (kept || pack === rescue) ? min(chunk.near, chunk.far)...max(chunk.near, chunk.far) : nil
          if !casting && pack === court {
            let plain = courtIsWhole(chunk.material)
              || (courtID == .stoneArena && !turning && chunk.material == 62
                && pack.courtPiece(number) == .floor)
            if plain != whole || afloat { enc.setRenderPipelineState(plain ? solid : cutting) }
            whole = plain
            afloat = false
          } else {
            choose(draw, span: span, noTrees: wood != nil)
          }
          if painted {
            enc.setRenderPipelineState(uncut(draw, span) ? strokes!.soil : veiled!.soil)
            meadow!.seat(enc, useRegions ? regions.townOffset! : .zero, veil: 0, cut: useRegions, sun: sunMap)
          }
          defer {
            if painted {
              enc.setRenderPipelineState(whole ? solid : cutting)
              enc.setFragmentTexture(rescue?.probes ?? town.probes, index: 3)
            }
          }
          let mesh = MeshSlice(vertices: vertices, offset: a, nextOffset: b, indices: wood?.buffer ?? vertices,
            indexOffset: wood?.offset ?? chunk.start, count: wood?.count ?? count)
          if chunk.actor > 0 {
            transform.tag(enc, actor: id, at: V2(draw.pose.x, draw.pose.y))
          } else {
            let shift = V2(draw.pose.x, draw.pose.y)
            transform.tag(
              enc, mesh: vertices, vertex: chunk.vertex, start: chunk.start, count: chunk.count,
              at: shift + V2(chunk.left + chunk.right, chunk.near + chunk.far) / 2,
              radius: max(chunk.right - chunk.left, abs(chunk.far - chunk.near)) / 2, shift: shift, whole: false,
              land: pack !== town || chunk.ground)
          }
          let stone =
            pack === court && courtID == .stoneArena && !casting
            && !turning && !transform.active && draw.flags.x == 62
          if chunk.actor > 0 && chunk.material == 8 && !casting && !transform.active && !turning,
            let character = shaders.character
          {
            enc.setRenderPipelineState(character)
            draw.encode(enc, mesh: mesh)
            enc.setRenderPipelineState(cutting)
          } else if ordinary || stone, !afloat, !painted, chunk.actor == 0,
            let common = shaders.materials[.init(kind: draw.flags.x, cuts: !whole)]
          {
            let variant =
              stone && !whole && draw.expression.y == 0
                && draw.action.w <= 0 && pack.courtPiece(number) == .quarry
              ? shaders.quarry ?? common : common
            enc.setRenderPipelineState(variant)
            draw.encode(enc, mesh: mesh)
            enc.setRenderPipelineState(whole ? solid : cutting)
          } else {
            draw.encode(enc, mesh: mesh)
          }
          // Double Team and Agility draw the user's mesh at other places.
          if chunk.actor > 0 {
            for copy in BattleBeat.runners(of: id, in: poses) {
              draw.pose = V4(copy.position.x, copy.position.y, copy.yaw, draw.pose.w)
              draw.motion = V4(copy.lift, copy.scale, copy.tilt, chunk.poses > 1 ? draw.motion.w : copy.flash)
              draw.encode(enc, mesh: mesh)
            }
          }
        }
      }
    }
    if plantsLast { paintTownPlants() }
    if !casting, !turning, airy, let brush { life.draw(enc, brush.mote, sun: sunMap) }
    if cast == .still {
      transform.close(enc, clip: frame.common.light, casting: true)
      return enc.endEncoding()
    }
    enc.setRenderPipelineState(cutting)
    transform.loose(enc)
    if useRegions, let gates, gates.active {
      gateDrawer.draw(gates, encoder: enc, casting: casting, planes: planes)
    }
    if useRegions, orbit?.active == true || !statues.isEmpty {
      orbitDrawer.draw(orbit, statues: statues, encoder: enc, casting: casting, planes: planes)
    }
    if useRegions, let ice, ice.upstairs {
      iceDrawer.draw(ice, encoder: enc, casting: casting)
    }
    if !casting && outdoors && !solo {
      // Only where nothing else was drawn. Walking cameras look down too steeply
      // to see it. A battle outdoors on a wide screen does.
      optics.drawSky(enc, clip: frame.common.clip,
        atmosphere: focusBattle ? V2(0.36, 2) : V2(0, 1))
    }
    if !casting && !furniture.vertices.isEmpty {
      furniture.vertices.withUnsafeBytes { data in
        guard let buffer = gpu.queue.device.makeBuffer(bytes: data.baseAddress!, length: data.count)
        else { return }
        enc.setDepthStencilState(gpu.depth)
        enc.setRenderPipelineState(transform.ink ?? inkPipeline)
        enc.setVertexBuffer(buffer, offset: 0, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: furniture.vertices.count)
      }
    }
    if !casting && !ink.vertices.isEmpty {
      ink.vertices.withUnsafeBytes { data in
        guard let buffer = gpu.queue.device.makeBuffer(bytes: data.baseAddress!, length: data.count)
        else { return }
        enc.setDepthStencilState(gpu.translucent)
        enc.setRenderPipelineState(transform.ink ?? inkPipeline)
        enc.setVertexBuffer(buffer, offset: 0, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: ink.vertices.count)
        if focusBattle && focusAmount > 0 && !transform.active {
          // Keeps the lens from softening an effect along with the hills behind it.
          enc.setDepthStencilState(gpu.depth)
          enc.setRenderPipelineState(inkDepth)
          enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: ink.vertices.count)
        }
      }
    }
    if !casting && legend.playing {
      legend.surface(enc, clip: frame.common.clip, eye: frame.common.eye, size: canvas.picture.map { V2(Float($0.width), Float($0.height)) } ?? V2(1, 1))
    }
    if !casting, !transform.active, let take = takeFrame, let surface = takeStage.surface(take.run) {
      surface.encode(enc, take.cue, take.court, take.view)
    }
    transform.close(enc, clip: casting ? frame.common.light : frame.common.clip, casting: casting)
    enc.endEncoding()
  }
  #if DEBUG
    private(set) var wide = false
  #endif
  private var spread: Float = 1  // of the battle floor, over its authored size
  private func arena(_ event: Encounter?, _ pair: PairedBattle?) -> Encounter.Arena? {
    pair.map { Encounter.Arena(trainer: -1, map: $0.state.battle.origin) } ?? event?.arena
  }
  /// Both pipelines compile once per surface group. Hints only schedule work.
  /// Readiness still depends solely on the scene the game selected.
  func ready(_ game: Session) -> Bool {
    let profile = game.profile as? EmeraldProfile
    if let map = profile?.mapID, map >= 0, map != nearby {
      nearby = map
      expectedCourt = nil
      let connections = RegionStream.links(map).map(\.id)
      for arena in Encounter.Arena.upcoming(map, connections: connections) {
        let group = SurfaceGroups(arena)
        if group.isEmpty { continue }
        shaders.build(group)
        transform.build(group)
      }
    }
    // Wait for the cartridge to start the battle transition. Entering a
    // gym or visiting the town outside never loads a court on its own.
    let entering = profile?.approachingBattle == true
    if entering && !approachingBattle {
      #if EMERALD_PACKAGE
        Duel.prepareAppearances()
      #endif
      if let town, let map = nearby, let arena = Encounter.Arena(room: map) {
        let path = content.appendingPathComponent(arena.rawValue)
        if !unavailable.contains(path) {
          expectedCourt = PreparedModel(path, device: gpu.queue.device, lighting: town)
        }
      }
    }
    approachingBattle = entering
    let groups = SurfaceGroups(arena(profile?.encounter, game.pair.active ? game.pair : nil))
    transform.groups = groups
    return shaders.set(groups) != nil
  }

  func retryPreparation(_ game: Session) {
    let event = (game.profile as? EmeraldProfile)?.encounter
    shaders.retry(SurfaceGroups(arena(event, game.pair.active ? game.pair : nil)))
  }

  func failedToPrepare(_ game: Session) -> Bool {
    let event = (game.profile as? EmeraldProfile)?.encounter
    return shaders.compilationFailed(
      SurfaceGroups(arena(event, game.pair.active ? game.pair : nil)))
  }

  private var nearby: Int32?
  func present(_ game: Session, in view: MTKView, time: Double,
               previous: Presentation? = nil, fraction: Float = 1) {
    #if DEBUG && PERF_TRACE
      let requested = CACurrentMediaTime()
    #endif
    guard let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
      let cb = gpu.beginFrame() else { return }
    #if DEBUG && PERF_TRACE
      let acquired = CACurrentMediaTime()
    #endif
    let w = Double(drawable.texture.width)
    let h = Double(drawable.texture.height)
    var wave = V4.zero
    var ripple = [V4](repeating: .zero, count: 5)
    let quiet = UIAccessibility.isReduceMotionEnabled
    let shown = transform.step(game, at: time)
    transform.settle(original: game.original, rect: originalRect, focus: focusFraction)
    var fx = transform.view(focusFraction).x
    var fy = transform.view(focusFraction).y
    if let event = (game.profile as? EmeraldProfile)?.encounter, event.inBattle,
      let beat = event.shot, !quiet, fy > 0.55
    {
      let weight =
        smooth(beat.age, 5, 91)
        * (1 - beat.resolve)
      fy += (1 - fy) * 0.66 * weight
      if event.take != nil, !transform.active { (fx, fy) = (fx > 0.55 ? 1 : fx, 1) }
    }
    let width = w * Double(fx)
    let height = h * Double(fy)
    // Keep the focal length of the original top (or left) viewport. Translate
    // clip coordinates instead of stretching a crop over the extra pixels.
    var interior = false
    var finished: MTLTexture?
    takeFrame = nil
    let strike = fraction < 1 ? movingBattle(game) : nil
    if strike == nil { battleMotion = BattleMotion() }
    let animatePair = fraction < 1 && movingPair(game)
    if !animatePair { pairMotion = PairMotion() }
    if case .town(var position, var poses) = shown, let town,
      let shaders = shaders.set(SurfaceGroups(arena((game.profile as? EmeraldProfile)?.encounter, game.pairCamera == nil ? nil : game.pair))) {
      // Blend the camera and its subjects together. Never bridge a warp, newly
      // spawned sprite, graphic swap or scripted teleport. No emulator state is changed.
      if case .town(let from, let previousPoses) = previous, simd_distance_squared(position, from) < 1 {
        let back = 1 - fraction
        position += (from - position) * back
        for (id, var p) in poses {
          guard let old = previousPoses[id], old.graphic == p.graphic,
            simd_distance_squared(old.position, p.position) < 1 else { continue }
          p.position += (old.position - p.position) * back
          let delta = old.yaw - p.yaw
          p.yaw += atan2(sin(delta), cos(delta)) * back
          if abs(old.phase - p.phase) < .pi { p.phase += (old.phase - p.phase) * back }
          p.lift += (old.lift - p.lift) * back
          p.weight += (old.weight - p.weight) * back
          poses[id] = p
        }
      }
      transform.carry(&poses, &position)
      if !transform.active {
        regions.lighten()
        town.lighten()
        rescue?.lighten()
      }
      let destination = regionDestination()
      expectWarp(destination, town)
      let profile = game.profile as? EmeraldProfile
      if let grip = rescue?.scene.grip {
        if game.pair.rendersBattle { game.pair.stageThrow(grip, &poses) }
        else { profile?.encounter.stageThrow(grip, &poses) }
      }
      // Let the action at Birch’s bag lead the camera as the player approaches.
      var lead: Float = 0
      if profile?.route == true, let bag = poses[400], let professor = poses[8] {
        let midpoint = (bag.position + professor.position) * 0.5
        let reach = max(0, 1 - abs(position.y - midpoint.y) / 7)
        lead =
          max(-1.95, min(1.95, (midpoint.x - position.x) * 0.46)) * reach
          * min(1, Float(width / height) * 1.3)
      }
      let event = profile?.encounter
      let screen = V2(Float(w), Float(h))
      let repeatShot = strike.flatMap { battleMotion.sameTick($0, screen) }
      let doubles = game.pairCamera
      let repeatedPair = animatePair ? pairMotion.sameTick(game) : nil
      let stage = doubles != nil || (event?.mode ?? 0) > 0 || event?.departing == true
      // Paired battles own a different reader and outlive either trainer’s
      // first fighter. Use the saved origin for the entire match.
      let arena = arena(event, doubles == nil ? nil : game.pair)
      if !approachingBattle && arena == nil { expectedCourt = nil }
      if arena != courtID {
        defer { expectedCourt = nil }
        courtID = arena
        court = nil
        if let courtID {
          let path = content.appendingPathComponent(courtID.rawValue)
          if !unavailable.contains(path) {
            do {
              if let hint = expectedCourt, hint.url == path,
                hint.finished.wait(timeout: .now()) == .success, let model = hint.model
              {
                court = model
              } else {
                court = try TownAssets(gpu.queue.device, root: path, lighting: town)
              }
            } catch {
              unavailable.insert(path)
              #if DEBUG
                NSLog("Arena %@ unavailable: %@", courtID.rawValue, String(describing: error))
              #endif
            }
          }
        }
        needsShadow = true
      }
      if let event, event.duel.active {
        let path = WallyThrow.directory
        if (event.duel.capture?.wally == true || event.wallyIntro?.usesPitch == true) && people[path] == nil && !unavailable.contains(path) {
          people[path] = person(path, town: town)
          if people[path] == nil { unavailable.insert(path) }
        }
        let chunk = people[path]?.scene.chunks.first
        event.duel.stage(&poses, ally: event.allySlot, foe: event.foeSlot,
                         pitchAvailable: chunk?.actor == 8135 && chunk?.poses == 13)
        event.wallyIntro?.stage(&poses)
      }
      // The camera and the strokes read the authored lane. Everything drawn
      // stands on the longer one.
      var authored = poses
      if doubles == nil, repeatShot == nil, let event { event.stage.update(event, authored) }
      let floor = doubles == nil && event?.stage.live == true ? event?.stage : nil
      spread = floor == nil ? 1 : BattleStage.spread
      // Resolve the same transformed floor for the shader and every actor.
      // Capture effects use the ball's actual mark even after the foe is gone.
      let environment = ArenaSurface.environment(
        strand: court?.strand, swimmer: doubles == nil && event?.duel.breach.active == true,
        scale: spread)
      if doubles == nil, let event {
        event.duel.capture?.stageBall(&authored, on: environment) { floor?.place($0) ?? $0 }
        poses = repeatShot?.poses ?? event.stage.place(authored, event)
      }
      event?.calm = quiet
      if floor != nil, let event, let take = TakeFrame(event, &poses, aspect: Float(width / height)) {
        takeFrame = take
        event.takeCourt = take.court
      }
      let map = stage ? nil : profile?.region
      var islands = IslandEvents()
      islands.stage(map?.id, poses: &poses)
      let falls = map.flatMap { profile?.waterfall.signal.map == $0.id ? profile?.waterfall : nil }
      let regional =
        !stage
        && (map != nil
          || (profile?.mapID == Region.town && RegionStream.catalog[Region.route] != nil))
      palettes.removeAll(keepingCapacity: true)
      actorAliases.removeAll(keepingCapacity: true)
      humanPoses.removeAll(keepingCapacity: true)
      replaced.removeAll(keepingCapacity: true)
      expressions.removeAll(keepingCapacity: true)
      if !stage || poses[8135] != nil || poses[8136] != nil, let profile {
        var props = map.map { PropCatalog.instances(in: $0, poses: &poses) } ?? [:]
        falls?.stage(&poses)
        if !stage, profile.tunnel.active, let url = profile.tunnel.partnerURL {
          props[FieldBreak.partner] = url
        }
        // Bind the same skin the battle uses. Keep the scripted field
        // actors intact if this installation lacks a compatible skeleton.
        if !stage,
          let actor = FieldLegend(map: profile.mapID, poses: poses, event: profile.awakening)
        {
          let url = actor.appearance.directory
          if people[url] == nil && !unavailable.contains(url) {
            people[url] = person(url, town: town)
            if people[url] == nil { unavailable.insert(url) }
          }
          if let pack = people[url],
            let joints = pack.scene.rigs?[String(actor.appearance.pack.actor)],
            let performance = actor.perform(joints)
          {
            actor.replace(in: &poses, with: performance.pose)
            palettes[actor.id] = performance.bones
            expressions[actor.id] = actor.expression.map(FacialPose.atlas)
            props[actor.id] = url
          }
        }
        for id in poses.keys where !stage || id == 8135 || id == 8136 {
          let pitching = id == 8135 && (event?.duel.capture?.wallyPitch != nil || event?.wallyIntro?.usesPitch == true)
          guard let url = (pitching ? WallyThrow.directory : props[id]) ?? HumanCatalog.url(for: id, map: profile.mapID, live: poses[id]?.graphic),
                !unavailable.contains(url) else { continue }
          if people[url] == nil {
            people[url] = person(url, town: town)
          }
          if let pack = people[url] {
            if let pose = poses[id], pose.graphic == 95 || pose.graphic == 96,
              let joints = pack.scene.rigs?["365"]
            {
              palettes[id] = RescueRig.mover(
                joints, carrying: pose.graphic == 95, phase: pose.phase, weight: pose.weight)
            }
            if id == 255, poses[FlightArrival.shell] != nil { pack.flightGrip?.attach(to: &poses) }
            humanPoses[ObjectIdentifier(pack), default: []].append(id)
            replaced.insert(id)
          } else {
            unavailable.insert(url)
          }
        }
      }
      retirePeople()
      if !arriving.isEmpty && profile?.mapID == destination { arriving.removeAll() }
      if let map, !map.indoor, let profile, profile.mapID == map.id {
        expectPeople(map.id, profile.follow.position, town)
      }
      fighterPoses.removeAll(keepingCapacity: true)
      shines.removeAll(keepingCapacity: true)
      downward = nil
      if let event, doubles == nil, event.duel.active {
        var sample = BattleFrame()
        if battleRead(&sample) {
          let near = sample.battlers.0
          let owner = near.mon.personality
          let attack = near.stages.1
          var start = statDrop?.owner == owner ? statDrop?.start : nil
          if let old = statDrop, old.owner == owner, attack < old.attack,
            sample.battlers.1.ability == 22
          {
            start = sample.frame
          }
          statDrop = (owner, attack, start)
          if let start, sample.frame &- start < 54 {
            let u = Float(sample.frame &- start) / 54
            downward = (event.allySlot, (1.24 - 1.48 * u) * Capture.height(near.mon.species))
          }
        }
      } else {
        statDrop = nil
      }
      var fighterSpecies = [Int32: Int32]()
      if let event, event.duel.active || doubles != nil {
        var current = Set<URL>()
        if doubles != nil {
          for actor in game.pair.instances {
            fighterSpecies[Int32(12000 + actor.id)] = actor.species
          }
        } else {
          if event.duel.safari == nil { fighterSpecies[event.allySlot] = event.ally.species }
          fighterSpecies[event.foeSlot] = event.foe.species
        }
        for (slot, species) in fighterSpecies {
          let actor = doubles == nil ? event.performer(slot) : game.pair.effects.actor(slot)
          let appearance = doubles == nil ? event.duel.costumes[slot] : game.pairLooks[slot]
          if Duel.builtIn.contains(species) && appearance == nil {
            actorAliases[UInt32(species), default: []].append(slot)
            continue
          }
          let path = appearance?.directory ?? Duel.directory.appendingPathComponent(String(species))
          current.insert(path)
          if fighters[path] == nil {
            // A trainer appears long before either throw. Upload the
            // confirmed models while hidden. A visible pose never waits
            // for a hint or skips its normal synchronous fallback.
            let hidden = poses[slot] == nil && doubles == nil && event.trainerOpening
              && event.foeThrow == -1 && event.shot == nil
            if let task = enteringFighters[path], task.finished.wait(timeout: .now()) == .success {
              fighters[path] = task.model
            } else if hidden {
              if enteringFighters[path] == nil {
                enteringFighters[path] = PreparedModel(path, device: gpu.queue.device, lighting: town)
              }
              continue
            } else {
              fighters[path] = try? TownAssets(gpu.queue.device, root: path, lighting: town)
            }
            enteringFighters[path] = nil
          }
          if let pack = fighters[path] {
            fighterPoses[ObjectIdentifier(pack), default: []].append(slot)
            replaced.insert(slot)
            if doubles == nil {
              shines[slot] = event.duel.shine(slot, ally: event.allySlot, foe: event.foeSlot)
            }
            guard let appearance else { continue }
            let iris = appearance.materials.contains(where: { $0.isIris })
            expressions[slot] =
              [.atlas(.zero)]
              + appearance.materials.map { material -> FacialPose in
                guard let tiles = material.tiles, !(iris && tiles.feature == .eyes) else {
                  return .atlas(.zero)
                }
                if let pose = actor.chargeMouth(species, tiles: tiles) { return .muzzle(pose) }
                return .atlas(actor.expression(species, tiles: tiles))
              }
          } else {
            if doubles != nil { game.pairFailed.insert(path) }
            else { event.duel.failed.insert(path) }
          }
        }
        fighters = fighters.filter { current.contains($0.key) }
        if !enteringFighters.isEmpty {
          enteringFighters = enteringFighters.filter { current.contains($0.key) }
        }
      } else if !stage {
        enteringFighters.removeAll()
        fighters.removeAll()
      }
      #if EMERALD_PACKAGE || targetEnvironment(macCatalyst)
        livePart = profile?.hill.part ?? profile?.pyramid.part ?? profile?.terrain?.part
        if livePart?.map.id != map?.id { livePart = nil }
      #endif
      if regional, let profile {
        let before = regions.loaded
        #if DEBUG
          let was = regions.current, begun = CACurrentMediaTime()
        #endif
        regions.select(map?.id ?? profile.mapID, device: gpu.queue.device)
        Grove.expect(map?.id ?? profile.mapID, gpu.queue.device)
        #if DEBUG
          if let now = regions.current, now != was { PhoneLog.shared.select(now, CACurrentMediaTime() - begun) }
        #endif
        horizon.select(map?.id ?? profile.mapID, regions, before: before, device: gpu.queue.device, time: time, quiet: quiet)
        if let map {
          // RegionStream keeps the original town archive under townOffset
          // even when a cartridge-built region supplies its actor aliases.
          let retainedTown = map.id == Region.town && regions.townOffset != nil
          if !retainedTown && livePart == nil && !regions.loaded.contains(where: { $0.map.id == map.id }) {
            profile.missing.insert(profile.mapID)
          }
          for id in poses.keys where id >= 1000 {
            if let model = map.actors[String(id - 1000)], model > 0 {
              actorAliases[UInt32(model), default: []].append(id)
            }
          }
        }
      }
      if useRegions != regional { needsShadow = true }
      useRegions = regional
      if !stage { transform.prepare(game, standing(), pieces) }
      clock = time
      let cameraTarget =
        stage ? position : profile?.mirage.camera(position, quiet: quiet) ?? position
      var frame = Frame(
        cameraTarget, Float(width / height), Float(time.truncatingRemainder(dividingBy: 4096)),
        lead: lead, region: map, liveRoom: livePart?.map.indoor == true)
      let active =
        rescue != nil
        && (profile?.route == true || stage)
      if active != rescueActive {
        needsShadow = true
        rescueActive = active
      }
      if !stage, let swimmer = poses[SurfRide.mount], let id = swimmer.graphic,
        let pack = people[Duel.directory.appendingPathComponent(String(id))],
        let actor = pack.scene.chunks.first?.actor, let joints = pack.scene.rigs?[String(actor)]
      {
        palettes[SurfRide.mount] =
          FlightPose.fieldPalette(joints, swimmer)
          ?? SurfRide.palette(joints, swimmer)
      }
      if !stage, let tunnel = profile?.tunnel, tunnel.active, let url = tunnel.partnerURL,
        let pack = people[url], let actor = pack.scene.chunks.first?.actor,
        let joints = pack.scene.rigs?[String(actor)], !joints.isEmpty, joints.count <= 64
      {
        palettes[FieldBreak.partner] = tunnel.palette(joints)
      }
      // A dex pack's serialized actor can differ from its battle species.
      // Look up joints by pack-local actor and bind to the current pose.
      var rigs = [Int32: (Encounter) -> [Mat]]()
      if repeatShot == nil, repeatedPair == nil, let event, event.duel.active || doubles != nil {
        for pack in fighters.values {
          guard let slots = fighterPoses[ObjectIdentifier(pack)],
            let actor = pack.scene.chunks.first?.actor,
            let joints = pack.scene.rigs?[String(actor)], !joints.isEmpty, joints.count <= 64
          else { continue }
          for slot in slots where poses[slot] != nil {
            guard let id = fighterSpecies[slot] else { continue }
            let rigEvent = doubles == nil ? event.performer(slot) : game.pair.effects.actor(slot)
            let costume = doubles == nil ? event.duel.costumes[slot] : game.pairLooks[slot]
            if costume?.pack.usesPackRig == true {
              let motion = pack.appearanceMotion(for: joints)
              rigs[slot] = { motion.palette($0, side: $0.ally.species == id ? 1 : -1) }
            } else if let rig = FighterRigs.bySpecies[id] {
              rigs[slot] = { rig(joints, id, $0) }
            }
            palettes[slot] = rigs[slot]?(rigEvent)
            if let palette = palettes[slot] {
              // A body still arriving is measured as it will stand.
              let entering =
                id == 130 && slot == rigEvent.foeSlot && rigEvent.duel.breach.clock != nil
              BattleStage.observe(
                slot, id, costume,
                entering ? GyaradosRig.palette(joints, id, rigEvent, still: true) : palette,
                size: doubles == nil ? 1 : game.pairLooks[slot]?.pack.pairScale ?? 1,
                hold: doubles == nil ? event.shot != nil : game.pair.effects.performer != nil)
            }
          }
        }
      }
      if let repeatShot {
        palettes = repeatShot.palettes
      } else if let repeatedPair {
        palettes = repeatedPair.palettes
      } else if doubles == nil, let event {
        event.stage.measure(event, rigs)
      }
      if repeatShot == nil, repeatedPair == nil, active, let event, let rigs = rescue?.scene.rigs {
        for (key, joints) in rigs {
          guard let id = Int32(key) else { continue }
          let slots = actorAliases[UInt32(id)] ?? (doubles == nil ? [id] : [])
          for slot in slots where poses[slot] != nil && !replaced.contains(slot) {
            let event = doubles == nil ? event.performer(slot) : game.pair.effects.actor(slot)
            switch id {
            case 283: palettes[slot] = MudkipRig.palette(joints, id, event)
            case 280: palettes[slot] = TorchicRig.palette(joints, id, event)
            default: palettes[slot] = RescueRig.palette(joints, id, event, cheer: event.finish?.cheer ?? 0)
            }
          }
        }
      }
      if var take = takeFrame {
        take.shape(&palettes)
        take.view.userBones = palettes[take.userSlot] ?? []
        take.view.targetBones = palettes[take.targetSlot] ?? []
        takeFrame = take
      }
      if active { frame.common.eye.w = 1 }
      if useRegions && map != nil {
        frame.common.eye.w = 0.5
        var center = V3(round(position.x), 0, round(position.y) - 2)
        if map?.id == AirGate.map,
          let shot = profile?.gates.camera(at: position, aspect: Float(width / height)) {
          frame.common.eye = shot.eye
          frame.common.clip = shot.clip
        }
        if !stage, map?.id == OrbitGym.map,
          let shot = profile?.orbit.camera(at: position, aspect: Float(width / height), quiet: quiet) {
          frame.common.eye = shot.eye
          frame.common.clip = shot.clip
        }
        if !stage, !quiet, let hero = poses[255] {
          profile?.flyArrival.frame(&frame.common.clip, hero: hero, aspect: Float(width / height))
        }
        if !stage, map?.id == IceGym.map {
          profile?.ice.camera(at: position, clip: &frame.common.clip, eye: &frame.common.eye,
                              aspect: Float(width / height), quiet: quiet)
        }
        if map?.id == CableRide.skyway, let shot = profile?.cable.shot {
          let eye = shot.focus + shot.offset
          frame.common.clip = shot.projection(Float(width / height)) * lookAt(eye, shot.focus)
          frame.common.eye = V4(eye, 0.75)
          frame.common.player.z = shot.time
          center = shot.focus
        }
        if let falls {
          let surface = falls.surface(quiet: quiet)
          frame.falls = (surface.first, surface.second, surface.flow)
          falls.camera(clip: &frame.common.clip, eye: &frame.common.eye, at: position, quiet: quiet)
        }
        let ortho = Mat(rows: [
          V4(2 / 38, 0, 0, 0), V4(0, 2 / 33, 0, 0), V4(0, 0, -1 / 72, 0), V4(0, 0, 0, 1),
        ])
        frame.common.light = ortho * lookAt(center + V3(32.4, 20, 8.6), center)
      }
      if let event, event.mode > 0 || event.departing {
        if let repeatShot {
          frame.point(repeatShot.lens)
        } else {
          frame.compose(event, authored, Float(width / height), quiet)
        }
        if var take = takeFrame {
          if take.screen.home > 0 {
            let e = frame.common.eye
            take.lean(on: frame.common.clip, V3(e.x, e.y, e.z), Float(width / height))
          } else {
            event.battleLens = nil
          }
          frame.common.eye = V4(take.lens.eye, 2)
          frame.common.clip = take.view.clip
          takeFrame = take
        }
      }
      // Keep Frame local. Capturing it in this helper puts the whole value
      // under one dynamic access when a camera edits the clip and eye together.
      func placePair(_ doubles: PairedBattle.Camera, in frame: inout Frame) {
        frame.common.clip = doubles.clip
        frame.common.eye = doubles.eye
        for actor in game.pair.instances {
          guard let p = poses[Int32(12000 + actor.id)] else { continue }
          let radius = max(0.01, (actor.species == 288 ? 0.57 : 0.35) * p.scale)
          let mark = V4(p.position.x, p.position.y, 1 / (radius * radius),
                        0.71 / (1 + 4 * max(0, p.lift)))
          switch actor.id {
          case 0: frame.common.contacts.0 = mark
          case 1: frame.common.contacts.1 = mark
          case 2: frame.common.contacts.2 = mark
          case 3: frame.common.contacts.3 = mark
          default: break
          }
        }
      }
      if let doubles {
        placePair(doubles, in: &frame)
      } else {
        frame.ground(poses, event: event)
        if stage && transform.active {
          frame.common.contacts.0.w *= transform.footing(0)
          frame.common.contacts.1.w *= transform.footing(1)
        }
        if !stage { frame.common.contacts.3 = company.follow(poses, time: time) }
      }
      if !stage, let profile, profile.tunnel.active {
        profile.tunnel.camera(clip: &frame.common.clip, eye: &frame.common.eye, aspect: Float(width / height), quiet: quiet)
      }
      if !stage, let profile, profile.caldera.visible { legend.prepare(gpu.queue) }
      if !stage, let profile, profile.caldera.active {
        profile.caldera.camera(clip: &frame.common.clip, eye: &frame.common.eye, aspect: Float(width / height), quiet: quiet)
        if legend.update(profile.caldera, aspect: Float(width / height), quiet: quiet, blocked: transform.active) {
          legend.camera(profile.caldera, clip: &frame.common.clip, eye: &frame.common.eye, aspect: Float(width / height))
          for id: Int32 in 1009...1011 { poses[id] = nil }
        }
      } else {
        legend.rest()
      }
      if !stage, let profile, profile.awakening.active {
        profile.awakening.camera(clip: &frame.common.clip, eye: &frame.common.eye, aspect: Float(width / height), quiet: quiet)
      }
      let road = !stage && map?.id == RoadDeck.map ? profile?.follow.road : nil
      road?.camera(at: poses[255]?.position ?? position, clip: &frame.common.clip, eye: &frame.common.eye)
      func extendView(_ clip: Mat) -> Mat {
        let extend = Mat(rows: [
          V4(fx, 0, 0, fx - 1), V4(0, fy, 0, 1 - fy), V4(0, 0, 1, 0), V4(0, 0, 0, 1),
        ])
        let extended = extend * clip
        guard let event, event.mode > 0, fx == 1, fy == 1, w > h, takeFrame == nil else {
          return extended
        }
        // Lift the subjects clear of the lower command surface on wide displays.
        return Mat(rows: [V4(1, 0, 0, 0), V4(0, 1, 0, 0.24), V4(0, 0, 1, 0), V4(0, 0, 0, 1)])
          * extended
      }
      frame.common.clip = extendView(frame.common.clip)
      interior = map?.indoor == true && profile?.mapID != Awakening.summitMap
      let summit = !stage && profile?.mapID == Awakening.summitMap
      // The League hall has tall walls and no outdoor horizon. A low
      // battle camera can see the ceiling above the far corner.
      let hall = stage && arena == .leagueArena
      outdoors = !interior && !hall && (stage || summit || profile?.dojo.caveBackdrop == nil)
      let open =
        hall
        ? MTLClearColorMake(0.003, 0.002, 0.008, 0)
        : (stage || summit ? nil : profile?.dojo.caveBackdrop)
      // Shadows belong to the finished view and hold still while it bends.
      let level = frame
      transform.bend(
        &frame.common.clip, &frame.common.eye, width: w, height: h, rect: originalRect,
        clear: interior ? V4(0, 0, 0, 1)
          : open.map { V4(Float($0.red), Float($0.green), Float($0.blue), Float($0.alpha)) } ?? V4(0.52, 0.78, 1, 0))
      camera = frame.common.clip
      let eye = V3(frame.common.eye.x, frame.common.eye.y, frame.common.eye.z)
      if let repeatShot {
        // Particle paths, footsteps and camera tracking advance only once per tick.
        frame.common.turf = repeatShot.turf
      } else if doubles != nil {
        // Keep stateful particle paths and ground impacts on the game clock.
        // The isolated opening rain is analytic, so it can take fractional time.
        let rain = animatePair && game.pair.state.battle.rainTick > 1 && !game.pair.effects.inMotion
        if let repeatedPair, !rain {
          frame.common.turf = repeatedPair.turf
        } else {
          frame.common.turf = game.pair.effects.paint(
            &ink, poses, palettes, eye, quiet: quiet, rainFraction: rain ? fraction : 1)
        }
      } else {
        ink.update(quiet || takeFrame != nil ? nil : event, authored, palettes, floor?.eye(eye) ?? eye)
        frame.common.turf = floor?.place(ink.turf) ?? ink.turf
        floor?.place(&ink.vertices)
        // Placed already: it stands where the body is drawn.
        if let event, event.inBattle, event.duel.active, !quiet, let foe = poses[event.foeSlot] {
          event.duel.breach.paint(&ink, event, foe, eye, in: environment)
          if let since = event.duel.rare.1.since {
            let root = Breach.neck(event, foe)
            RareBurst.paint(
              &ink, since: since, at: V3(root.x, foe.lift, root.y),
              tall: Capture.height(event.foe.species), eye: eye)
          }
        }
        if let take = takeFrame { take.run.take.draw(&ink, take.cue, take.court, take.view) }
      }
      frame.common.impact = takeFrame?.lamp ?? floor?.place(ink.impact) ?? ink.impact
      if doubles == nil && repeatShot == nil { event?.stage.frame(frame.common.clip) }
      if let strike, let lens = strike.battleLens,
        let view = battleMotion.sample(
          strike, lens, screen, fraction, frame.common.turf, &poses, &palettes)
      {
        // Work on the display copy only. Both shadow and colour will see this pose.
        // The camera opens the viewport during wind-up and closes it on recovery.
        // Keep the projected aspect and the frosted area on that same curve.
        if lens.aspect != view.aspect { fy = fx * screen.x / (screen.y * view.aspect) }
        frame.point(view)
        frame.common.clip = extendView(frame.common.clip)
        frame.ground(poses, event: strike)
        camera = frame.common.clip
      } else if animatePair, let doubles,
        let view = pairMotion.sample(
          game, doubles, fraction, frame.common.turf, &poses, &palettes)
      {
        placePair(view, in: &frame)
        frame.common.clip = extendView(frame.common.clip)
        camera = frame.common.clip
      }
      // Apply the projection to the effects and hit targets without changing the simulation camera.
      let throwing = event?.duel.capture != nil
      let shotLensScale =
        throwing ? ArtDirection.throwLens : stage ? ArtDirection.battleLens : ArtDirection.fieldLens
      let elevation =
        throwing ? ArtDirection.throwRise : stage ? ArtDirection.battleRise : ArtDirection.fieldRise
      frame.common.clip = ArtDirection.compose(
        frame.common.clip, lens: shotLensScale, rise: elevation)
      camera = frame.common.clip
      if !stage, let profile, profile.tunnel.active {
        profile.tunnel.draw(&ink, quiet: quiet)
      } else if !stage, let profile, map?.indoor != true || profile.surf.waterVisible {
        ink.vertices.append(contentsOf: islands.vertices)
        profile.footing.draw(&frame.common.turf, ink: &ink, quiet: quiet)
        profile.surf.current.draw(&ink, quiet: quiet)
      }
      furniture.vertices.removeAll(keepingCapacity: true)
      if !stage, let profile, map?.id == profile.decorations.room.map {
        profile.decorations.draw(&furniture, quiet: quiet)
      }
      let statues = PropCatalog.puzzleStatues(in: map, poses: poses)
      let ash = !stage && map?.id == AshField.map ? profile?.ash : nil
      if let hero = poses[255] { ash?.draw(&ink, hero: hero.position, quiet: quiet) }
      if !stage, let profile {
        if var shell = poses[FlightArrival.shell] {
          var carrier = poses[SurfRide.mount]
          if useRegions {
            shell.lift += shell.ground(regions.ground)
            if var p = carrier {
              p.lift += p.ground(regions.ground)
              carrier = p
            }
          }
          profile.flyArrival.draw(&ink, shell: shell, carrier: carrier, quiet: quiet)
        }
        if let fishing = profile.fishing, var hero = poses[255] {
          if useRegions { hero.lift += hero.ground(regions.ground) }
          fishing.draw(&ink, hero: hero, map: profile.mapID, field: profile.follow, quiet: quiet)
        }
        falls?.draw(&ink, at: position, quiet: quiet)
        if profile.spring.discharge {
          profile.spring.draw(&ink, quiet: quiet)
          ripple[3] = profile.spring.lens(quiet: quiet)
        }
        profile.circuit.draw(&ink, quiet: quiet)
        profile.broadcast.draw(&ink, quiet: quiet)
        if map?.id == OrbitGym.map { profile.orbit.draw(&ink, quiet: quiet) }
        if profile.trick.map != 0, map?.id == profile.trick.map {
          profile.trick.draw(&ink, field: profile.follow, quiet: quiet)
        }
        if profile.ice.active { profile.ice.draw(&ink, quiet: quiet) }
        profile.mirage.draw(&ink, hero: poses[255]?.position, quiet: quiet)
        ShoalCave.draw(&ink, field: profile, time: time, quiet: quiet)
        profile.bloom.draw(&ink, quiet: quiet)
        if let hero = poses[255], let id = map?.id, id == PikePaths || id == PikeRoom {
          profile.pike.draw(&ink, hero: hero.position, source: poses[1002]?.position, quiet: quiet)
        }
        profile.obstacle.draw(&ink, quiet: quiet)
        profile.truck.apply(&frame.common.turf, quiet: quiet)
        profile.caldera.draw(&frame.common.turf, &ink, clip: frame.common.clip, eye: frame.common.eye, wave: &wave, legend: legend.state, quiet: quiet)
        profile.awakening.draw(&frame.common.turf, &ink, clip: frame.common.clip, eye: frame.common.eye, wave: &wave, quiet: quiet)
        frame.dojo = profile.dojo.uniform(hero: poses[255]?.position)
        #if EMERALD_PACKAGE
          if map?.id == PyramidFloor.map, let hero = poses[255] {
            frame.dojo = V4(hero.position.x, hero.position.y, profile.pyramid.radius, 1)
          }
        #endif
      }
      if doubles == nil, let event, event.duel.active, let foe = poses[event.foeSlot] {
        (frame.sea.z, frame.sea.w) = event.duel.rare.1.hush
        frame.sea.z = max(frame.sea.z, event.duel.breach.dusk) * ArtDirection.shade
        frame.sea.w *= ArtDirection.flash
        frame.bather = V4(foe.position.x, foe.position.y, 0, 0)
      }
      if court != nil, let courtID {
        // Use the same clock in both passes. Positive w is the field flashlight.
        let seconds = doubles == nil ? Float(event?.tick ?? 0) / 60 :
          Float(game.pair.state.battle.frame % 2880) / 60
        let time = quiet ? 0 : seconds
        switch courtID {
        case .stoneArena: break
        case .dojoArena: frame.dojo = V4(time, 0, 0, -1)
        case .turbineArena: frame.dojo = V4(time, 0, 0, -2)
        case .strandArena:
          frame.dojo = V4(time, 0, 0, -3)
          if doubles == nil, let event {
            let (tide, bather) = event.duel.breach.uniform(event, poses, in: environment)
            if tide != .zero {
              (frame.tide, frame.bather) = (tide, bather)
              frame.tide.y *= ArtDirection.foam
              frame.tide.z *= ArtDirection.crest
              frame.tide.w *= ArtDirection.echo
            }
          }
          frame.sea.y = environment.waterLevel ?? 0
        case .cavernArena: frame.dojo = V4(time, 0, 0, -4)
        case .canopyArena: frame.dojo = V4(time, 0, 0, -7)
        case .orbitArena: frame.dojo = V4(time, 0, 0, -8)
        case .iceArena: frame.dojo = V4(time, 0, 0, -10)
        case .leagueArena: frame.dojo = V4(time, Float((doubles == nil ? event?.room ?? 0 : game.pair.state.battle.origin >> 8) & 3), 0, -11)
        case .crownArena: frame.dojo = V4(time, 0, 0, -12)
        case .quayArena: frame.dojo = V4(time, 0, 0, -13)
        case .rocketArena: frame.dojo = V4(time, 0, 0, -9)
        case .balanceArena: frame.dojo = V4(time, 0, 0, -6)
        case .onsenArena: frame.dojo = V4(time, 0, 0, -5)
        }
      }
      if let scene = takeFrame?.screen.scene {
        if courtID == .leagueArena { frame.dojo.z = scene.y }
        if courtID == .onsenArena { (frame.dojo.y, frame.dojo.z) = (scene.x, scene.y) }
      }
      if frame.common.eye.w > 1 { frame.common.light = meadowLight }
      takeFrame?.view.sun = frame.common.light
      let aperture: Float = doubles == nil ? 1 : Float(game.pairStage.height / max(1, game.pairScreen.height))
      let lensScale = 0.5 * fy * Frame.encounterLens * aperture
      if frame.common.turf.direction.z == -28 {
        // Under water the last pass adds the surface overhead. See DiveLight.h.
        let shift = frame.common.turf.fronts.1
        ripple[4] = V4(position.x + shift.x, position.y + shift.y, shift.z, 1)
      }
      if frame.common.turf.direction.w > 0 {
        let axis = frame.common.turf.direction
        let dir = frame.common.clip * V4(axis.x, 0, axis.z, 0)
        let metric = Float(w / h)
        let normal = normalize(V2(dir.x * metric, -dir.y))
        ripple[3] = V4(normal.x, normal.y, metric, 1)
        for (i, p) in [frame.common.turf.fronts.0, frame.common.turf.fronts.1, frame.common.turf.fronts.2].enumerated() {
          let q = frame.common.clip * V4(p.x, p.y, p.z, 1)
          if q.w > 0 {
            ripple[i] = V4(
              0.5 + 0.5 * q.x / q.w, 0.5 - 0.5 * q.y / q.w, lensScale / q.w,
              p.w)
          }
        }
      }
      // Project the moving wave into the extended viewport each frame.
      if frame.common.impact.source.w > 0 && frame.common.impact.source.w < 14 {
        var point = frame.common.impact.source
        let u = (point.w - 1) / 13
        point.w = 1
        let q = frame.common.clip * point
        let radius = (0.165 + 0.68 * u * (2 - u)) * frame.common.impact.impulse.w
        if q.w > 0 {
          let projection = lensScale / q.w
          wave = V4(
            0.5 + 0.5 * q.x / q.w, 0.5 - 0.5 * q.y / q.w, radius * projection,
            (1 - u) * (1 - u) * projection)
        }
      }
      if useRegions, interior, let map, map.links.isEmpty,
        let light = roomLight(width: map.width, height: map.height)
      {
        frame.common.light = light
      } else if useRegions {
        var view = transform.active ? level : frame
        fitShadow(&view)
        frame.common.light = view.common.light
      }
      Grove.settle()
      airy = !stage && !interior && court == nil && brush != nil && (map != nil || regional || !rescueActive)
      if airy { brush?.follow(V2(frame.common.player.x, frame.common.player.y), cb) }
      if airy, let wind {
        let hero = poses[255]?.position ?? position
        let others = poses.filter { $0.key != 255 && $0.value.scale > 0.2 }.map(\.value.position)
          .sorted { simd_length($0 - hero) < simd_length($1 - hero) }.prefix(3)
        let clock = frame.common.player.z
        wind.step(cb, time: clock, map: Int32(map?.id ?? 0), player: hero, bodies: [hero] + others, quiet: quiet, cloud: Grove.cloud)
        meadows.removeAll(keepingCapacity: true)
        if useRegions {
          for part in regions.loaded { if let g = Grove.named(Grove.name(part.map.key), gpu.queue.device) { meadows.append((g, part.offset)) } }
        }
        if !useRegions || regions.townOffset != nil, let g = Grove.named("town", gpu.queue.device) { meadows.append((g, useRegions ? regions.townOffset! : .zero)) }
        life.update(meadows, player: hero, anchor: wind.anchor, time: clock, quiet: quiet)
      }
      if needsShadow || active || useRegions {
        let still = keepsStill(frame, town, stage: stage, active: active, ash: ash != nil || road != nil)
        if still, let stillMap {
          let now: StaticShadow = stage ? .meadow : .field(stillKey(frame))
          let reach = (frame.common.eye.z - frame.common.player.y) / (frame.common.eye.y - 0.6)
          let here = V3(frame.common.player.x, frame.common.player.y, reach)
          let shifted =
            abs(here.x - gap.x) > 1.4 || abs(here.y + 2.1 * here.z - gap.y - 2.1 * gap.z) > 1.4
          if now != stillFor || (!stage && shifted) {
            (stillFor, gap) = (now, here)
            let desc = MTLRenderPassDescriptor()
            desc.depthAttachment.texture = stillMap
            desc.depthAttachment.loadAction = .clear
            desc.depthAttachment.storeAction = .store
            desc.depthAttachment.clearDepth = 1
            drawScene(
              cb.makeRenderCommandEncoder(descriptor: desc)!, shaders, &frame, [:],
              gates: nil, orbit: nil, ice: nil, ash: nil, road: nil, quiet: quiet, casting: true, cast: .still)
            stillTiles?.mark(stillMap, on: cb)
          }
        }
        let desc = town.shadow.pass()
        drawScene(
          cb.makeRenderCommandEncoder(descriptor: desc)!, shaders, &frame,
          active || useRegions ? poses : [:],
          gates: map?.id == AirGate.map ? profile?.gates : nil,
          orbit: !stage && map?.id == OrbitGym.map ? profile?.orbit : nil, statues: statues,
          ice: stage ? nil : profile?.ice, ash: ash, road: road, quiet: quiet, casting: true, cast: still ? .moving : .all)
        needsShadow = false
      }
      // Rooms and caves are seen close up, and staged scenes bring their own camera.
      let staged = frame.common.eye.w == 0.75 || profile?.tunnel.active == true || profile?.caldera.active == true
        || profile?.awakening.active == true
      let wanted: Float = !transform.active && focusStrength > 0 && (stage || map?.indoor != true && !staged && !game.dialogue.covered) ? 1 : 0
      if stage != focusBattle { (focusBattle, focusBand, focusAmount) = (stage, nil, wanted) }
      focusAmount += max(-0.08, min(0.08, wanted - focusAmount))
      if takeFrame != nil { focusAmount = 0 }
      let bending = transform.active ? nil : takeFrame.flatMap { take in
        takeStage.surface(take.run).flatMap { $0.refracts ? $0 : nil }
      }
      let subjects = stage
        ? (doubles != nil ? game.pair.instances.compactMap { poses[Int32(12000 + $0.id)]?.position }
          : [event?.allySlot, event?.foeSlot].compactMap { $0.flatMap { poses[$0]?.position } })
        : [position] + (poses[255].map { [$0.position] } ?? [])
      focus = MeadowFocus((transform.active ? level : frame).common, subjects,
        band: stage ? V3(1.6, 9, 0) : V3(9, 26, 0.45),
        softness: (stage ? 0.0048 : 0.018) * focusStrength, height: Float(h),
        amount: focusAmount, eased: &focusBand)
      let scenePass = canvas.pass(width: Int(w), height: Int(h), deep: focus!.lens.y > 0 || legend.playing || bending != nil || takeFrame?.screen.pulses.isEmpty == false)
      interior = map?.indoor == true && profile?.mapID != Awakening.summitMap
      if transform.active {
        // The last finished 3D view stays behind as the picture's dark surround.
        soften(cb)
        finished = transform.target(scenePass, glass: backdrop)
      } else {
        backdrop = canvas.picture
      }
      // Preserve an empty-pixel mask through the lens mip chain. Indoor
      // geometry has zero alpha, the transparent outside is marked with one.
      scenePass.colorAttachments[0].clearColor = interior
        ? MTLClearColorMake(0, 0, 0, 1) : MTLClearColorMake(0.52, 0.78, 1, 0)
      if summit {
        scenePass.colorAttachments[0].clearColor = MTLClearColorMake(0.55, 0.75, 0.89, 0)
      } else if let color = open {
        scenePass.colorAttachments[0].clearColor = color
      }
      drawScene(
        cb.makeRenderCommandEncoder(descriptor: scenePass)!, shaders, &frame, poses,
        gates: map?.id == AirGate.map ? profile?.gates : nil,
        orbit: !stage && map?.id == OrbitGym.map ? profile?.orbit : nil, statues: statues,
        ice: stage ? nil : profile?.ice, ash: ash, road: road, quiet: quiet, casting: false)
      if legend.playing, let picture = canvas.picture, let depths = canvas.depths { legend.finish(cb, picture: picture, depth: depths) }
      if let bending, let take = takeFrame, let picture = canvas.picture, let depths = canvas.depths {
        bending.finish(cb, picture: picture, depth: depths, take.cue, take.court, take.view)
      }
      if focus!.lens.y > 0, let picture = finished ?? canvas.picture, let depths = canvas.depths, let half = canvas.half {
        focus!.lens.x *= Float(half[0].height) / Float(h)
        focus = optics.blur(cb, picture: picture, depths: depths, targets: half, focus: focus!)
      }
      if finished == nil {
        canvas.enlarge(cb)
        softened = false
      }
    }
    // A full-screen enhanced menu is UIKit. Clear its backing layer
    // instead of sampling the cartridge image behind its animation.
    let cartridge = game.usesClassicVideo || game.playingOpening
    let menu = !cartridge && !game.field && finished == nil
    let raw = cartridge && finished == nil ? videoFrame() : nil
    if raw != nil, !game.playingOpening { transform.prepare(game, nil, pieces) }
    // During the push through the LCD a second, scaled copy of the raw
    // framebuffer would appear in the gap between the lens and the case.
    let bare = menu || raw != nil && (framed || transform.seat != nil)
    if !bare && (raw != nil || interior || glass && (fx < 1 || fy < 1)) {
      if let finished {
        let mip = cb.makeBlitCommandEncoder()!
        mip.generateMipmaps(for: finished)
        mip.endEncoding()
      } else {
        soften(cb)
      }
    }
    if let raw, backdrop == nil, !bare {
      let mip = cb.makeBlitCommandEncoder()!
      mip.generateMipmaps(for: raw)
      mip.endEncoding()
    }
    pass.depthAttachment.texture = nil
    let e = cb.makeRenderCommandEncoder(descriptor: pass)!
    var settings = V4(glass ? fx : 1, glass ? fy : 1, raw == nil ? 0 : 1, interior ? -1 : (!palettes.isEmpty && raw == nil ? 1 : 0))
    if settings == V4(1, 1, 0, 0), wave.w == 0, ripple[3].w == 0, ripple[4].w == 0,
      !transform.active, finished == nil, let backdrop, backdrop === canvas.crisp,
      backdrop.width == drawable.texture.width, backdrop.height == drawable.texture.height,
      let focus, focus.lens.w > 0
    {
      optics.directLens(e)
    } else {
      e.setRenderPipelineState(transform.lens ?? (ripple[4].w > 0 ? diveLens : optics.lens))
      if transform.active { transform.dressLens(e) }
    }
    e.setFragmentBytes(&settings, length: 16, index: 0)
    e.setFragmentBytes(&wave, length: 16, index: 1)
    ripple.withUnsafeBytes { e.setFragmentBytes($0.baseAddress!, length: $0.count, index: 2) }
    e.setFragmentTexture(finished ?? backdrop ?? raw, index: 0)
    e.setFragmentTexture(finished ?? (backdrop == nil ? raw : canvas.crisp), index: 1)
    if raw != nil || focus == nil { focus = MeadowFocus() }
    e.setFragmentBytes(&focus!, length: MemoryLayout<MeadowFocus>.stride, index: 3)
    if focus!.lens.y > 0, let half = canvas.half {
      e.setFragmentTexture(half[1], index: 2)
      e.setFragmentTexture(half[2], index: 3)
      e.setFragmentTexture(canvas.depths, index: 4)
    }
    if !bare { e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3) }
    if raw == nil, finished == nil, let take = takeFrame {
      takeStage.close(e, canvas.picture, canvas.depths, take.screen, take.cue, take.court, take.view)
    }
    transform.fade(e)
    if let image = raw {
      let iw = Double(image.width)
      let ih = Double(image.height)
      e.setRenderPipelineState(classic)
      let available = originalRect.applying(CGAffineTransform(scaleX: w, y: h))
      let s = min(available.width / iw, available.height / ih) * 0.96
      e.setViewport(
        MTLViewport(
          originX: available.midX - iw * s * 0.5, originY: available.midY - ih * s * 0.5,
          width: iw * s,
          height: ih * s, znear: 0, zfar: 1))
      e.setFragmentTexture(image, index: 0)
      e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
      e.setViewport(MTLViewport(originX: 0, originY: 0, width: w, height: h, znear: 0, zfar: 1))
      transform.still(e, backdrop, focus: V2(fx, fy))
    }
    e.endEncoding()
    #if DEBUG && PERF_TRACE
      let density = canvas.density
      PhoneLog.shared.submitted(acquire: acquired - requested, encode: CACurrentMediaTime() - acquired)
      cb.addCompletedHandler { command in
        let duration = command.gpuEndTime - command.gpuStartTime
        DispatchQueue.main.async { PhoneLog.shared.completed(duration) }
      }
      drawable.addPresentedHandler { frame in
        let presented = frame.presentedTime
        DispatchQueue.main.async { PhoneLog.shared.displayed(presented, density: density) }
      }
    #endif
    cb.present(drawable)
    #if targetEnvironment(macCatalyst)
      MacScreen.submitted(drawable, on: cb)
    #endif
    cb.commit()
    #if DEBUG
      wide = w > h
      PhoneLog.shared.frame(CACurrentMediaTime(), enhanced: game.field, map: (game.profile as? EmeraldProfile)?.mapID)
      if statsStart == 0 { statsStart = time }
      frames += 1
      if time - statsStart >= 3 {
        NSLog(
          "Field submitted %.1f fps, %.0fx%.0f at %.2f, 3D %d", Double(frames) / (time - statsStart), w, h,
          canvas.density, game.field ? 1 : 0)
        frames = 0
        statsStart = time
      }
    #endif
  }
}

extension Renderer {
  fileprivate func soften(_ cb: MTLCommandBuffer) {
    guard let backdrop, !softened, let mip = cb.makeBlitCommandEncoder() else { return }
    mip.generateMipmaps(for: backdrop)
    mip.endEncoding()
    softened = true
  }
  /// Scenes that move their own ground or bend the view draw every shadow anew.
  fileprivate func keepsStill(_ frame: Frame, _ town: TownAssets, stage: Bool, active: Bool, ash: Bool) -> Bool {
    guard !ash, court == nil, !transform.active, frame.dojo.w == 0, frame.falls.0.y <= 0,
      frame.falls.1.y <= 0, stillCopy != nil, stillAlways != nil
    else { return false }
    if stage {
      // The meadow uses a fixed sun, independent of the shot. Only rigid
      // scenery casts here. Grass moves but never enters this shadow pass.
      // Move directions are unit vectors. Below -1 are field deformation commands.
      guard !useRegions, active, frame.common.eye.w > 1, frame.common.turf.direction.z > -2,
        let rescue,
        rescue.scene.chunks.allSatisfy({
          $0.actor != 0 || [0, 1, 6, 7, 10, 11].contains($0.material)
        })
      else { return false }
    } else {
      guard useRegions, livePart == nil, !active, frame.common.eye.w < 0.75 else { return false }
    }
    if stillMap == nil {
      let d = MTLTextureDescriptor.texture2DDescriptor(
        pixelFormat: TownAssets.shadowFormat, width: TownAssets.shadowSize, height: TownAssets.shadowSize, mipmapped: false)
      (d.storageMode, d.usage) = (.private, [.renderTarget, .shaderRead])
      stillMap = gpu.queue.device.makeTexture(descriptor: d)
      stillFor = nil
    }
    return stillMap != nil
  }
  /// All that the kept shadows depend on besides the gap: the light's view and the maps in it.
  fileprivate func stillKey(_ frame: Frame) -> [Float] {
    var key = [Float]()
    for c in [frame.common.light.columns.0, frame.common.light.columns.1, frame.common.light.columns.2, frame.common.light.columns.3] { key += [c.x, c.y, c.z, c.w] }
    for part in regions.loaded { key += [Float(part.map.key), part.offset.x, part.offset.y] }
    for part in horizon.parts { key += [Float(part.map.key), part.offset.x, part.offset.y] }
    let town = regions.townOffset ?? V2(repeating: -9999)
    // Plants that have been read replace what their map would cast.
    key += (regions.loaded.map(\.map.key) + horizon.parts.map(\.map.key)).map { Grove.named(Grove.name($0), gpu.queue.device) == nil ? 0 : 1 }
    return key + [town.x, town.y, Grove.named("town", gpu.queue.device) == nil ? 0 : 1]
  }
  /// Spend the whole shadow map on the ground the lens can see. The span moves
  /// in steps and the origin in coarse steps of whole texels, so shadows hold
  /// still in a walk and those of standing things can be kept.
  fileprivate func fitShadow(_ frame: inout Frame) {
    let toSun = V3(32.4, 20, 8.6)
    let view = lookAt(toSun, .zero)
    let eye = V3(frame.common.eye.x, frame.common.eye.y, frame.common.eye.z)
    let inverse = frame.common.clip.inverse
    var low = V2(repeating: .infinity), high = -low
    for corner in [V2(-1, -1), V2(1, -1), V2(-1, 1), V2(1, 1)] {
      let far = inverse * V4(corner.x, corner.y, 0.9, 1)
      let ray = normalize(V3(far.x, far.y, far.z) / far.w - eye)
      for level: Float in [5, -1] {
        let t = ray.y < -0.05 ? min(60, max(0, (level - eye.y) / ray.y)) : 60
        let p = view * V4(eye + ray * t, 1)
        low = simd_min(low, V2(p.x, p.y))
        high = simd_max(high, V2(p.x, p.y))
      }
    }
    let hero = view * V4(round(frame.common.player.x), 0, round(frame.common.player.y) - 2, 1)
    let limit = V2(38, 33), step: Float = 1.5
    var middle = (low + high) * 0.5
    for i in 0..<2 {
      let need = high[i] - low[i] + 1.2
      if need > shadowSpan[i] || need < shadowSpan[i] - 2 * step {
        shadowSpan[i] = min(limit[i], (need / step).rounded(.up) * step)
      }
      if need > limit[i] { middle[i] = min(high[i] - limit[i] / 2, max(low[i] + limit[i] / 2, hero[i])) }
      let texel = shadowSpan[i] / Float(TownAssets.shadowSize)
      let hop = max(1, (1 / texel).rounded(.down)) * texel
      middle[i] = (middle[i] / hop).rounded() * hop
    }
    let depth = (hero.z / 4).rounded() * 4
    let ortho = Mat(rows: [
      V4(2 / shadowSpan.x, 0, 0, -2 * middle.x / shadowSpan.x),
      V4(0, 2 / shadowSpan.y, 0, -2 * middle.y / shadowSpan.y),
      V4(0, 0, -1 / 72, (depth + length(toSun)) / 72), V4(0, 0, 0, 1),
    ])
    frame.common.light = ortho * view
  }
}

private final class TownAssets {
  // Two bytes a texel are ample over 72 units. More texels fit in the same space.
  static let shadowSize = 3200
  static let shadowFormat = MTLPixelFormat.depth16Unorm
  let scene: Scene
  let strand: SurfaceMesh?
  private(set) var vertices: MTLBuffer
  private(set) lazy var flightGrip: FlightArrival.Grip? = {
    guard vertices.storageMode == .shared, let mesh = scene.chunks.first else { return nil }
    let bytes = UnsafeRawBufferPointer(start: vertices.contents(), count: vertices.length)
    return FlightArrival.Grip(bytes, first: mesh.vertex, step: mesh.stride, count: mesh.poses)
  }()
  private var light: MTLBuffer?
  let shadow: ShadowMap
  let bake, probes: MTLTexture
  var maps: [MTLTexture] = []

  // Grove replaces legacy trees and hedges. Field.metal moves their vertices
  // to a single point below the world. Skip only wholly collapsed triangles
  // in the steady view and its shadows. A mixed edge must stay in the draw.
  struct WoodIndices {
    let buffer: MTLBuffer?
    let offset, count: Int
  }
  // StoneSurface mode -4 is floor, mode 3 is raw rock and turf. Check every
  // vertex once, including private meshes. Keep mixed surfaces on the cut pipeline.
  // geometry::Vertex in Mesh.h stores UV.y at byte 8 in units of 1/1024.
  // Leave a full UV unit of tolerance from adjacent modes.
  enum CourtPiece { case floor, quarry, mixed }
  private var courtPieces = [Int: CourtPiece]()
  func courtPiece(_ number: Int) -> CourtPiece {
    if let found = courtPieces[number] { return found }
    let chunk = scene.chunks[number]
    courtPieces[number] = .mixed
    guard vertices.storageMode == .shared, chunk.actor == 0, chunk.poses == 1,
      chunk.vertex >= 0, chunk.stride >= 20, chunk.stride % 20 == 0,
      chunk.stride <= vertices.length - chunk.vertex, chunk.start >= 0,
      chunk.start <= vertices.length, chunk.count >= 0,
      chunk.count <= (vertices.length - chunk.start) / 4
    else { return .mixed }
    let bytes = UnsafeRawPointer(vertices.contents())
    let count = chunk.stride / 20
    let value = bytes.loadUnaligned(fromByteOffset: chunk.vertex + 8, as: Int16.self)
    guard value <= -25 * 1024 || (25 * 1024...31 * 1024).contains(value) else { return .mixed }
    for i in 1..<count {
      guard
        bytes.loadUnaligned(fromByteOffset: chunk.vertex + i * 20 + 8, as: Int16.self)
          == value
      else { return .mixed }
    }
    for i in 0..<chunk.count {
      guard
        bytes.loadUnaligned(fromByteOffset: chunk.start + i * 4, as: UInt32.self)
          < count
      else { return .mixed }
    }
    let piece: CourtPiece = value < 0 ? .floor : .quarry
    courtPieces[number] = piece
    return piece
  }
  private var wood = [Int: WoodIndices?]()
  private var preparingWood = false
  /// Use an announced arrival to scan the large town mesh off the render
  /// thread. If we get there first, drawScene fills the same cache as usual.
  func prepareWood(_ grove: Grove) {
    guard !preparingWood, wood.isEmpty else { return }
    preparingWood = true
    let chunks = scene.chunks, gone = grove.gone, ground = grove.ground, stones = grove.stones
    nonisolated(unsafe) let mesh = vertices
    DispatchQueue.global(qos: .utility).async { [weak self] in
      var results = [Int: WoodIndices?]()
      for (i, chunk) in chunks.enumerated() where chunk.actor == 0 && (chunk.material == 3 || chunk.material == 5) {
        guard !gone.contains(i), !ground.contains(i) else { continue }
        let indices = Self.filtered(chunk, hedges: chunk.material == 5 && !stones.contains(i), vertices: mesh)
        results.updateValue(indices, forKey: i)
      }
      let ready = results
      DispatchQueue.main.async { [weak self] in
        guard let self else { return }
        preparingWood = false
        if vertices === mesh, wood.isEmpty { wood = ready }
      }
    }
  }
  func woodIndices(_ number: Int, hedges: Bool) -> WoodIndices? {
    if let cached = wood[number] { return cached }
    let result = Self.filtered(scene.chunks[number], hedges: hedges, vertices: vertices)
    wood.updateValue(result, forKey: number)
    return result
  }
  private static func filtered(_ chunk: Chunk, hedges: Bool, vertices: MTLBuffer) -> WoodIndices? {
    guard vertices.storageMode == .shared, (1...2_000_000).contains(chunk.count), chunk.count % 3 == 0,
          chunk.start >= 0, chunk.start <= vertices.length, chunk.count <= (vertices.length - chunk.start) / 4,
          chunk.vertex >= 0, chunk.stride >= 20, chunk.stride <= vertices.length - chunk.vertex
    else { return nil }
    let bytes = UnsafeRawPointer(vertices.contents())
    // geometry::Vertex in Mesh.h, stride 20, r/g at 14/15 and tree at 17.
    var kept = [UInt32]()
    for first in stride(from: 0, to: chunk.count, by: 3) {
      var hidden = true, tree = false
      for i in first..<(first + 3) {
        let index = Int(bytes.loadUnaligned(fromByteOffset: chunk.start + i * 4, as: UInt32.self))
        guard index < chunk.stride / 20 else { return nil }
        let at = chunk.vertex + 20 * index
        let marker = bytes.load(fromByteOffset: at + 17, as: UInt8.self)
        let hedge = hedges && Int(bytes.load(fromByteOffset: at + 15, as: UInt8.self))
          > 2 * Int(bytes.load(fromByteOffset: at + 14, as: UInt8.self))
        hidden = hidden && (marker == 1 || hedge)
        tree = tree || marker != 0
      }
      if hidden { continue }
      // A surviving marker may need the original per-pixel canopy cut.
      guard !tree else { return nil }
      for i in first..<(first + 3) {
        kept.append(bytes.loadUnaligned(fromByteOffset: chunk.start + i * 4, as: UInt32.self))
      }
    }
    if kept.isEmpty || kept.count == chunk.count {
      return WoodIndices(buffer: nil, offset: chunk.start, count: kept.count)
    }
    guard let indices = vertices.device.makeBuffer(bytes: kept, length: kept.count * 4, options: .storageModeShared)
    else { return nil }
    return WoodIndices(buffer: indices, offset: 0, count: kept.count)
  }
  private var motion: AppearanceMotion?
  func appearanceMotion(for joints: [RescueJoint]) -> AppearanceMotion {
    if let motion { return motion }
    let result = AppearanceMotion(joints)
    motion = result
    return result
  }
  // Ripples and foam for the shores of every map.
  var sea: MTLTexture?
  /// `stays`: one of the two packs in use for the whole game. They are mapped, not copied, and
  /// have their own sky light.
  init(_ device: MTLDevice, root: URL = content, lighting: TownAssets? = nil, stays: Bool = false) throws {
    var scene = try JSONDecoder().decode(
      Scene.self, from: Data(contentsOf: root.appendingPathComponent("scene.json")))
    let file = root.appendingPathComponent("scene.bin")
    let kept = stays ? Packs.mapped(file, scene.bytes, device) : nil
    guard let buffer = kept ?? Packs.buffer(file, scene.bytes, device)
    else { throw Renderer.Failure.resource }
    if buffer.storageMode == .shared, let actor = scene.chunks.first?.actor,
      (256...399).contains(actor), var joints = scene.rigs?[String(actor)], !joints.isEmpty
    {
      let parts = scene.chunks.filter { $0.actor == actor }.map { ($0.vertex, $0.stride, $0.skin) }
      let bytes = UnsafeRawBufferPointer(start: buffer.contents(), count: buffer.length)
      joints[0].surface = RigSurface(parts, bytes, joints: joints.count)
      scene.rigs?[String(actor)] = joints
    }
    self.scene = scene
    vertices = buffer
    strand =
      root.lastPathComponent == Encounter.Arena.strandArena.rawValue
      ? try scene.shore(buffer) : nil
    if let lighting, !stays {
      shadow = lighting.shadow
      bake = lighting.bake
      probes = lighting.probes
    } else {
      shadow = try lighting?.shadow ?? ShadowMap(device: device, size: Self.shadowSize, format: Self.shadowFormat)
      let volume = MTLTextureDescriptor()
      volume.textureType = .type3D
      volume.width = 80
      volume.height = 80
      volume.depth = 16
      volume.pixelFormat = .rgba8Unorm
      volume.usage = .shaderRead
      volume.storageMode = .shared
      guard let sky = device.makeTexture(descriptor: volume) else {
        throw Renderer.Failure.resource
      }
      probes = sky
      let count = 80 * 80 * 16 * 4
      let data = try? Packs.data(root.appendingPathComponent("meadow.bin"))
      let bytes = data?.count == count ? data! : Data(repeating: 127, count: count)
      bytes.withUnsafeBytes {
        sky.replace(
          region: MTLRegionMake3D(0, 0, 0, 80, 80, 16), mipmapLevel: 0, slice: 0,
          withBytes: $0.baseAddress!, bytesPerRow: 320, bytesPerImage: 25600)
      }
      let light = try Packs.data(content.appendingPathComponent("sun.bin"))
      guard light.count >= 384 * 384 * 4 else { throw Renderer.Failure.resource }
      bake = device.makeTexture(
        descriptor: .texture2DDescriptor(
          pixelFormat: .rgba8Unorm, width: 384, height: 384, mipmapped: false))!
      light.withUnsafeBytes {
        bake.replace(
          region: MTLRegionMake2D(0, 0, 384, 384), mipmapLevel: 0, withBytes: $0.baseAddress!,
          bytesPerRow: 384 * 4)
      }
    }
    maps = [bake]
    let loader = MTKTextureLoader(device: device)
    if lighting == nil, root == content {
      sea = try? loader.newTexture(
        URL: content.appendingPathComponent("strandArena/t1.png"),
        options: [.SRGB: true, .generateMipmaps: true, .textureStorageMode: MTLStorageMode.private.rawValue])
    }
    let linear = Set(scene.chunks.filter { $0.material == 2 }.map { $0.tex })
    for id in 1..<scene.textures {
      let url = root.appendingPathComponent("t\(id).png")
      maps.append(
        try loader.newTexture(
          URL: url,
          options: [
            .SRGB: !linear.contains(id), .generateMipmaps: true,
            .textureStorageMode: MTLStorageMode.private.rawValue,
          ]))
    }
    if stays, kept == nil { Packs.lighten(file, buffer, scene.bytes) { [weak self] in self?.light = $0 } }
  }
  /// Not during the flip to 3D, which knows the pieces of a map by their buffer.
  func lighten() {
    guard let light else { return }
    vertices = light
    self.light = nil
  }
}

extension Frame {
  fileprivate mutating func compose(
    _ event: Encounter, _ poses: [Int32: Pose], _ aspect: Float, _ quiet: Bool
  ) {
    if let portrait = event.capturePortrait(poses, aspect: aspect) {
      point(portrait)
      return
    }
    // Adjacent segments share the same end pose. The cartridge may wait
    // indefinitely at the wild encounter prompt without moving the camera.
    var center = V3(10, 0.61, 15)
    var theta: Float = -0.17
    var slope: Float = 0.46
    var roll: Float = 0
    var size: Float = max(1.34, 1.93 / aspect)
    let ready = V3(7.29, 1.19, 15.56)
    let readySize: Float = max(1.13, 0.94 / aspect)
    let readyAngle: Float = 0.51
    if let intro = event.wallyIntro {
      intro.compose(aspect, quiet, &center, &theta, &slope, &size)
    } else if !event.inBattle {
      let depart = Float(event.departure)
      let pan = smooth(depart, 18, 124)
      let settle = smooth(depart, 48, 141)
      let start = V3(9.64, 0.76, 15.08)
      center = start + (ready - start) * pan
      center.y -= 0.26 * sin(.pi * pan)
      size = max(1.77, 3.18 / aspect) * (1 - settle) + readySize * settle
      slope = 0.45 - 0.35 * pan
      theta = readyAngle * pan
    } else if event.opponentOnly || event.sending {
      let lead =
        smooth(Float(event.entrance), 4, 140) * (1 - smooth(Float(event.releaseFrame), 0, 63))
      let follow = smooth(event.throwTime, 23, 54)
      let settle = smooth(event.throwTime, 43, 85)
      let wide = V3(10.91, 0.59, 14.43)
      let aim =
        ready + (wide - ready) * lead
        + V3(1.66 * follow, 0.37 * sin(.pi * follow) - 0.38 * follow, 0)
      center = aim + (center - aim) * settle
      let close = readySize + 0.05 * lead + 0.49 * sin(.pi * lead) + 0.27 * sin(.pi * follow)
      size = close + (size - close) * settle
      slope = 0.10 + 0.18 * lead + 0.36 * settle
      theta = readyAngle * (1 - follow) - 0.62 * lead - 0.17 * settle
    }
    event.composeBattle(poses, aspect: aspect, quiet: quiet, center: &center, theta: &theta,
      slope: &slope, roll: &roll, size: &size)
    point(
      BattleLens(
        tick: event.tick, aspect: aspect, center: center,
        values: V4(theta, slope, roll, size)))
  }

  fileprivate mutating func point(_ view: BattleLens) {
    let lens = Self.encounterLens
    let center = view.center
    let aspect = view.aspect
    let theta = view.values.x
    let slope = view.values.y
    let roll = view.values.z
    let size = view.values.w
    let origin = center + V3(sin(theta), slope, cos(theta)) * (size * lens)
    common.eye = V4(origin, 2)
    let c = cos(roll)
    let s = sin(roll)
    common.clip =
      Mat(rows: [
        V4(c * lens / aspect, -s * lens / aspect, 0, 0), V4(s * lens, c * lens, 0, 0),
        V4(0, 0, -1.002, -0.1), V4(0, 0, -1, 0),
      ]) * lookAt(origin, center)
  }

}

/// The same species can occupy both sides. Match by slot and party identity
/// before blending the four independent skeletons, trainer and thrown balls.
private struct PairMotion {
  struct Sample {
    let tick: UInt32
    let fighters: [PairedBattle.Identity]
    let stage: CGRect
    let camera: PairedBattle.Camera
    let poses: [Int32: Pose]
    let palettes: [Int32: [Mat]]
    let turf: MeadowFrame.Turf

    func matches(_ game: Session) -> Bool {
      stage == game.pairStage && camera.viewport == game.pairScreen
        && fighters == game.pair.fighters.map(\.identity)
    }
  }
  private var previous: Sample?
  private var current: Sample?

  func sameTick(_ game: Session) -> Sample? {
    guard let current, current.tick == game.pair.state.battle.frame,
      current.matches(game)
    else { return nil }
    return current
  }

  mutating func sample(
    _ game: Session, _ camera: PairedBattle.Camera, _ t: Float, _ turf: MeadowFrame.Turf,
    _ poses: inout [Int32: Pose], _ palettes: inout [Int32: [Mat]]
  ) -> PairedBattle.Camera? {
    let frame = game.pair.state.battle.frame
    if sameTick(game) == nil {
      previous = current
      current = Sample(
        tick: frame, fighters: game.pair.fighters.map(\.identity), stage: game.pairStage,
        camera: camera, poses: poses, palettes: palettes, turf: turf)
    }
    guard let old = previous, old.tick &+ 1 == frame, old.matches(game), t >= 0, t < 1,
      let view = camera.between(old.camera, t)
    else { return nil }
    // New arrivals and departures appear at exactly their own tick.
    let ids = poses.keys.filter { old.poses[$0] != nil }
    guard BattleMotion.interpolate(ids, t, old.poses, old.palettes, &poses, &palettes)
    else { return nil }
    return view
  }
}

/// Preserve the two latest cartridge poses during a continuous single-battle shot.
/// Never blend through a cut, replacement, resize, missing tick or rewind.
private struct BattleMotion {
  struct Sample {
    let lens: BattleLens
    let screen: V2
    let ally, foe: Int32
    let move: BattleBeat.Move?
    let side: Float?
    let poses: [Int32: Pose]
    let palettes: [Int32: [Mat]]
    let turf: MeadowFrame.Turf

    func matches(_ event: Encounter, _ size: V2) -> Bool {
      screen == size && ally == event.allySlot && foe == event.foeSlot
        && move == event.shot?.move && side == event.shot?.side
    }
  }
  private var previous: Sample?
  private var current: Sample?

  func sameTick(_ event: Encounter, _ screen: V2) -> Sample? {
    guard let current, event.tick == current.lens.tick, current.matches(event, screen)
    else { return nil }
    return current
  }

  mutating func sample(
    _ event: Encounter, _ lens: BattleLens, _ screen: V2, _ t: Float, _ turf: MeadowFrame.Turf,
    _ poses: inout [Int32: Pose], _ palettes: inout [Int32: [Mat]]
  ) -> BattleLens? {
    let shot = event.shot
    if sameTick(event, screen) == nil {
      previous = current
      current = Sample(
        lens: lens, screen: screen, ally: event.allySlot, foe: event.foeSlot, move: shot?.move,
        side: shot?.side, poses: poses, palettes: palettes, turf: turf)
    }
    guard let before = previous, before.matches(event, screen),
      abs(before.lens.aspect - lens.aspect) < 0.1,
      lens.tick - before.lens.tick == 1, t >= 0, t < 1
    else { return nil }
    // Fighters and balls arrive or leave on their original frame. The
    // trainer's grip and the ball move together on every refresh in between.
    let ids =
      shot == nil ? poses.keys.filter { before.poses[$0] != nil } : [before.ally, before.foe]
    guard
      Self.interpolate(
        ids, t, before.poses, before.palettes, &poses, &palettes, sending: shot == nil)
    else { return nil }
    var result = before.lens
    result.aspect += (lens.aspect - result.aspect) * t
    result.center += (lens.center - result.center) * t
    result.values += (lens.values - result.values) * t
    return result
  }

  static func interpolate(
    _ ids: [Int32], _ t: Float, _ from: [Int32: Pose], _ joints: [Int32: [Mat]],
    _ poses: inout [Int32: Pose], _ palettes: inout [Int32: [Mat]], sending: Bool = false
  ) -> Bool {
    for id in ids {
      guard let a = from[id], let b = poses[id], a.graphic == b.graphic,
        a.scale > 0, b.scale > 0, simd_distance_squared(a.position, b.position) < 1,
        abs(a.lift - b.lift) < 1, palettes[id]?.count == joints[id]?.count
      else { return false }
    }
    for id in ids {
      guard let a = from[id], var p = poses[id] else { continue }
      let back = 1 - t
      p.position += (a.position - p.position) * back
      p.lift += (a.lift - p.lift) * back
      p.scale += (a.scale - p.scale) * back
      p.tilt += (a.tilt - p.tilt) * back
      let delta = a.yaw - p.yaw
      p.yaw += atan2(sin(delta), cos(delta)) * back
      p.action.x += (a.action.x - p.action.x) * back
      p.action.y += (a.action.y - p.action.y) * back
      p.action.z += (a.action.z - p.action.z) * back
      if (401...410).contains(id) {
        if abs(a.phase - p.phase) < 1.5 { p.phase += (a.phase - p.phase) * back }
      }
      if sending || (401...410).contains(id) { p.flash += (a.flash - p.flash) * back }
      poses[id] = p
      if let start = joints[id], let end = palettes[id] {
        palettes[id] = zip(start, end).map { Self.joint($0, $1, t) }
      }
    }
    return true
  }

  /// Rotate the joint along its shortest arc and blend stretch in local axes.
  /// Blending matrix entries directly would shrink a turning limb.
  private static func joint(_ a: Mat, _ b: Mat, _ t: Float) -> Mat {
    func basis(_ m: Mat) -> simd_float3x3 {
      simd_float3x3(
        V3(m[0].x, m[0].y, m[0].z), V3(m[1].x, m[1].y, m[1].z), V3(m[2].x, m[2].y, m[2].z))
    }
    func rotation(_ m: simd_float3x3) -> simd_float3x3? {
      let normal = cross(m[0], m[1])
      guard simd_length_squared(m[0]) > 0.000001, simd_length_squared(normal) > 0.000001 else {
        return nil
      }
      let x = normalize(m[0])
      let z = normalize(normal)
      return simd_float3x3(x, cross(z, x), z)
    }
    let left = basis(a)
    let right = basis(b)
    guard let r = rotation(left), let s = rotation(right) else { return b }
    let turn = simd_slerp(simd_quatf(r), simd_quatf(s), t)
    let stretch = (r.transpose * left) * (1 - t) + (s.transpose * right) * t
    let axes = simd_float3x3(turn) * stretch
    return Mat(V4(axes[0], 0), V4(axes[1], 0), V4(axes[2], 0), a[3] + (b[3] - a[3]) * t)
  }
}
