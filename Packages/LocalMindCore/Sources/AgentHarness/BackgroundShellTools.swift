import Foundation
import CoreDomain

/// Manages long-running background shell processes (e.g. `vite`, `npm run dev`, `python3 -m http.server`)
/// with rolling output capture and clean termination so Constructor can test local servers without hanging.
public actor BackgroundShellManager {
    public static let shared = BackgroundShellManager()

    private final class RollingBuffer: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()
        private let maxBytes = 64 * 1024

        func append(_ chunk: Data) {
            lock.lock()
            data.append(chunk)
            if data.count > maxBytes {
                data.removeFirst(data.count - maxBytes)
            }
            lock.unlock()
        }

        func text() -> String {
            lock.lock()
            let snap = data
            lock.unlock()
            return String(data: snap, encoding: .utf8) ?? ""
        }
    }

    private struct ManagedShell {
        let id: String
        let command: String
        let workdir: String
        let process: Process
        let pipe: Pipe
        let buffer: RollingBuffer
        let startedAt: Date
    }

    private var shells: [String: ManagedShell] = [:]
    private let maxConcurrent = 6

    public func start(command: String, workdir: String, waitSeconds: Double) async -> String {
        if shells.count >= maxConcurrent {
            // Reap finished processes first
            let finishedIDs = shells.filter { !$0.value.process.isRunning }.map(\.key)
            for id in finishedIDs { shells.removeValue(forKey: id) }
            if shells.count >= maxConcurrent {
                return "Error: Hay \(maxConcurrent) procesos en segundo plano activos. Detén alguno con `shell_bg_stop` antes de iniciar otro."
            }
        }

        let id = "bg_\(UUID().uuidString.prefix(6).lowercased())"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-lc", command]
        process.environment = BuiltInTools.enrichedShellEnvironment()
        let expandedWorkdir = BuiltInTools.expandPath(workdir)
        if FileManager.default.fileExists(atPath: expandedWorkdir) {
            process.currentDirectoryURL = URL(fileURLWithPath: expandedWorkdir)
        }

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        let buffer = RollingBuffer()
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if !chunk.isEmpty {
                buffer.append(chunk)
            }
        }

        do {
            try process.run()
        } catch {
            pipe.fileHandleForReading.readabilityHandler = nil
            return "Error iniciando proceso en segundo plano: \(error.localizedDescription)"
        }

        let entry = ManagedShell(
            id: id,
            command: command,
            workdir: expandedWorkdir,
            process: process,
            pipe: pipe,
            buffer: buffer,
            startedAt: Date()
        )
        shells[id] = entry

        let clampedWait = min(10.0, max(0.3, waitSeconds))
        try? await Task.sleep(nanoseconds: UInt64(clampedWait * 1_000_000_000))

        let running = process.isRunning
        let status = running ? "CORRIENDO (PID \(process.processIdentifier))" : "FINALIZADO (exit \(process.terminationStatus))"
        let output = buffer.text().trimmingCharacters(in: .whitespacesAndNewlines)
        if !running {
            pipe.fileHandleForReading.readabilityHandler = nil
        }

        return """
        shell_id: \(id)
        estado: \(status)
        workdir: \(expandedWorkdir)
        salida inicial:
        \(output.isEmpty ? "(sin salida todavía)" : String(output.suffix(6_000)))
        """
    }

    public func readOutput(id: String) -> String {
        guard let entry = shells[id] else {
            let active = shells.keys.sorted().joined(separator: ", ")
            return "Error: No existe `shell_id` '\(id)'.\(active.isEmpty ? "" : " Activos: \(active)")"
        }
        let running = entry.process.isRunning
        let status = running ? "CORRIENDO (PID \(entry.process.processIdentifier))" : "FINALIZADO (exit \(entry.process.terminationStatus))"
        let output = entry.buffer.text().trimmingCharacters(in: .whitespacesAndNewlines)
        return """
        shell_id: \(id) · estado: \(status) · cmd: `\(entry.command)`
        salida reciente:
        \(output.isEmpty ? "(sin salida)" : String(output.suffix(8_000)))
        """
    }

    public func stop(id: String) async -> String {
        guard let entry = shells.removeValue(forKey: id) else {
            return "Aviso: `shell_id` '\(id)' ya no estaba activo."
        }
        entry.pipe.fileHandleForReading.readabilityHandler = nil
        if entry.process.isRunning {
            entry.process.terminate()
            try? await Task.sleep(nanoseconds: 350_000_000)
            if entry.process.isRunning {
                kill(entry.process.processIdentifier, SIGKILL)
            }
        }
        return "Proceso `\(id)` (`\(entry.command)`) detenido correctamente."
    }

    public func stopAll() async {
        for id in Array(shells.keys) {
            _ = await stop(id: id)
        }
    }
}

public struct ShellBgStartTool: AgentTool {
    public let descriptor = ToolDescriptor(
        name: "shell_bg_start",
        description: "Inicia un proceso o servidor en segundo plano (ej. `python3 -m http.server 8080`, `npm run dev`) y devuelve su `shell_id` y salida inicial sin bloquear el turno.",
        parametersJSON: #"""
        {
          "type": "object",
          "properties": {
            "command": {
              "type": "string",
              "description": "Comando a ejecutar en segundo plano."
            },
            "workdir": {
              "type": "string",
              "description": "Directorio de trabajo (si se omite, usa la carpeta activa del proyecto)."
            },
            "wait_seconds": {
              "type": "number",
              "description": "Segundos a esperar salida de arranque antes de devolver control (por defecto 2, máx 10)."
            }
          },
          "required": ["command"]
        }
        """#,
        permissionTier: .redExplicitApproval
    )

    public init() {}

    public func summarize(arguments: [String: Any]) -> (summary: String, preview: String?) {
        let cmd = (arguments["command"] as? String) ?? ""
        let workdir = (arguments["workdir"] as? String) ?? "."
        return ("BG: \(String(cmd.prefix(50)))", "$ \(cmd) &\n(en \(workdir))")
    }

    public func execute(arguments: [String: Any]) async throws -> String {
        guard let command = arguments["command"] as? String, !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return "Error: Falta el parámetro 'command'."
        }
        let workdir = (arguments["workdir"] as? String) ?? "~"
        let waitSec: Double
        if let d = arguments["wait_seconds"] as? Double {
            waitSec = d
        } else if let i = arguments["wait_seconds"] as? Int {
            waitSec = Double(i)
        } else {
            waitSec = 2.0
        }
        return await BackgroundShellManager.shared.start(command: command, workdir: workdir, waitSeconds: waitSec)
    }
}

public struct ShellBgOutputTool: AgentTool {
    public let descriptor = ToolDescriptor(
        name: "shell_bg_output",
        description: "Consulta el estado y logs recientes de un servidor o proceso lanzado con `shell_bg_start`.",
        parametersJSON: #"""
        {
          "type": "object",
          "properties": {
            "shell_id": {
              "type": "string",
              "description": "Identificador devuelto por `shell_bg_start`."
            }
          },
          "required": ["shell_id"]
        }
        """#,
        permissionTier: .greenAuto
    )

    public init() {}

    public func summarize(arguments: [String: Any]) -> (summary: String, preview: String?) {
        let id = (arguments["shell_id"] as? String) ?? ""
        return ("Logs \(id)", nil)
    }

    public func execute(arguments: [String: Any]) async throws -> String {
        guard let id = arguments["shell_id"] as? String, !id.isEmpty else {
            return "Error: Falta 'shell_id'."
        }
        return await BackgroundShellManager.shared.readOutput(id: id)
    }
}

public struct ShellBgStopTool: AgentTool {
    public let descriptor = ToolDescriptor(
        name: "shell_bg_stop",
        description: "Detiene limpiamente un servidor o proceso en segundo plano iniciado con `shell_bg_start`.",
        parametersJSON: #"""
        {
          "type": "object",
          "properties": {
            "shell_id": {
              "type": "string",
              "description": "Identificador del proceso a detener."
            }
          },
          "required": ["shell_id"]
        }
        """#,
        permissionTier: .greenAuto
    )

    public init() {}

    public func summarize(arguments: [String: Any]) -> (summary: String, preview: String?) {
        let id = (arguments["shell_id"] as? String) ?? ""
        return ("Detener \(id)", nil)
    }

    public func execute(arguments: [String: Any]) async throws -> String {
        guard let id = arguments["shell_id"] as? String, !id.isEmpty else {
            return "Error: Falta 'shell_id'."
        }
        return await BackgroundShellManager.shared.stop(id: id)
    }
}
