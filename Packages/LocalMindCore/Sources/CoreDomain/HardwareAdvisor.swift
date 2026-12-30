import Foundation

public enum HardwareSimulationPreset: String, CaseIterable, Identifiable, Sendable {
    case actualMac = "actual"
    case mac8GB = "mac_8gb"
    case mac16GB = "mac_16gb"
    case mac32GB = "mac_32gb"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .actualMac: "Mi Mac real"
        case .mac8GB: "Probar Mac 8 GB"
        case .mac16GB: "Probar Mac 16 GB"
        case .mac32GB: "Probar Mac 32 GB+"
        }
    }

    public func resolve(actual: HardwareProfile) -> HardwareProfile {
        let gb: Int64 = 1_073_741_824
        switch self {
        case .actualMac:
            return actual
        case .mac8GB:
            return HardwareProfile(
                totalMemoryBytes: 8 * gb,
                usableVRAMBytes: Int64(5.3 * Double(gb)),
                cpuBrand: "Simulación · Apple Silicon (8 GB RAM)",
                isAppleSilicon: true
            )
        case .mac16GB:
            return HardwareProfile(
                totalMemoryBytes: 16 * gb,
                usableVRAMBytes: Int64(10.7 * Double(gb)),
                cpuBrand: "Simulación · Apple Silicon (16 GB RAM)",
                isAppleSilicon: true
            )
        case .mac32GB:
            return HardwareProfile(
                totalMemoryBytes: 32 * gb,
                usableVRAMBytes: Int64(24.0 * Double(gb)),
                cpuBrand: "Simulación · Apple Silicon (32 GB RAM)",
                isAppleSilicon: true
            )
        }
    }
}

public struct RecommendedModelSpec: Identifiable, Sendable, Equatable {
    public var id: String { ollamaTag }
    public let ollamaTag: String
    public let title: String
    public let approximateBytes: Int64
    public let badge: String
    public let summary: String
    public let isMultimodal: Bool

    public init(
        ollamaTag: String,
        title: String,
        approximateBytes: Int64,
        badge: String,
        summary: String,
        isMultimodal: Bool = false
    ) {
        self.ollamaTag = ollamaTag
        self.title = title
        self.approximateBytes = approximateBytes
        self.badge = badge
        self.summary = summary
        self.isMultimodal = isMultimodal
    }
}

/// Evaluates any Mac (from 8 GB M1 Air to 32 GB+ Pro/Max) and recommends the optimal local models
/// so every machine runs the smartest model it can sustain without swap thrashing.
public enum HardwareAdvisor {

    public static let catalog: [RecommendedModelSpec] = [
        RecommendedModelSpec(
            ollamaTag: "gemma4:e2b",
            title: "Gemma 4 · E2B Vision",
            approximateBytes: 3_677_609_088,
            badge: "Gemma 4 · 8 GB",
            summary: "Gemma 4 compacto (~3.4 GB) con visión y uso de herramientas. Ideal para Macs de 8 GB.",
            isMultimodal: true
        ),
        RecommendedModelSpec(
            ollamaTag: "qwen3:4b",
            title: "Qwen 3 · 4B",
            approximateBytes: 2_497_280_480,
            badge: "Rey en 8 GB",
            summary: "Razonamiento + Tool Calling excelente (~2.3 GB). La mejor IA ágil para Macs de 8 GB."
        ),
        RecommendedModelSpec(
            ollamaTag: "llama3.2:3b",
            title: "Llama 3.2 · 3B",
            approximateBytes: 2_019_393_189,
            badge: "Ultraligero",
            summary: "Consume solo ~1.9 GB. Respuestas instantáneas incluso con muchas apps abiertas en 8 GB."
        ),
        RecommendedModelSpec(
            ollamaTag: "gemma4:e4b",
            title: "Gemma 4 · E4B Vision",
            approximateBytes: 5_493_439_296,
            badge: "Visión compacta",
            summary: "Gemma 4 intermedio (~5.1 GB) multimodal y agéntico para 16 GB (o 8 GB muy ajustado).",
            isMultimodal: true
        ),
        RecommendedModelSpec(
            ollamaTag: "qwen3:8b",
            title: "Qwen 3 · 8B",
            approximateBytes: 5_225_388_160,
            badge: "Equilibrio 16 GB",
            summary: "Gran salto en código, herramientas y razonamiento manteniendo alta velocidad en 16 GB."
        ),
        RecommendedModelSpec(
            ollamaTag: "gemma4:12b",
            title: "Gemma 4 · 12B Vision",
            approximateBytes: 7_556_499_296,
            badge: "Estrella 16 GB",
            summary: "Calidad profesional, visión y uso de herramientas. Ideal para 16 GB+ (demasiado pesado para 8 GB).",
            isMultimodal: true
        ),
        RecommendedModelSpec(
            ollamaTag: "gpt-oss:20b",
            title: "GPT-OSS · 20B",
            approximateBytes: 13_793_422_816,
            badge: "24–32 GB+",
            summary: "Modelo grande de 20B parámetros pensado para Macs con 24 GB o más de memoria unificada."
        ),
    ]

    public static func diagnosticHeadline(for profile: HardwareProfile) -> (title: String, detail: String, recommendedContext: Int) {
        let ramGB = Double(profile.totalMemoryBytes) / 1_073_741_824
        let safeBudgetGB = Double(profile.safeModelBudgetBytes) / 1_073_741_824
        if ramGB <= 9.0 {
            return (
                "Modo Eficiencia 8 GB · Presupuesto seguro: \(String(format: "%.1f", safeBudgetGB)) GB",
                "macOS reserva ~2.8 GB para el sistema. LocalMind activará contexto 4096 y caché KV q4_0 automáticamente. Usa modelos de 2 B a 4 B (como qwen3:4b o gemma3:4b); modelos de 12B+ causarán swap lento.",
                4096
            )
        } else if ramGB <= 18.0 {
            return (
                "Perfil Óptimo 16 GB · Presupuesto seguro: \(String(format: "%.1f", safeBudgetGB)) GB",
                "Tu Mac mueve con soltura modelos de 4 B a 12 B en GPU Metal (gemma4:12b para máxima inteligencia o qwen3:8b / qwen3:4b si quieres el doble o triple de velocidad).",
                8192
            )
        } else {
            return (
                "Estación Pro (\(Int(ramGB.rounded())) GB) · Presupuesto seguro: \(String(format: "%.1f", safeBudgetGB)) GB",
                "Capacidad amplia para modelos de 12 B a 32 B con ventana de contexto extendida (16K tokens) en Metal.",
                16384
            )
        }
    }

    public static func recommendations(
        for profile: HardwareProfile,
        from sourceCatalog: [RecommendedModelSpec] = catalog
    ) -> [(spec: RecommendedModelSpec, fit: HardwareFit)] {
        sourceCatalog
            .map { ($0, profile.fit(for: $0.approximateBytes)) }
            .sorted { lhs, rhs in
                let rank: (HardwareFit) -> Int = { fit in
                    switch fit {
                    case .comfortable: 0
                    case .tight: 1
                    case .risky: 2
                    case .unknown: 3
                    }
                }
                if rank(lhs.1) != rank(rhs.1) { return rank(lhs.1) < rank(rhs.1) }
                return lhs.0.approximateBytes > rhs.0.approximateBytes
            }
    }
}
