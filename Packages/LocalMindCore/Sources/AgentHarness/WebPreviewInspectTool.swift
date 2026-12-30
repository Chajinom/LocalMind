import Foundation
import AppKit
import WebKit
import CoreDomain

/// Renders a local HTML file or `http://localhost` dev server inside an offscreen `WKWebView`,
/// audits DOM/images/videos/console errors, and captures a PNG screenshot fed directly back to vision-capable models.
public struct WebPreviewInspectTool: AgentTool {
    public let descriptor = ToolDescriptor(
        name: "web_preview_inspect",
        description: "Renderiza un archivo HTML local o una URL de localhost en WebKit real, detecta errores JS, imágenes rotas y estado de videos (`<video>`), y toma una captura visual PNG para que puedas ver tu página con tus propios ojos.",
        parametersJSON: #"""
        {
          "type": "object",
          "properties": {
            "target": {
              "type": "string",
              "description": "Ruta a un archivo .html local (ej. index.html) o URL local (ej. http://localhost:5173)."
            },
            "width": {
              "type": "integer",
              "description": "Ancho del viewport en píxeles (por defecto 1280, rango 375–1920)."
            },
            "height": {
              "type": "integer",
              "description": "Alto del viewport en píxeles (por defecto 800, rango 400–1440)."
            },
            "wait_ms": {
              "type": "integer",
              "description": "Milisegundos extra tras cargar para que carguen metadatos de video/animaciones (por defecto 900, máx 4000)."
            }
          },
          "required": ["target"]
        }
        """#,
        permissionTier: .greenAuto
    )

    public init() {}

    public func summarize(arguments: [String: Any]) -> (summary: String, preview: String?) {
        let target = (arguments["target"] as? String) ?? ""
        let label = target.hasPrefix("http") ? target : (target as NSString).lastPathComponent
        return ("Inspeccionar \(label)", target)
    }

    public func execute(arguments: [String: Any]) async throws -> String {
        guard let rawTarget = arguments["target"] as? String,
              !rawTarget.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return "Error: Falta el parámetro obligatorio 'target' (archivo .html o URL http://localhost:...)."
        }
        let target = rawTarget.trimmingCharacters(in: .whitespacesAndNewlines)
        let width = min(1920, max(375, (arguments["width"] as? Int) ?? 1280))
        let height = min(1440, max(400, (arguments["height"] as? Int) ?? 800))
        let waitMs = min(4000, max(100, (arguments["wait_ms"] as? Int) ?? 900))

        let resolved: PreviewLoadTarget
        if target.lowercased().hasPrefix("http://") || target.lowercased().hasPrefix("https://") {
            guard let url = URL(string: target),
                  let host = url.host?.lowercased(),
                  host == "localhost" || host == "127.0.0.1" || host == "::1" || host.hasSuffix(".local") else {
                return "Error: `web_preview_inspect` solo inspecciona archivos locales o servidores localhost/127.0.0.1. Para sitios públicos usa `web_fetch`."
            }
            resolved = .localURL(url)
        } else {
            let expanded = BuiltInTools.expandPath(target)
            let fileURL = URL(fileURLWithPath: expanded)
            guard FileManager.default.fileExists(atPath: fileURL.path) else {
                return "Error: El archivo '\(target)' no existe en disco."
            }
            resolved = .file(fileURL, accessRoot: fileURL.deletingLastPathComponent())
        }

        let report = await MainActor.run {
            OffscreenPreviewRunner(width: width, height: height, waitMs: waitMs)
        }.run(target: resolved)

        return report
    }
}

private enum PreviewLoadTarget: Sendable {
    case file(URL, accessRoot: URL)
    case localURL(URL)
}

@MainActor
private final class OffscreenPreviewRunner: NSObject, WKNavigationDelegate {
    private let width: Int
    private let height: Int
    private let waitMs: Int
    private var navContinuation: CheckedContinuation<String?, Never>?

    init(width: Int, height: Int, waitMs: Int) {
        self.width = width
        self.height = height
        self.waitMs = waitMs
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        resumeNavigation(error: nil)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        resumeNavigation(error: error.localizedDescription)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        resumeNavigation(error: error.localizedDescription)
    }

    private func resumeNavigation(error: String?) {
        guard let cont = navContinuation else { return }
        navContinuation = nil
        cont.resume(returning: error)
    }

    func run(target: PreviewLoadTarget) async -> String {
        let controller = WKUserContentController()
        let hookJS = """
        window.__lmErrors = [];
        window.addEventListener('error', function(e) {
            window.__lmErrors.push((e.message || 'Error') + (e.lineno ? ' (línea ' + e.lineno + ')' : ''));
        });
        window.addEventListener('unhandledrejection', function(e) {
            window.__lmErrors.push('UnhandledRejection: ' + String(e.reason || ''));
        });
        (function() {
            var orig = console.error;
            console.error = function() {
                try { window.__lmErrors.push(Array.from(arguments).map(String).join(' ')); } catch(_) {}
                if (orig) orig.apply(console, arguments);
            };
        })();
        """
        controller.addUserScript(WKUserScript(source: hookJS, injectionTime: .atDocumentStart, forMainFrameOnly: false))

        let config = WKWebViewConfiguration()
        config.userContentController = controller
        config.mediaTypesRequiringUserActionForPlayback = []

        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        let webView = WKWebView(frame: rect, configuration: config)
        webView.navigationDelegate = self

        let window = NSWindow(
            contentRect: rect,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = webView
        webView.layoutSubtreeIfNeeded()

        defer {
            webView.navigationDelegate = nil
            webView.stopLoading()
            window.close()
        }

        let navError: String? = await withCheckedContinuation { cont in
            self.navContinuation = cont
            switch target {
            case .file(let fileURL, let accessRoot):
                webView.loadFileURL(fileURL, allowingReadAccessTo: accessRoot)
            case .localURL(let url):
                webView.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8))
            }
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                self?.resumeNavigation(error: nil)
            }
        }

        if let navError {
            return "Error cargando vista previa en WebKit: \(navError)"
        }

        try? await Task.sleep(nanoseconds: UInt64(waitMs) * 1_000_000)
        webView.layoutSubtreeIfNeeded()

        let auditJS = """
        (function() {
            var imgs = Array.from(document.querySelectorAll('img'));
            var brokenImgs = imgs.filter(function(i) { return !i.complete || i.naturalWidth === 0; })
                                 .map(function(i) { return i.getAttribute('src') || '(sin src)'; }).slice(0, 10);
            var videos = Array.from(document.querySelectorAll('video')).slice(0, 8).map(function(v) {
                var src = v.currentSrc || v.getAttribute('src') || (v.querySelector('source') ? v.querySelector('source').getAttribute('src') : '');
                return {
                    src: src || '(sin src)',
                    poster: v.getAttribute('poster') || '',
                    readyState: v.readyState,
                    w: v.videoWidth || 0,
                    h: v.videoHeight || 0,
                    error: v.error ? v.error.code : 0
                };
            });
            return JSON.stringify({
                title: document.title || '(sin título)',
                viewport: window.innerWidth + 'x' + window.innerHeight,
                scrollHeight: document.documentElement ? document.documentElement.scrollHeight : 0,
                jsErrors: (window.__lmErrors || []).slice(0, 12),
                imagesTotal: imgs.length,
                brokenImages: brokenImgs,
                videosTotal: document.querySelectorAll('video').length,
                videos: videos
            });
        })();
        """

        let auditJSON = (try? await webView.evaluateJavaScript(auditJS) as? String) ?? "{}"

        var lines: [String] = ["INSPECCIÓN WEB EN VIVO (WebKit \(width)x\(height)):"]
        if let data = auditJSON.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let title = (obj["title"] as? String) ?? "(sin título)"
            let viewport = (obj["viewport"] as? String) ?? "\(width)x\(height)"
            let scrollH = (obj["scrollHeight"] as? Int) ?? 0
            let imgsTotal = (obj["imagesTotal"] as? Int) ?? 0
            let brokenImgs = (obj["brokenImages"] as? [String]) ?? []
            let videosTotal = (obj["videosTotal"] as? Int) ?? 0
            let videos = (obj["videos"] as? [[String: Any]]) ?? []
            let jsErrors = (obj["jsErrors"] as? [String]) ?? []

            lines.append("• Título: \(title) · Viewport: \(viewport) · Altura total: \(scrollH)px")
            lines.append("• Imágenes: \(imgsTotal) totales · \(brokenImgs.count) rotas\(brokenImgs.isEmpty ? "" : " (\(brokenImgs.joined(separator: ", ")))")")
            lines.append("• Videos (`<video>`): \(videosTotal) detectados")
            for v in videos {
                let src = (v["src"] as? String) ?? ""
                let poster = (v["poster"] as? String) ?? ""
                let rs = (v["readyState"] as? Int) ?? 0
                let vw = (v["w"] as? Int) ?? 0
                let vh = (v["h"] as? Int) ?? 0
                let err = (v["error"] as? Int) ?? 0
                lines.append("  - src=\(src) · readyState=\(rs) · \(vw)x\(vh)\(poster.isEmpty ? "" : " · poster=\(poster)")\(err != 0 ? " · ERROR=\(err)" : "")")
            }
            if jsErrors.isEmpty {
                lines.append("• Consola JS: 0 errores ✅")
            } else {
                lines.append("• Consola JS: \(jsErrors.count) error(es) ❌:")
                for err in jsErrors {
                    lines.append("  - \(err)")
                }
            }
        } else {
            lines.append("• Auditoría DOM cruda: \(auditJSON.prefix(600))")
        }

        let snapConfig = WKSnapshotConfiguration()
        snapConfig.rect = rect
        snapConfig.afterScreenUpdates = true

        if let image = try? await webView.takeSnapshot(configuration: snapConfig),
           let tiff = image.tiffRepresentation,
           let rep = NSBitmapImageRep(data: tiff),
           let pngData = rep.representation(using: .png, properties: [:]) {
            let snapURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("lm_preview_\(UUID().uuidString.prefix(8)).png")
            if (try? pngData.write(to: snapURL, options: .atomic)) != nil {
                lines.append("• Captura visual guardada (\(pngData.count / 1024) KB) — adjuntada para inspección visual.")
                lines.append("[IMAGEN_LOCAL_VISION:\(snapURL.path)]")
            }
        } else {
            lines.append("• Nota: no se pudo rasterizar PNG en este entorno, pero la auditoría DOM/JS sí se ejecutó.")
        }

        return lines.joined(separator: "\n")
    }
}
