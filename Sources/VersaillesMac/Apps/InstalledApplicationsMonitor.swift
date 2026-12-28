import Foundation
import VersaillesRuntime

/// A source of full local application snapshots and live replacements.
public protocol InstalledApplicationScanSourcing: Sendable {
    func scan() async throws -> [InstalledApp]
    func updates() -> AsyncThrowingStream<[InstalledApp], Error>
}

/// Keeps an `InstalledAppsCatalog` current from a folder/Spotlight source.
public actor InstalledApplicationsMonitor {
    private let catalog: InstalledAppsCatalog
    private let source: any InstalledApplicationScanSourcing
    private var updateTask: Task<Void, Never>?
    private var generation: UInt64 = 0
    private var lastRefresh: ContinuousClock.Instant?
    /// A scan failed, so nothing is being watched any more: the next `refresh` looks again.
    private var lookAgain = false
    public private(set) var lastError: String?
    /// Whether a scan has already filled the catalog (agent test mode waits for it before its request).
    public private(set) var hasLoaded = false
    public var isRunning: Bool { updateTask != nil }

    public init(
        catalog: InstalledAppsCatalog,
        source: any InstalledApplicationScanSourcing
    ) {
        self.catalog = catalog
        self.source = source
    }

    public func updates() -> AsyncStream<[InstalledApp]> {
        catalog.updates()
    }

    public func snapshot() -> [InstalledApp] {
        catalog.snapshot()
    }

    public func start() async {
        guard updateTask == nil else { return }
        launch()
        await Task.yield()
    }

    private func launch() {
        lookAgain = false
        generation += 1
        let currentGeneration = generation
        lastError = nil
        updateTask = Task { [source, weak self] in
            let updates = source.updates()
            let outcome: Error?
            do {
                try Task.checkCancellation()
                // Once, at the start: "abre as notas" is known at once, and Spotlight adds the rest when it answers.
                // Not when looking again: the folders alone would replace a list that has more.
                if await self?.hasLoaded == false, let folders = source as? any InstalledApplicationFolderScanning,
                   let quick = try? await folders.scanFoldersOnly(), !quick.isEmpty {
                    await self?.publish(quick, generation: currentGeneration)
                }
                try Task.checkCancellation()
                let initial = try await source.scan()
                await self?.publish(initial, generation: currentGeneration)
                for try await apps in updates {
                    try Task.checkCancellation()
                    await self?.publish(apps, generation: currentGeneration)
                }
                outcome = nil
            } catch is CancellationError {
                outcome = nil
            } catch {
                outcome = error
            }
            await self?.finish(generation: currentGeneration, error: outcome)
        }
    }

    /// Requests a fresh scan (panel opened, or a lookup missed). Rate-limited so a run of
    /// misses cannot keep Spotlight busy; a no-op when the source cannot refresh. After a scan that
    /// failed (Spotlight may refuse to start a query) it starts over.
    public func refresh(minimumInterval: Duration = .seconds(5)) {
        guard updateTask != nil || lookAgain, let source = source as? any InstalledApplicationRefreshing else { return }
        let now = ContinuousClock.now
        if let last = lastRefresh, now - last < minimumInterval { return }
        lastRefresh = now
        if updateTask == nil { launch() } else { source.refresh() }
    }

    public func stop() async {
        generation += 1
        lookAgain = false
        let task = updateTask
        updateTask = nil
        task?.cancel()
        await task?.value
    }

    private func publish(_ apps: [InstalledApp], generation: UInt64) {
        guard generation == self.generation, !Task.isCancelled else { return }
        catalog.replaceApps(apps)
        hasLoaded = true
        lastError = nil
    }

    private func finish(generation: UInt64, error: Error?) {
        guard generation == self.generation else { return }
        lastError = error?.localizedDescription
        lookAgain = error != nil
        updateTask = nil
    }
}
