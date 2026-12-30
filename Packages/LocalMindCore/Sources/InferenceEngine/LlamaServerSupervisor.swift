import Foundation
import Darwin
import CoreDomain

/// Supervises a `llama-server` child process bound to a private UNIX socket.
/// Crash isolation: if Metal aborts, only the subprocess dies; the app keeps its state.
public actor LlamaServerSupervisor {

    public enum State: Sendable, Equatable {
        case stopped
        case starting
        case running
        case failed(String)
    }

    public private(set) var state: State = .stopped
    public private(set) var activeModelID: UUID?
    public private(set) var lastStderr: String = ""

    private var process: Process?
    private var stderrBuffer = ""
    private let socketPath: String
    private let binaryURL: URL
    private let readinessClient: UnixSocketHTTPClient

    public init(binaryURL: URL, socketPath: String) {
        self.binaryURL = binaryURL
        self.socketPath = socketPath
        self.readinessClient = UnixSocketHTTPClient(socketPath: socketPath)
    }

    private var pidFileURL: URL {
        URL(fileURLWithPath: socketPath + ".pid")
    }

    public func start(model: LocalModel, profile: HardwareProfile, extraArguments: [String] = []) async throws {
        if state == .running, activeModelID == model.id {
            if let resp = try? await readinessClient.request(method: "GET", path: "/health"),
               resp.statusCode == 200 {
                return
            }
        }
        await stop()
        await reapOrphanedServers()

        state = .starting
        lastStderr = ""

        let fileManager = FileManager.default
        let socketURL = URL(fileURLWithPath: socketPath)
        try fileManager.createDirectory(at: socketURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? fileManager.removeItem(at: socketURL)

        let args = Self.arguments(
            model: model,
            profile: profile,
            socketPath: socketPath,
            extraArguments: extraArguments
        )

        let executableURL = try executableURL(for: model)
        let process = Process()
        process.executableURL = executableURL
        process.currentDirectoryURL = executableURL.deletingLastPathComponent()
        process.arguments = args

        let stderrPipe = Pipe()
        let stdoutPipe = Pipe()
        process.standardError = stderrPipe
        process.standardOutput = stdoutPipe

        stderrPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty, let chunk = String(data: data, encoding: .utf8) else { return }
            Task { await self?.appendStderr(chunk) }
        }
        stdoutPipe.fileHandleForReading.readabilityHandler = { _ = $0.availableData }

        process.terminationHandler = { [weak self] proc in
            Task { await self?.handleTermination(exitCode: proc.terminationStatus) }
        }

        do {
            try process.run()
            try? String(process.processIdentifier).write(to: pidFileURL, atomically: true, encoding: .utf8)
        } catch {
            state = .failed(error.localizedDescription)
            throw EngineError.launchFailed(error.localizedDescription)
        }
        self.process = process

        // Wait for readiness: probe /health until the model is loaded.
        let deadline = Date().addingTimeInterval(120)
        while Date() < deadline {
            if !process.isRunning {
                let detail = lastStderr.isEmpty ? "El proceso terminó inesperadamente" : String(lastStderr.suffix(800))
                state = .failed(detail)
                throw EngineError.launchFailed(detail)
            }
            do {
                let response = try await readinessClient.request(method: "GET", path: "/health")
                if response.statusCode == 200 {
                    state = .running
                    activeModelID = model.id
                    return
                }
            } catch {
                // Socket may not exist yet; keep polling.
            }
            try await Task.sleep(nanoseconds: 400_000_000)
        }
        let failMsg = "Tiempo de espera agotado cargando el modelo."
        await stop()
        state = .failed(failMsg)
        throw EngineError.launchFailed("llama-server no respondió /health en 120 s.")
    }

    public func stop() async {
        defer {
            try? FileManager.default.removeItem(at: pidFileURL)
            try? FileManager.default.removeItem(atPath: socketPath)
        }
        guard let process else {
            state = .stopped
            activeModelID = nil
            return
        }
        let pid = process.processIdentifier
        self.process = nil
        state = .stopped
        activeModelID = nil

        if process.isRunning {
            process.terminate()
            for _ in 0..<15 {
                if !process.isRunning { break }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            if process.isRunning && pid > 0 {
                kill(pid, SIGKILL)
            }
        }
    }

    /// Terminates any stale `llama-server` left over from a previous crashed/force-killed app session
    /// so two models never compete for Metal unified memory or collide on `engine.sock`.
    private func reapOrphanedServers() async {
        // 1. Check recorded PID file first
        if let raw = try? String(contentsOf: pidFileURL, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
           let recordedPID = pid_t(raw), recordedPID > 1 {
            kill(recordedPID, SIGTERM)
            try? await Task.sleep(nanoseconds: 500_000_000)
            if kill(recordedPID, 0) == 0 {
                kill(recordedPID, SIGKILL)
            }
        }
        try? FileManager.default.removeItem(at: pidFileURL)

        // 2. Also terminate any orphaned llama-server bound to our exact socketPath
        let pgrep = Process()
        pgrep.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        pgrep.arguments = ["-f", socketPath]
        let pipe = Pipe()
        pgrep.standardOutput = pipe
        pgrep.standardError = FileHandle.nullDevice
        try? pgrep.run()
        pgrep.waitUntilExit()
        let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let myPID = ProcessInfo.processInfo.processIdentifier
        let pids = out
            .split(whereSeparator: \.isNewline)
            .compactMap { pid_t($0.trimmingCharacters(in: .whitespaces)) }
            .filter { $0 > 1 && $0 != myPID }

        guard !pids.isEmpty else { return }
        for pid in pids { kill(pid, SIGTERM) }
        try? await Task.sleep(nanoseconds: 800_000_000)
        for pid in pids where kill(pid, 0) == 0 {
            kill(pid, SIGKILL)
            try? await Task.sleep(nanoseconds: 300_000_000)
        }
    }

    private func executableURL(for model: LocalModel) throws -> URL {
        guard model.architecture == .minicpm else { return binaryURL }
        let sibling = binaryURL.deletingLastPathComponent().appendingPathComponent("llama-server-next")
        if FileManager.default.isExecutableFile(atPath: sibling.path) { return sibling }
        let homebrew = URL(fileURLWithPath: "/opt/homebrew/bin/llama-server")
        if FileManager.default.isExecutableFile(atPath: homebrew.path) { return homebrew }
        throw EngineError.launchFailed("MiniCPM requiere llama.cpp b12847+ vendorizado como llama-server-next.")
    }

    private func appendStderr(_ chunk: String) {
        stderrBuffer += chunk
        if stderrBuffer.count > 32_000 {
            stderrBuffer = String(stderrBuffer.suffix(32_000))
        }
        lastStderr = stderrBuffer
    }

    private func handleTermination(exitCode: Int32) {
        let detail = lastStderr.isEmpty ? "código \(exitCode)" : String(lastStderr.suffix(800))
        if state == .running || state == .starting {
            state = .failed("llama-server terminó: \(detail)")
        }
        process = nil
        activeModelID = nil
    }

    // MARK: - Launch argument builder

    /// Hardware-adaptive parallel slots (`-np`) so multiple agents can run simultaneously on shared Metal weights
    /// without duplicating model GBs — scaling safely from an 8 GB MacBook Neo up to 128 GB+ Pro Macs.
    public static func parallelSlots(for model: LocalModel, profile: HardwareProfile) -> Int {
        // Speculative draft decoding (`-md`) requires single-slot mode in llama-server.
        if model.draftModelURL != nil { return 1 }

        let gb: Double = 1_073_741_824
        let totalGB = Double(profile.totalMemoryBytes) / gb
        let modelGB = Double(model.fileSizeBytes) / gb
        let remainingGB = totalGB - modelGB

        if totalGB <= 9.0 {
            // 8 GB Mac (e.g. MacBook Neo / Air 8 GB): allow 2 parallel workers on compact <=3.5 GB models, 1 otherwise.
            return modelGB <= 3.5 ? 2 : 1
        } else if totalGB <= 24.0 {
            // 16 GB – 24 GB Macs: 3 slots when >=9.5 GB headroom, 2 when >=8.5 GB, 1 when model is >=7.5–8+ GB (prevents Metal OOM on 16 GB).
            if remainingGB >= 9.5 { return 3 }
            if remainingGB >= 8.5 { return 2 }
            return 1
        } else {
            // 32 GB – 128 GB+ Ultra-Pro Macs: 4 concurrent hardware slots.
            return remainingGB >= 12.0 ? 4 : 2
        }
    }

    public static func unifiedContextPoolTokens(
        for model: LocalModel,
        profile: HardwareProfile,
        requestedOverride: Int? = nil
    ) -> Int {
        let modelMaxCtx = max(8_192, model.contextLength ?? 131_072)
        let gb: Double = 1_073_741_824
        let totalGB = Double(profile.totalMemoryBytes) / gb
        let modelGB = Double(model.fileSizeBytes) / gb
        let remainingGB = totalGB - modelGB
        let isLowMemoryMac = totalGB <= 9.0
        let isTightUnifiedMemory = remainingGB < 8.5

        if let explicit = requestedOverride, explicit > 0 {
            let hwCeiling: Int
            if isLowMemoryMac {
                hwCeiling = 32_768
            } else if isTightUnifiedMemory {
                hwCeiling = 32_768
            } else {
                hwCeiling = modelMaxCtx
            }
            return min(explicit, min(modelMaxCtx, hwCeiling))
        }

        // Hybrid SSM/Gated-DeltaNet (Qwen 3.5) & Sliding-Window (Inkling 2, Gemma) models use 4-8x less KV RAM per token,
        // but 8+ GB models on 16 GB Macs (`remainingGB < 8.5`) must stay at 32K unified so Metal compute buffers never hit `kIOGPUCommandBufferCallbackErrorOutOfMemory`.
        let lowName = model.displayName.lowercased()
        let isHybridOrSWA = model.architecture == .inkling
            || model.architecture == .gemma
            || lowName.contains("qwen3.5")
            || lowName.contains("qwen35")
            || lowName.contains("inkling")

        if isLowMemoryMac {
            return min(modelMaxCtx, model.fileSizeBytes <= Int64(3.6 * gb) ? 32_768 : 16_384)
        }
        if totalGB >= 28.0 {
            return min(modelMaxCtx, isHybridOrSWA ? 262_144 : 131_072)
        }
        if isTightUnifiedMemory || model.hardwareFit == .tight {
            return min(modelMaxCtx, 32_768)
        }
        switch model.hardwareFit {
        case .comfortable:
            return min(modelMaxCtx, isHybridOrSWA ? 131_072 : 65_536)
        case .tight:
            return min(modelMaxCtx, 32_768)
        case .risky:
            return min(modelMaxCtx, 4_096)
        case .unknown:
            return min(modelMaxCtx, 65_536)
        }
    }

    static func arguments(
        model: LocalModel,
        profile: HardwareProfile,
        socketPath: String,
        extraArguments: [String]
    ) -> [String] {
        let gb: Double = 1_073_741_824
        let totalGB = Double(profile.totalMemoryBytes) / gb
        let modelGB = Double(model.fileSizeBytes) / gb
        let remainingGB = totalGB - modelGB
        let isLowMemoryMac = profile.totalMemoryBytes <= 9 * 1_073_741_824
        let useStreamingBudget = model.architecture == .inkling && model.hardwareFit == .risky
        let needsDynamicMetalFit = !useStreamingBudget && (remainingGB < 8.5 || model.hardwareFit == .tight)

        let slots = useStreamingBudget ? 1 : parallelSlots(for: model, profile: profile)
        let explicitCtxOverride: Int? = {
            if let idx = extraArguments.firstIndex(of: "--lm-ctx-override"), idx + 1 < extraArguments.count {
                return Int(extraArguments[idx + 1])
            }
            return nil
        }()
        var filteredExtras: [String] = []
        var skipNext = false
        for arg in extraArguments {
            if skipNext { skipNext = false; continue }
            if arg == "--lm-ctx-override" { skipNext = true; continue }
            filteredExtras.append(arg)
        }

        let unifiedCtx = useStreamingBudget ? 4_096 : unifiedContextPoolTokens(
            for: model,
            profile: profile,
            requestedOverride: explicitCtxOverride
        )

        var args: [String] = [
            "-m", model.fileURL.path,
            "--host", socketPath,
            "--port", "0",
            "--jinja",
            "-fa", "on",
        ]

        if needsDynamicMetalFit {
            // Leave `-ngl` unset and enable `-fit on` so llama-server queries live free Metal VRAM
            // and never triggers `kIOGPUCommandBufferCallbackErrorOutOfMemory` or swap thrashing on 8+ GB models in 16 GB Macs!
            args += ["-fit", "on"]
        } else {
            args += ["-ngl", "999", "-fit", "off"]
        }

        let kvType = isLowMemoryMac ? "q4_0" : "q8_0"
        args += [
            "-np", String(slots),
            "--no-warmup",
            "-c", String(unifiedCtx),
            "-ctk", kvType,
            "-ctv", kvType,
        ]

        if !useStreamingBudget {
            args.append("-kvu")
        }

        // Engage atomic-engine's SSD expert-streaming budget cap when an oversized MoE/Inkling model is loaded
        if useStreamingBudget {
            let budgetMiB = max(8292, Int(Double(profile.safeModelBudgetBytes) / 1_048_576))
            args += ["--cache-ram", "0", "--ctx-checkpoints", "0", "-ub", "256", "--engine-budget-mib", String(budgetMiB)]
        } else if let mmproj = model.mmprojURL {
            args += ["--mmproj", mmproj.path]
        }

        if model.architecture == .minicpm {
            args += ["--min-p", "0"]
        }

        if let draft = model.draftModelURL, !isLowMemoryMac, !useStreamingBudget {
            let specType = model.architecture == .minicpm ? "draft-dspark" : "draft-mtp"
            args += ["-md", draft.path, "--spec-type", specType, "-ngld", "999"]
            if model.architecture == .minicpm {
                args += ["--spec-draft-n-max", "7", "--spec-draft-p-min", "0"]
            }
        }
        args += filteredExtras
        return args
    }
}
