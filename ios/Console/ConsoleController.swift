import UIKit
import SwiftUI
import PlatformKit

/// Composition and lifecycle only. Keep all game views in the selected package.
@MainActor public final class ConsoleController: UIViewController {
  private let registered: [String: GamePackage.Type]
  private let downloads: [String: PackDownload]
  private var available: [String: URL] = [:]
  private var unavailable: [String: String] = [:]
  private var current: String?
  private var playing: UIViewController?
  private weak var frozenFrame: UIView?
  func finishReturn() {
    frozenFrame?.removeFromSuperview()
    frozenFrame = nil
  }

  // Reading another game's preview must never open or resume its emulator.
  // Check the selection again after asynchronous validation to avoid showing
  // retired artwork if the user changes it while browsing.
  func previewArtwork(_ item: Cartridge) async {
    let revision = item.digest
    guard !inspected.contains(revision), let package = registered[revision] else { return }
    let storage = Library.directory
    let job = Task.detached(priority: .utility) {
      try InstalledContent.validatedRoot(for: revision, storage: storage) {
        try package.validate($0)
      }
    }
    guard let root = try? await job.value, !Task.isCancelled, !inspected.contains(revision),
      (try? InstalledContent.root(for: revision, storage: storage)) == root
    else { return }
    Library.projections[revision] = package.projectionURL(in: root)
  }
  private var session: GameSession? { playing as? GameSession }
  private var started = false
  private var inspected = Set<String>()

  public init(packages: [GamePackage.Type], downloads: [String: PackDownload] = [:]) {
    self.downloads = downloads
    registered = Dictionary(uniqueKeysWithValues: packages.map { ($0.revision, $0) })
    super.init(nibName: nil, bundle: nil)
    Library.recognizes = { [registered] in registered[$0] != nil }
    Library.projections = [:]
    Library.label = { [weak self] key in
      guard let self, available[key] != nil else { return nil }
      return registered[key]?.label
    }
  }

  private func bind(_ revision: String, root: URL?) {
    inspected.insert(revision)
    available[revision] = root
    unavailable[revision] = nil
    Library.projections[revision] = root.flatMap { registered[revision]?.projectionURL(in: $0) }
  }

  func manage(_ item: Cartridge, from shelf: UIViewController, imported: Bool, refreshed: @escaping (Bool) -> Void) {
    let id = item.digest
    guard shelf.presentedViewController == nil else { return }
    let package = registered[id]
    let page = Enhancements(
      item: item, package: package, stage: (shelf as? HoloShelf)?.stage,
      store: ContentStore(storage: Library.directory, assemble: package?.artworkAssembly),
      download: downloads[id],
      imported: imported, runningGame: current == item.slot,
      initialRoot: available[id], validationError: unavailable[id],
      play: { [weak shelf] in
        guard let shelf, let sheet = shelf.presentedViewController else { return }
        sheet.dismiss(animated: true) {
          if let holo = shelf as? HoloShelf { holo.launchFromImport(item) }
          else { (shelf as? Shelf)?.launchFromImport(item) }
        }
      },
      beforeChange: { [weak self] in
        guard let self else { throw SaveBackup.Failure.busy }
        if current == item.slot {
          try stop()
          refreshed(true)
        }
      }, changed: { [weak self] root in
        self?.bind(id, root: root)
        refreshed(false)
      })
    let sheet = EnhancementSheet(rootView: page)
    sheet.modalPresentationStyle = .fullScreen
    sheet.overrideUserInterfaceStyle = .dark
    shelf.present(sheet, animated: true)
  }

  required init?(coder: NSCoder) { fatalError() }
  public override var prefersHomeIndicatorAutoHidden: Bool { true }
  public override var preferredScreenEdgesDeferringSystemGestures: UIRectEdge { [.bottom, .left, .right] }

  public override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    guard !started else { return }
    started = true
    Task(priority: .utility) { await AppUpdates.shared.check() }
    view.backgroundColor = UIColor(red: 0.075, green: 0.055, blue: 0.125, alpha: 1)
    do {
      let games = try Library.entries()
      let preferred = UserDefaults.standard.string(forKey: "current")
      if let game = games.first(where: { $0.slot == preferred }) ?? games.first {
        try start(game)
      } else { showLibrary() }
    } catch { report(error) }
  }

  private func stop() throws {
    try session?.endSession()
    playing?.willMove(toParent: nil)
    playing?.view.removeFromSuperview()
    playing?.removeFromParent()
    playing = nil
    current = nil
  }

  private func start(_ item: Cartridge) throws {
    finishReturn()
    if item.slot == current { session?.resume(); return }
    guard Library.identify(try Data(contentsOf: item.url, options: .mappedIfSafe)) == item.digest
    else { throw Library.Failure.unsupported }
    try stop()
    // Opening one cartridge must never wait on a different title's assets.
    // The shelf has no active session while a selected package is inspected.
    let revision = item.digest
    guard let package = registered[revision], !inspected.contains(revision) else {
      try mount(item)
      return
    }
    let storage = Library.directory
    let store = ContentStore(storage: storage, assemble: package.artworkAssembly)
    let spinner = UIActivityIndicatorView(style: .large)
    spinner.color = .systemMint
    spinner.center = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
    spinner.autoresizingMask = [.flexibleLeftMargin, .flexibleRightMargin, .flexibleTopMargin, .flexibleBottomMargin]
    view.addSubview(spinner)
    spinner.startAnimating()
    Task {
      defer { spinner.removeFromSuperview() }
      do {
        let root = try await Task.detached {
          do {
            try store.applyPending(for: revision, enabled: GraphicsUpdates.enabled) {
              try package.validate($0)
            }
          } catch { NSLog("Kept installed graphics: %@", error.localizedDescription) }
          let root = try InstalledContent.validatedRoot(for: revision, storage: storage) {
            try package.validate($0)
          }
          if root != nil {
            do { try ContentStore(storage: storage).pruneRetired(for: revision) }
            catch { NSLog("Retired graphics cleanup deferred: %@", error.localizedDescription) }
          }
          return root
        }.value
        bind(revision, root: root)
        if root != nil, downloads[revision] == nil {
          Task.detached(priority: .utility) {
            await GraphicsUpdates.prepare(revision, store: store) { try package.validate($0) }
          }
        }
      } catch {
        bind(revision, root: nil)
        inspected.remove(revision)
        unavailable[revision] = error.localizedDescription
        NSLog("Inactive enhancement: %@", error.localizedDescription)
      }
      do { try mount(item) } catch { report(error) }
    }
  }

  private func mount(_ item: Cartridge) throws {
    let child: UIViewController
    if let root = available[item.digest], let package = registered[item.digest] {
      #if DEBUG && targetEnvironment(simulator)
        var item = item
        if CommandLine.arguments.contains("-UITest"), CommandLine.arguments.contains("-Study"),
          Library.directory != URL.applicationSupportDirectory { item.study = true }
      #endif
      // Finish an interrupted restore first, since it replaces the same files.
      try Library.recover(item)
      try PlatformKit.Library(directory: Library.directory, adapters: [])
        .discardOutdatedResume(item.slot)
      child = package.makeController(for: item, content: root) { [weak self] in self?.showLibrary() }
    } else {
      try Library.recover(item)
      let library = PlatformKit.Library(directory: Library.directory, adapters: [])
      guard let match = try library.entries().first(where: { $0.id == item.digest }) else {
        throw Library.Failure.unsupported
      }
      let game = try library.open(match, classic: true)
      child = UIHostingController(rootView: Player(session: game) { [weak self] in
        guard let self else { return }
          if let image = self.playing?.view.snapshotView(afterScreenUpdates: false) {
            image.frame = self.view.bounds
            image.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            image.isUserInteractionEnabled = false
            image.accessibilityElementsHidden = true
            self.view.addSubview(image)
            self.frozenFrame = image
          }
          do {
            try self.stop()
            self.showLibrary()
          } catch {
            self.finishReturn()
            self.report(error)
          }
      })
    }
    playing = child
    current = item.slot
    addChild(child)
    child.view.frame = view.bounds
    child.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    view.addSubview(child.view)
    child.didMove(toParent: self)
    UserDefaults.standard.set(item.slot, forKey: "current")
  }

  private func showLibrary() {
    guard presentedViewController == nil else { return }
    do {
      try Shelf.openLibrary(on: self, games: Library.entries(), current: { [weak self] in self?.current },
        stop: { [weak self] in
          guard let self else { throw SaveBackup.Failure.busy }
          try self.stop()
        },
        start: { [weak self] in try self?.start($0) },
        resume: { [weak self] in self?.session?.resume() },
        camera: { [weak self] in self?.playing as? ShelfCamera },
        report: { [weak self] in self?.report($0) })
    } catch { report(error) }
  }
  private func report(_ error: Error) {
    finishReturn()
    let alert = UIAlertController(title: "Library", message: error.localizedDescription, preferredStyle: .alert)
    alert.addAction(UIAlertAction(title: "OK", style: .default) { [weak self] _ in self?.showLibrary() })
    present(alert, animated: true)
  }
}
