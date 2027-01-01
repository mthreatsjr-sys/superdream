import Compression
import Foundation
import Metal
import simd

/// Local plant packets store offsets in bytes but lengths in elements.
/// Check spans and index bounds before exposing the buffer to the GPU.
private protocol GroveHeader: Decodable {
  var bytes: Int { get }
  var table: [String: [Int]] { get }
}
private struct GrovePacket<Head: GroveHeader> {
  let head: Head, buffer: MTLBuffer

  init?(_ name: String, _ device: MTLDevice, root: URL) {
    let url = root.appendingPathComponent("grove/\(name).bin")
    guard let data = try? Packs.data(url), data.count > 16,
      let n = Int(exactly: data.withUnsafeBytes({ $0.loadUnaligned(as: UInt64.self) })),
      n > 0, n < data.count - 8,
      let head = try? JSONDecoder().decode(Head.self, from: data[8..<8 + n]),
      (1...64 * 1024 * 1024).contains(head.bytes),
      let buffer = device.makeBuffer(length: head.bytes + 1, options: .storageModeShared)
    else { return nil }
    // One extra byte distinguishes a truncated output from an exact fit.
    let count = data.withUnsafeBytes { raw in
      compression_decode_buffer(buffer.contents().assumingMemoryBound(to: UInt8.self), head.bytes + 1,
        raw.baseAddress!.advanced(by: 8 + n).assumingMemoryBound(to: UInt8.self), data.count - 8 - n,
        nil, COMPRESSION_LZFSE)
    }
    guard count == head.bytes else { return nil }
    (self.head, self.buffer) = (head, buffer)
  }

  func valid(_ name: String, stride: Int, count: Int? = nil) -> Bool {
    guard let span = head.table[name], span.count == 2,
      span[0] >= 0, span[0] % 4 == 0, span[0] <= head.bytes,
      (0...((head.bytes - span[0]) / stride)).contains(span[1]) else { return false }
    return count == nil || span[1] == count
  }

  func indices(_ name: String, _ count: Int, vertices: Int) -> Bool {
    guard valid(name, stride: 2, count: count), let span = head.table[name] else { return false }
    let start = buffer.contents().advanced(by: span[0]).assumingMemoryBound(to: UInt16.self)
    return UnsafeBufferPointer(start: start, count: count).allSatisfy { Int($0) < vertices }
  }
}

/// The plants all maps share: seven trees and bushes at three levels of work, and four tufts of grass.
final class Plants {
  struct Kind: Decodable { let base, strokes: Int, solid: [Int], clusters: [[Float]] }
  private struct Head: GroveHeader { let kinds: [Kind], blades, bytes: Int, table: [String: [Int]] }
  let kinds: [Kind], blades: Int, buffer: MTLBuffer, hearts: [[SIMD4<Float>]]
  fileprivate let grassVertices, grassIndices, leafVertices: [Int]
  fileprivate let leafIndices: [[Int]]
  static func shared(_ device: MTLDevice) -> Plants? { Grove.cache(device).plants }

  fileprivate init?(_ device: MTLDevice, root: URL) {
    guard let pack = GrovePacket<Head>("plants", device, root: root), (7...9362).contains(pack.head.blades),
      (1...32).contains(pack.head.kinds.count) else { return nil }
    let corners = pack.head.blades * 7
    for i in 0..<4 {
      guard pack.valid("tv\(i)", stride: 48, count: corners) else { return nil }
    }
    for (level, triangles) in [5, 3, 1].enumerated() {
      guard pack.indices("ti\(level)", pack.head.blades * triangles * 3, vertices: corners) else { return nil }
    }
    for (i, kind) in pack.head.kinds.enumerated() {
      guard (0...65535).contains(kind.base), (1...9362).contains(kind.strokes),
        kind.solid.count == 3, kind.solid.allSatisfy({ (0...2_000_000).contains($0) && $0 % 3 == 0 }),
        kind.clusters.count <= 7, kind.clusters.allSatisfy({ $0.count >= 4 }) else { return nil }
      let vertices = kind.base + 7 * kind.strokes
      guard vertices <= 65536, pack.valid("lv\(i)", stride: 16, count: vertices) else { return nil }
      for (level, triangles) in [5, 4, 2].enumerated() {
        let count = kind.solid[level] + kind.strokes * triangles * 3
        let indices = "li\(i)" + ["a", "b", "c"][level]
        guard pack.indices(indices, count, vertices: vertices) else { return nil }
      }
    }
    (kinds, blades, buffer) = (pack.head.kinds, pack.head.blades, pack.buffer)
    func at(_ name: String) -> Int { pack.head.table[name]![0] }
    grassVertices = (0..<4).map { at("tv\($0)") }
    grassIndices = (0..<3).map { at("ti\($0)") }
    leafVertices = kinds.indices.map { at("lv\($0)") }
    leafIndices = kinds.indices.map { kind in ["a", "b", "c"].map { at("li\(kind)" + $0) } }
    hearts = kinds.map { k in (0..<7).map { $0 < k.clusters.count ? SIMD4(k.clusters[$0][0], k.clusters[$0][1], k.clusters[$0][2], k.clusters[$0][3]) : .zero } }
  }
}

/// Painted grass, ground and trees of one outdoor map.
final class Grove {
  private struct Head: GroveHeader {
    let bytes: Int
    let x0, z0: Float
    let w, h: Int
    let ground, gone, leafy: [Int], stones: [Int]?, soil: Bool?
    let cells, place: [[Float]]
    let table: [String: [Int]]
  }
  private struct Cell { let kind: Int, x, z: Float, first, count: Int, low, high: Float }
  private struct Tree { let kind, palette: Int, at: V4, give: Float }
  // Keep a box for the whole map and smaller runs of consecutive
  // grass cells. A surviving run uses the original per-cell tests and
  // order, so coverage, density feedback and the flip are unchanged.
  private struct Bounds {
    private var low = SIMD3<Float>(repeating: .infinity)
    private var high = SIMD3<Float>(repeating: -.infinity)
    mutating func add(_ x: Float, _ z: Float, _ from: Float, _ to: Float, _ radius: Float) {
      low = simd_min(low, SIMD3(x - radius, min(from, to), z - radius))
      high = simd_max(high, SIMD3(x + radius, max(from, to), z + radius))
    }
    func visible(_ planes: [V4], _ offset: V2) -> Bool {
      for p in planes {
        let x = (p.x < 0 ? low.x : high.x) + offset.x
        let z = (p.z < 0 ? low.z : high.z) + offset.y
        let y = p.y < 0 ? low.y : high.y
        // Conservative margin for the change in floating point order.
        if p.x * x + p.z * z + p.y * y + p.w < -0.01 { return false }
      }
      return true
    }
  }
  private let extent: Bounds
  private let patches: [(bounds: Bounds, cells: Range<Int>)]
  private struct Seat { var at, rect, more: V4 }
  let ground, gone, leafy, stones: Set<Int>
  /// False where most of the land is sand or rock: that keeps its own surface.
  let soil: Bool
  private let plants: Plants, buffer: MTLBuffer, rooted: MTLBuffer, table: [String: [Int]]
  private let cells: [Cell], trees: [Tree], field: MTLTexture, rect: V4, size: (Int, Int)
  private let treesByKind: [[UInt16]]
  /// Crowns in the map's own tiles: x z, reach, 1 for a blossom tree.
  let crowns: [SIMD4<Float>]
  // Only the game thread touches the cache. The worker borrows the immutable
  // plants and root, and publishes back to this particular cache on main.
  fileprivate final class Cache {
    let root: URL, device: MTLDevice
    lazy var plants = Plants(device, root: root)
    lazy var available: Set<String> = {
      guard let data = try? Packs.data(root.appendingPathComponent("grove/maps.json")),
        let keys = try? JSONDecoder().decode([String].self, from: data) else { return [] }
      return Set(keys)
    }()
    var kept = [String: Grove?](), order = [String]()
    final class Request {
      let done = DispatchGroup()
      var result: Grove?  // Written once on the worker, read only after done.
    }
    var asked = [String: Request](), around: Int32?

    init(_ device: MTLDevice, root: URL) { (self.device, self.root) = (device, root) }

    func remember(_ grove: Grove?, for key: String) {
      if key == Grove.name(Region.route) { grove?.alignRouteGrass() }
      kept[key] = .some(grove)
      order.append(key)
      if order.count > 14 { kept[order.removeFirst()] = nil }
    }
  }
  private static var current: Cache?
  fileprivate static func cache(_ device: MTLDevice) -> Cache {
    let root = content
    if let current, current.root == root, current.device === device { return current }
    let next = Cache(device, root: root)
    current = next
    return next
  }
  #if EMERALD_PACKAGE
  static func resetSession() { current = nil }
  #endif
  /// How much sun a cloud takes.
  static let cloud: Float = 0.46
  // Horizon-only layers have extra high bits. Never paint a second full grove on them.
  static func name(_ key: Int32) -> String { "\(key & 255).\(key >> 8)" }
  static func residentTown(_ device: MTLDevice) -> Grove? {
    cache(device).kept["town"] ?? nil
  }
  static func named(_ key: String, _ device: MTLDevice) -> Grove? {
    let cache = Self.cache(device)
    guard cache.available.contains(key) else { return nil }
    if let known = cache.kept[key] {
      if cache.order.last != key { cache.order.removeAll { $0 == key }; cache.order.append(key) }
      return known
    }
    // A worker can finish before its main-queue notification runs.
    // Use the result only after completion. Removing the request also
    // cancels work that has yet to start.
    if let load = cache.asked.removeValue(forKey: key),
      load.done.wait(timeout: .now()) == .success, let grove = load.result
    {
      cache.remember(grove, for: key)
      return grove
    }
    let made = cache.plants.flatMap { Grove(key, device, root: cache.root, plants: $0) }
    if made == nil, FileManager.default.fileExists(atPath: cache.root.appendingPathComponent("grove/\(key).bin").path) {
      NSLog("Grove: %@ is there but cannot be read", key)
    }
    cache.remember(made, for: key)
    return made
  }
  private static let ahead = DispatchQueue(label: "grove.ahead", qos: .utility)
  /// Start with the visible maps, then read one crossing farther out.
  static func expect(_ id: Int32, _ device: MTLDevice) {
    let cache = Self.cache(device)
    guard id != cache.around, let plants = cache.plants else { return }
    cache.around = id
    let near = RegionStream.links(id).map(\.id), far = near.flatMap { RegionStream.links($0).map(\.id) }
    request([id] + near + far, cache, plants, visible: 1 + near.count)
  }
  /// At a warp the next visible set includes the destination itself.
  static func expectWarp(_ id: Int32, _ device: MTLDevice) {
    let cache = Self.cache(device)
    guard let plants = cache.plants else { return }
    request([id] + RegionStream.links(id).map(\.id), cache, plants)
  }
  private static func request(_ maps: [Int32], _ cache: Cache, _ plants: Plants, visible: Int = 0) {
    let device = cache.device
    for (index, map) in maps.prefix(8).enumerated() {
      let key = map == Region.town ? "town" : name(map)
      guard cache.available.contains(key), cache.kept[key] == nil, cache.asked[key] == nil else { continue }
      let load = Cache.Request()
      cache.asked[key] = load
      // Only the current scene and its direct connections draw this frame.
      let priority: DispatchQoS = index < visible ? .userInitiated : .utility
      ahead.async(group: load.done, qos: priority, flags: .enforceQoS) {
        [weak cache, weak load, root = cache.root] in
        guard cache != nil, let load else { return }
        load.result = Grove(key, device, root: root, plants: plants)
      }
      load.done.notify(queue: .main) { [weak cache, weak load] in
        guard let cache, let load, cache.asked[key] === load else { return }
        cache.asked[key] = nil
        if let grove = load.result, cache.kept[key] == nil { cache.remember(grove, for: key) }
      }
    }
  }
  private init?(_ key: String, _ device: MTLDevice, root: URL, plants: Plants) {
    guard let pack = GrovePacket<Head>(key, device, root: root) else { return nil }
    let head = pack.head
    guard (1...4096).contains(head.w), (1...4096).contains(head.h), head.place.count <= 65536,
      pack.valid("land", stride: 2, count: 2 * head.w * head.h),
      pack.valid("push", stride: 2, count: 28 * head.place.count),
      pack.valid("tufts", stride: 24), let tufts = head.table["tufts"]?.last else { return nil }
    for i in 0..<3 {
      guard pack.valid("field\(i)", stride: 1, count: 4 * head.w * head.h) else { return nil }
    }
    for row in head.cells {
      guard row.count == 7, let kind = Int(exactly: row[0]), (0..<4).contains(kind),
        let first = Int(exactly: row[3]), let count = Int(exactly: row[4]),
        first >= 0, count > 0, first <= tufts, count <= tufts - first else { return nil }
    }
    for row in head.place {
      guard row.count == 7, let kind = Int(exactly: row[0]), plants.kinds.indices.contains(kind),
        let palette = Int(exactly: row[1]), (0..<5).contains(palette), row[5] > 0 else { return nil }
    }
    (self.plants, buffer, table) = (plants, pack.buffer, head.table)
    (ground, gone, leafy, stones) = (Set(head.ground), Set(head.gone), Set(head.leafy), Set(head.stones ?? []))
    soil = head.soil ?? true
    rect = V4(head.x0, head.z0, Float(head.w) / 8, Float(head.h) / 8)
    cells = head.cells.map {
      Cell(kind: Int($0[0]), x: $0[1], z: $0[2], first: Int($0[3]), count: Int($0[4]), low: $0[5], high: $0[6])
    }
    trees = head.place.map { Tree(kind: Int($0[0]), palette: Int($0[1]), at: V4($0[2], $0[3], $0[4], $0[5]), give: $0[6]) }
    var area = Bounds()
    var runs = [(Bounds, Range<Int>)]()
    for start in stride(from: 0, to: cells.count, by: 12) {
      let range = start..<min(cells.count, start + 12)
      var run = Bounds()
      for c in cells[range] {
        area.add(c.x, c.z, c.low, c.high, 2.7)
        run.add(c.x, c.z, c.low, c.high, 2.7)
      }
      runs.append((run, range))
    }
    patches = runs
    crowns = trees.filter { $0.kind < 5 }.map { V4($0.at.x, $0.at.z, $0.at.w, $0.palette == 1 ? 1 : 0) }
    size = (head.w, head.h)
    // One tree: place and size, seven clusters, palette.
    let push = (buffer.contents() + head.table["push"]![0]).assumingMemoryBound(to: Float16.self)
    var rows = [V4]()
    // Preserve the packet order within each kind. These indices already
    // address the vertex buffer, so neither pass needs to rescan the map.
    var byKind = [[UInt16]](repeating: [], count: plants.kinds.count)
    for (n, t) in trees.enumerated() {
      byKind[t.kind].append(UInt16(n))
      let p = t.at
      area.add(p.x, p.z, p.y, p.y + 5.2 * p.w, 3.4 * abs(p.w))
      rows.append(t.at)
      for m in 0..<7 { let p = push + 28 * n + 4 * m; rows.append(V4(Float(p[0]), Float(p[1]), Float(p[2]), Float(p[3]))) }
      rows.append(V4(t.kind < 5 ? Float(t.palette) : 5, t.give, 0, 0))
    }
    extent = area
    treesByKind = byKind
    let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: head.w, height: head.h, mipmapped: false)
    d.textureType = .type2DArray
    d.arrayLength = 3
    guard let rooted = device.makeBuffer(bytes: rows + [.zero], length: 16 * (rows.count + 1)), let t = device.makeTexture(descriptor: d) else { return nil }
    self.rooted = rooted
    for i in 0..<3 {
      t.replace(region: MTLRegionMake2D(0, 0, head.w, head.h), mipmapLevel: 0, slice: i,
        withBytes: buffer.contents() + head.table["field\(i)"]![0], bytesPerRow: head.w * 4, bytesPerImage: head.w * head.h * 4)
    }
    field = t
  }
  // The first route's painted patches cut across some tile edges. Match both
  // the ground and the blade roots once on the game thread, before drawing.
  private func alignRouteGrass() {
    var grass = [UInt8](repeating: 0, count: 400)
    guard route101Grass(&grass) else { return }
    func shade(_ x: Float, _ z: Float) -> UInt8? {
      guard x >= -0.5, x < 19.5, z >= -0.5, z < 19.5 else { return nil }
      return grass[Int(z + 0.5) * 20 + Int(x + 0.5)]
    }
    let soil = buffer.contents() + table["field0"]![0]
    for j in 0..<size.1 {
      let z = rect.y + (Float(j) + 0.5) / 8
      for i in 0..<size.0 {
        if let value = shade(rect.x + (Float(i) + 0.5) / 8, z) {
          soil.storeBytes(of: value, toByteOffset: 4 * (j * size.0 + i) + 2, as: UInt8.self)
        }
      }
    }
    field.replace(region: MTLRegionMake2D(0, 0, size.0, size.1), mipmapLevel: 0, slice: 0,
      withBytes: soil, bytesPerRow: size.0 * 4, bytesPerImage: size.0 * size.1 * 4)
    // SlimTuft.at.xz is in 1/256 tiles and form.z selects the tall palette.
    let span = table["tufts"]!
    for i in 0..<span[1] {
      let tuft = buffer.contents() + span[0] + i * 24
      let x = rect.x + Float(tuft.load(as: UInt16.self)) / 256
      let z = rect.y + Float(tuft.load(fromByteOffset: 4, as: UInt16.self)) / 256
      if let value = shade(x, z) { tuft.storeBytes(of: value, toByteOffset: 10, as: UInt8.self) }
    }
  }

  /// Green blades of a map that has new ones. Ash, reeds and dry stalks stay.
  static func replacesGrass(_ chunk: RegionChunk, in mesh: MTLBuffer) -> Bool {
    let (material, start, vertex, count) = (chunk.material, chunk.start, chunk.vertex, chunk.count)
    guard material == 6, count > 0, start >= 0, start <= mesh.length, count <= (mesh.length - start) / 4,
      vertex >= 0, vertex < start else { return false }
    let index = (mesh.contents() + start).assumingMemoryBound(to: UInt32.self), n = min(count, 60)
    var green = 0
    for i in 0..<n {
      let point = Int(index[i * (count / n)])
      guard point < (start - vertex) / 20 else { return false }
      let c = (mesh.contents() + vertex + 20 * point + 14).assumingMemoryBound(to: UInt8.self), g = Float(c[1])
      if g > 1.02 * Float(c[0]), g > 1.3 * Float(c[2]) { green += 1 }
    }
    return green * 2 > n
  }
  /// Height of the ground and of the grass on it, in the map's own tiles.
  func land(_ p: SIMD2<Float>) -> (y: Float, grass: Float) {
    let i = Int((p.x - rect.x) * 8), j = Int((p.y - rect.y) * 8)
    guard i >= 0, j >= 0, i < size.0, j < size.1 else { return (0, 0) }
    let a = (buffer.contents() + table["land"]![0]).assumingMemoryBound(to: Float16.self) + 2 * (j * size.0 + i)
    return (Float(a[0]), Float(a[1]))
  }
  final class Brush {
    struct Set { let soil, tuft, tuftCast, leaf, openLeaf, leafCast: MTLRenderPipelineState }
    /// usual, for maps that dissolve, and while the cartridge picture turns over
    let plain, veiled: Set, mote: MTLRenderPipelineState
    private(set) var flip: Set?
    // The same 10 MiB at every location. A single 512² lattice plus six
    // 256² sheets (one reshaped into 128×512 along the grass direction).
    private static let side = 512
    private let grain: MTLBuffer?
    private let paint: MTLComputePipelineState?
    private var anchor = V2.zero
    private struct Patch {
      var leaf, fleck, gravel, cobble, grass, detail: V2
      init(_ p: V2) {
        func tile(_ v: V2) -> V2 { V2(floor(v.x), floor(v.y)) - 128 }
        let blade = V2(0.86 * p.x - 0.51 * p.y, 0.51 * p.x + 0.86 * p.y)
        grass = tile(blade * V2(4, 17)) + V2(64, -128)
        let crown = V2(p.x, 1.75 - 0.72 * p.y) * 6.2
        leaf = tile(V2(0.8 * crown.x - 0.6 * crown.y, (0.6 * crown.x + 0.8 * crown.y) * 1.7))
        fleck = tile(p * V2(1.9, 2.7))
        gravel = tile(p * 7)
        cobble = tile(p * 2.6)
        detail = tile(p * V2(7.5, 6) + 5)
      }
    }
    private var patch = Patch(.zero)

    // Queue an initial table before anything can sample it. If allocation
    // or encoding fails we specialize the shader for procedural paint.
    private static func pigments(_ queue: MTLCommandQueue, _ lib: MTLLibrary)
      -> (MTLBuffer?, MTLComputePipelineState?)
    {
      let device = queue.device
      let cells = side * side + 6 * (side / 2) * (side / 2)
      guard let function = lib.makeFunction(name: "grovePigments"),
        let state = try? device.makeComputePipelineState(function: function),
        let table = device.makeBuffer(length: cells * 16, options: .storageModePrivate),
        let command = queue.makeCommandBuffer(),
        let encoder = command.makeComputeCommandEncoder()
      else { return (nil, nil) }
      populate(encoder, state, table, Patch(.zero))
      command.commit()
      return (table, state)
    }

    // A miss is exact. Only move the patch after ten tiles, enough to keep
    // the work away from the frame loop during short walks and reversals.
    func follow(_ at: V2, _ cb: MTLCommandBuffer) {
      guard let grain, let paint else { return }
      if simd_distance_squared(at, anchor) < 100 { return }
      guard let encoder = cb.makeComputeCommandEncoder() else { return }
      anchor = at
      patch = Patch(at)
      Self.populate(encoder, paint, grain, patch)
    }

    private static func populate(
      _ encoder: MTLComputeCommandEncoder, _ paint: MTLComputePipelineState,
      _ grain: MTLBuffer, _ patch: Patch
    ) {
      var patch = patch
      encoder.setComputePipelineState(paint)
      encoder.setBuffer(grain, offset: 0, index: 0)
      encoder.setBytes(&patch, length: MemoryLayout<Patch>.stride, index: 1)
      encoder.dispatchThreadgroups(
        MTLSize(width: Self.side / 16, height: Self.side / 16, depth: 1),
        threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
      encoder.endEncoding()
    }

    func bindPigments(_ enc: MTLRenderCommandEncoder) {
      if let grain { enc.setFragmentBuffer(grain, offset: 0, index: 16) }
      enc.setFragmentBytes(&patch, length: MemoryLayout<Patch>.stride, index: 17)
    }

    init(_ queue: MTLCommandQueue, _ lib: MTLLibrary, samples: Int, shadow: MTLPixelFormat) throws {
      let device = queue.device
      (grain, paint) = Self.pigments(queue, lib)
      let span = grain == nil ? UInt32(0) : UInt32(Self.side)
      func make(_ v: String, _ f: String?, open: Bool = false, veil: Bool = false) throws -> MTLRenderPipelineState {
        let p = MTLRenderPipelineDescriptor()
        var (open, veil) = (open, veil)
        let c = MTLFunctionConstantValues()
        c.setConstantValue(&open, type: .bool, index: 0)
        c.setConstantValue(&veil, type: .bool, index: 2)
        var width = span
        c.setConstantValue(&width, type: .uint, index: 5)
        p.vertexFunction = try lib.makeFunction(name: v, constantValues: c)
        if let f {
          p.fragmentFunction = try lib.makeFunction(name: f, constantValues: c)
          p.colorAttachments[0].pixelFormat = .bgra8Unorm_srgb
          p.rasterSampleCount = samples
          p.depthAttachmentPixelFormat = .depth32Float
        } else { p.depthAttachmentPixelFormat = shadow }
        return try device.makeRenderPipelineState(descriptor: p)
      }
      func set(_ g: String, veil: Bool) throws -> Set {
        try Set(soil: make(g + "SoilVertex", g + "Soil", veil: veil), tuft: make(g + "Tuft", g + "Plain", veil: veil),
          tuftCast: make(g + "TuftCast", nil), leaf: make(g + "Leaf", g + "Paint", veil: veil),
          openLeaf: make(g + "Leaf", g + "Paint", open: true, veil: veil), leafCast: make(g + "LeafCast", nil))
      }
      plain = try set("grove", veil: false)
      veiled = try set("grove", veil: true)
      mote = try make("groveMote", "grovePlain")
      DispatchQueue.global(qos: .userInitiated).async { [weak self] in
        do {
          let made = try set("tGrove", veil: true)
          DispatchQueue.main.async { self?.flip = made }
        } catch { NSLog("Grove: %@", String(describing: error)) }
      }
    }
  }
  static var drawn = (grass: 0, trees: 0, cast: 0, draws: 0), last = (grass: 0, trees: 0, cast: 0, draws: 0)
  /// Most triangles in a picture and in its shadows. A denser place gets fewer and larger strokes until it fits.
  static var budget: (view: Float, cast: Float) = (950_000, 280_000)
  private static var share: Float = 1, castShare: Float = 1
  /// Once a picture, before anything is drawn.
  static func settle() {
    last = drawn
    drawn = (0, 0, 0, 0)
    func ease(_ share: inout Float, _ now: Int, _ most: Float) {
      guard now > 0 else { return }
      let fit = min(1, max(0.15, share * most / Float(now)))
      if fit < share || fit > share * 1.04 { share += (fit - share) * (fit < share ? 0.25 : 0.04) }
    }
    ease(&share, last.grass + last.trees, budget.view)
    ease(&castShare, last.cast, budget.cast)
  }

  /// The seat of this map, for the ground that follows and for draw().
  func seat(_ enc: MTLRenderCommandEncoder, _ offset: SIMD2<Float>, veil: Float, cut: Bool, sun: MTLTexture) {
    var s = Seat(at: V4(offset.x, offset.y, veil, cut ? 1 : 0), rect: rect, more: V4(0, 0, Self.share, 0))
    enc.setFragmentBytes(&s, length: 48, index: 6)
    enc.setFragmentTexture(sun, index: 3)
    enc.setFragmentTexture(field, index: 5)
  }
  /// Buffers 0, 1, 4, 5 and 6, vertex texture 3. The frame stays bound at 2.
  func draw(_ enc: MTLRenderCommandEncoder, _ brush: Brush.Set, offset: SIMD2<Float>, veil: Float, flip: Transform?, eye: SIMD3<Float>, player: SIMD2<Float>, planes: [SIMD4<Float>],
    sun: MTLTexture, casting: Bool, clipZ: ClosedRange<Float>)
  {
    guard extent.visible(planes, offset) else { return }
    func out(_ x: Float, _ low: Float, _ high: Float, _ z: Float, _ r: Float) -> Bool {
      for p in planes {
        let middle: Float = p.x * x + p.z * z + p.w
        let reach: Float = (abs(p.x) + abs(p.z)) * r + max(p.y * low, p.y * high)
        if middle + reach < 0 { return true }
      }
      return false
    }
    func smooth(_ a: Float, _ b: Float, _ v: Float) -> Float { let t = min(1, max(0, (v - a) / (b - a))); return t * t * (3 - 2 * t) }
    // The same curves as in Grove.metal: fewer and larger strokes with the distance, never a jump.
    func keep(_ q: Float) -> Float { Self.share * (1 + (0.55 - 1) * smooth(13, 24, q) + (0.24 - 0.55) * smooth(24, 38, q)) }
    func crownKeep(_ q: Float) -> Float {
      min(1, max(0.03, Self.share * (1 + (0.62 - 1) * smooth(8, 15, q) + (0.20 - 0.62) * smooth(16, 27, q) + (0.07 - 0.20) * smooth(27, 42, q))))
    }
    var s = Seat(at: V4(offset.x, offset.y, veil, 0), rect: rect, more: V4(0, 0, Self.share, 0))
    enc.setVertexBytes(&s, length: 48, index: 6)
    if !casting { enc.setVertexTexture(sun, index: 3) }
    enc.setRenderPipelineState(casting ? brush.tuftCast : brush.tuft)
    enc.setVertexBuffer(buffer, offset: table["tufts"]![0], index: 1)
    flip?.loose(enc)
    var kind = -1
    let from = V2(eye.x, eye.z) - offset  // near things first, they hide the rest
    // A long route can span thousands of patches. Cull first, then use the
    // same stable front-to-back order among the patches that can contribute.
    var visible = [Cell]()
    for patch in patches where patch.bounds.visible(planes, offset) {
      for c in cells[patch.cells] {
        let x = c.x + offset.x
        let z = c.z + offset.y
        if out(x, c.low, c.high, z, 2.7) { continue }
        if casting && simd_length(V2(x, z) - player) > 13 { continue }
        visible.append(c)
      }
    }
    if !casting {
      visible.sort {
        simd_distance_squared(V2($0.x, $0.z), from) < simd_distance_squared(V2($1.x, $1.z), from)
      }
    }
    for c in visible {
      let x = c.x + offset.x, z = c.z + offset.y
      if kind != c.kind {
        kind = c.kind
        enc.setVertexBuffer(plants.buffer, offset: plants.grassVertices[kind], index: 0)
      }
      // five, three or one triangle a stroke
      let near = max(0, simd_length(eye - V3(x, 0, z)) - 3.2), level = casting ? 2 : near < 13 || flip != nil ? 0 : near < 25 ? 1 : 2, each = [5, 3, 1][level]
      let strokes = casting ? max(3, Int((7 * Self.castShare).rounded())) : max(1, min(plants.blades, Int((Float(plants.blades) * keep(near)).rounded(.up))))
      enc.drawIndexedPrimitives(type: .triangle, indexCount: strokes * each * 3, indexType: .uint16, indexBuffer: plants.buffer,
        indexBufferOffset: plants.grassIndices[level], instanceCount: c.count, baseVertex: 0,
        baseInstance: c.first)
      if casting { Self.drawn.cast += strokes * each * c.count } else { Self.drawn.grass += strokes * each * c.count }
      Self.drawn.draws += 1
    }
    enc.setVertexBuffer(rooted, offset: 0, index: 1)
    for (k, plant) in plants.kinds.enumerated() {
      var lists = [[UInt16]](repeating: [], count: 6), most = [Float](repeating: 0, count: 6)  // near, middle, far; the same for crowns that may open
      for id in treesByKind[k] {
        let t = trees[Int(id)]
        let p = V4(t.at.x + offset.x, t.at.y, t.at.z + offset.y, t.at.w)
        if !clipZ.contains(p.z) || out(p.x, t.at.y, t.at.y + 5.2 * p.w, p.z, 3.4 * p.w) { continue }
        if casting {
          lists[2].append(id)
          continue
        }
        let q = simd_length(eye - V3(p.x, 1, p.z))
        let level =
          (q < 12 || flip != nil ? 0 : q < 23 ? 1 : 2)
          + (simd_length(V2(p.x, p.z) - player) < 12 ? 3 : 0)
        lists[level].append(id)
        most[level] = max(most[level], crownKeep(q))
      }
      if lists.allSatisfy(\.isEmpty) { continue }
      enc.setVertexBuffer(plants.buffer, offset: plants.leafVertices[k], index: 0)
      enc.setVertexBytes(plants.hearts[k], length: 112, index: 4)
      s.more = V4(Float(plant.base), Float(plant.strokes), Self.share, 0.05 * Self.castShare)
      enc.setVertexBytes(&s, length: 48, index: 6)
      for (n, list) in lists.enumerated() where !list.isEmpty {
        let level = n % 3, each = [5, 4, 2][level], solid = plant.solid[level]
        enc.setRenderPipelineState(casting ? brush.leafCast : n > 2 ? brush.openLeaf : brush.leaf)
        let leaves = min(plant.strokes, Int((Float(plant.strokes) * (casting ? 0.05 * Self.castShare : most[n])).rounded(.up)))
        let count = solid + leaves * each * 3
        let batch = flip == nil ? 2000 : 1  // each stands up from its own drawing
        for start in stride(from: 0, to: list.count, by: batch) {
          let part = list[start..<min(list.count, start + batch)]
          if let flip {
            let p = trees[Int(part[start])].at
            let at = V2(p.x, p.z) + offset
            flip.tag(enc, mesh: plants.buffer, vertex: 0, start: 0, count: 0, at: at, radius: 2.4 * p.w, shift: at, whole: true, land: false)
          }
          part.withUnsafeBytes { bytes in
            enc.setVertexBytes(bytes.baseAddress!, length: bytes.count, index: 5)
          }
          enc.drawIndexedPrimitives(type: .triangle, indexCount: count, indexType: .uint16, indexBuffer: plants.buffer,
            indexBufferOffset: plants.leafIndices[k][level], instanceCount: part.count)
          if casting { Self.drawn.cast += count / 3 * part.count } else { Self.drawn.trees += count / 3 * part.count }
          Self.drawn.draws += 1
        }
      }
    }
  }
}
