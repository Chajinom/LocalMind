# LocalMind — App nativa macOS de IA local agéntica

Aplicación macOS 100% nativa (Swift 6 + SwiftUI, sin Python/Docker/Electron) con motor `llama.cpp` Metal embebido vía socket UNIX privado, memoria viva, RAG local y harness agéntico. Inspirada en Open WebUI, optimizada para Apple Silicon.

## Estructura

- `LocalMind.xcodeproj` — proyecto generado con **xcodegen** desde `project.yml` (NO editar el .xcodeproj a mano; editar `project.yml` y correr `xcodegen generate`).
- `App/` — target SwiftUI (ventana única, `NavigationSplitView`: Chats + Modelos). Bilingüe ES/EN en `App/Resources/Localizable.xcstrings`.
- `Packages/LocalMindCore/` — Swift Package modular con los módulos:
  - `CoreDomain` — modelos de dominio, `HardwareProfile` (RAM/VRAM Metal), protocolos `LLMEngine`.
  - `PersistenceStore` — SQLite WAL + migraciones (`user_version`), repositorios `ChatRepository`, `ModelRepository`.
  - `InferenceEngine` — `UnixSocketHTTPClient` (HTTP/1.1 + SSE sobre AF_UNIX), `LlamaServerSupervisor` (subproceso supervisado), `LlamaEngine` + `StreamingSSEAccumulator`, `GGUFInspector`.
  - `ModelHub` — `OllamaScanner` (Zero-Copy `~/.ollama`), `OllamaRegistryClient` (descarga `registry.ollama.ai` + SHA-256), `HuggingFaceClient`, `ModelCatalog`.
  - `MemorySystem` — `MemoryCoordinator` (Memoria Viva de 3 niveles: Tier 1 Identidad Nuclear, Tier 2 Banco Jerárquico por rutas con búsqueda híbrida `FTS5` + Vectores `vDSP` RRF y anti-contradicción `superseded_by_id`, Tier 3 `ContextCompactor` + extractor proactivo de hechos).
  - `AgentHarness` — `AgentLoopActor` (ciclo ReAct acotado integrado con `MemoryCoordinator`), `ToolCallRepair` (reparación de JSON local y tags `<tool_call>`), `InteractionBroker` (aprobaciones de permisos Rojos y `ask_user`), `ToolRegistry`, `BuiltInTools` y `MemoryTools` (`memory_save`, `memory_search`, `memory_list_paths`, `memory_read_path`, `memory_replace`, `memory_delete`).
- `Scripts/bootstrap-llama-cpp.sh` — vendoriza `llama-server` + dylibs a `Scripts/{bin,lib}` (firma ad-hoc); el build de Xcode lo copia a `LocalMind.app/Contents/Resources/engine/`.
- Datos de la app en runtime: `~/Library/Application Support/LocalMind/` (`localmind.sqlite`, `run/engine.sock`, `models/`).

## Comandos

```bash
# Compilar el paquete core
cd Packages/LocalMindCore && swift build

# Tests (todos deben pasar antes de dar por bueno un cambio)
cd Packages/LocalMindCore && swift test

# Regenerar el proyecto Xcode tras editar project.yml
xcodegen generate

# Build de la app
xcodebuild -project LocalMind.xcodeproj -scheme LocalMind -configuration Debug build

# Vendorizar el motor manualmente (requiere `brew install llama.cpp`)
./Scripts/bootstrap-llama-cpp.sh
```

## Decisiones clave (no romper)

- **Socket UNIX privado** (`run/engine.sock`), nunca TCP/`localhost`: `--host <path>.sock --port 0`. El subproceso `llama-server` aísla crashes de Metal/RAM.
- **Zero-Copy**: los modelos de `~/.ollama` y `~/.lmstudio` se usan en su sitio; nunca copiar pesos.
- **`--jinja`** siempre activo para tool-calling nativo de cada familia de modelos.
- **Swift 6 strict concurrency** en todo el paquete (`swiftLanguageModes: [.v6]`).
- Resolución del binario: `$LOCALMIND_LLAMA_SERVER` → bundle `engine/bin` → `Scripts/bin` → Homebrew.
- MiniCPM requiere el motor upstream moderno vendorizado como `llama-server-next` junto al motor principal; no reemplazar el `llama-server` estático usado por Inkling/Gemma. MiniCPM debe arrancar con `--min-p 0`; DSpark speculative decoding es opcional y no debe activarse por defecto en Macs de 16 GB sin benchmark favorable.
- **Liquid Glass en `ToolbarItem` (macOS 26+ / iOS 26+)**: `ToolbarItem` envuelve automáticamente su contenido en un fondo Liquid Glass compartido. Cuando una vista personalizada dentro del toolbar ya aplica `.glassEffect(..., in: .capsule)` o su propia cápsula/fondo, SIEMPRE añadir `.sharedBackgroundVisibility(.hidden)` al `ToolbarItem` para evitar el efecto de doble cápsula concéntrica.

## Embeddings neurales (EmbeddingGemma)

- `NeuralEmbeddingProvider` (CoreDomain) + `EmbeddingGemmaPrompts` — formatos obligatorios: query `task: search result | query: {c}`, documento `title: {t|"none"} | text: {c}`.
- `EmbeddingService` (InferenceEngine) — segundo `llama-server --embeddings` supervisado en `run/embed.sock` (arranque lazy, no consume RAM si no se usa).
- Modelo esperado en `models/embeddings/embeddinggemma-300M-Q8_0.gguf` (override: `$LOCALMIND_EMBED_MODEL`); si falta, los repositorios degradan a embeddings léxicos de 384 dims sin romper nada.
- Vectores neurales: 768 dims. `countLegacyEmbeddings()`/`reembedAllWithNeural()` migran los léxicos viejos (idempotente, corre una vez en boot).
- Sin proveedor neural todo sigue funcionando en modo léxico — nunca asumir que el backend está presente.

## Próxima Fase acordada (Fase 5 — Arca Autónoma)

1. **Gestión total de modelos en disco:** Botón **"Importar `.gguf` desde disco/USB"** + botón **"Eliminar modelo"** (liberando `.gguf` + `.mmproj.gguf` en `~/Library/Application Support/LocalMind/models/` y mostrando en Finder la ruta real de cualquier modelo).
2. **Conciencia del Tiempo (`Temporal Awareness`):** Inyectar fecha, día de la semana, hora local y zona horaria real del Mac en cada turno + antigüedad relativa en los recuerdos de SQLite.
3. **Segundo Cerebro RAG de Gran Escala (GBs de libros):** Búsqueda en 2 etapas (`FTS5` pre-filtro en disco → re-ranking vectorial `vDSP` solo del top-150), indexación completa de PDFs grandes sin tope de 80 páginas con barra de progreso y soporte de bases/cartuchos `.sqlite` portables.
4. **Autonomía Agéntica Ligera:** Herramienta quirúrgica `fs_edit` (buscar/reemplazar líneas), mini-plan persistente (`agent_plan`) con tope elástico de iteraciones y filtrado dinámico de herramientas (*Tool Slimming*) para cuidar la ventana de contexto en modelos pequeños.
