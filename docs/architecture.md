# Architecture / Arquitectura

## English

LocalMind is organized as a SwiftUI app target plus a modular Swift package.

### Process model

The app does not link a model into the UI process. It supervises `llama-server` as a separate process and communicates over a private UNIX socket:

```text
LocalMind.app  <—— HTTP/SSE over AF_UNIX ——>  llama-server
```

Benefits:

- Metal or model crashes are isolated from the UI;
- no localhost TCP port is exposed;
- the server can be restarted or swapped independently;
- memory pressure decisions can be made before loading a model.

### Main modules

| Module | Responsibility |
|---|---|
| `CoreDomain` | Domain models, hardware profile, engine protocols, generation preferences. |
| `PersistenceStore` | SQLite WAL storage, migrations, repositories, local embedding records. |
| `InferenceEngine` | UNIX-socket HTTP client, SSE streaming, server supervision, GGUF inspection, OpenRouter engine. |
| `ModelHub` | Model discovery, GGUF import, Ollama/HuggingFace integration, catalog logic. |
| `MemorySystem` | Long-term memory, memory coordinator, compaction and local awareness. |
| `AgentHarness` | ReAct loop, tool registry, tool-call repair, coding tools, approvals, workflows. |

### Dual-engine model support

The primary bundled `llama-server` remains the stable engine for model families already working in LocalMind. A companion `llama-server-next` may be vendored for newer architectures such as `minicpm5_moe`.

This is intentional: replacing the stable engine for every model just to support one new family would create unnecessary regression risk.

### Agent harness principles

- The model proposes; tools act.
- File edits should be surgical and inspectable.
- Compiler/test verification is preferable to self-reported success.
- Long context must be compacted or relayed before it rots.
- User approval is the default boundary for sensitive operations.
- Autopilot is a convenience mode, not a proof of safety.

### Model routing philosophy

There is currently no invisible automatic router between Gemma and MiniCPM. On a 16 GB machine, switching large models has real cost. The user chooses the coding model explicitly in the Code Workshop.

### Living Responses experiment

Living Responses v0 is intentionally conservative. The model is not asked to generate executable HTML or JavaScript for trusted interface elements. Instead, typed component metadata can be attached to an assistant message and rendered by reviewed SwiftUI code.

The first components are `clockCard` and `newsDigest`: an explicit current-time question produces a live clock fed by the system clock, while an explicit fresh-news question fetches structured RSS headlines without model inference and renders them as a native editorial digest. Components are persisted with the chat message, have plain-text fallback content for copy/history and can be disabled in Settings.

This is the foundation for a future local component registry and evaluator. Free-form generated HTML remains separate in the existing artifact system, where it can be treated with a different trust model.

---

## Español

LocalMind está organizado como un target SwiftUI más un Swift package modular.

### Modelo de procesos

La app no enlaza el modelo dentro del proceso de UI. Supervisa `llama-server` como proceso separado y se comunica mediante un socket UNIX privado:

```text
LocalMind.app  <—— HTTP/SSE sobre AF_UNIX ——>  llama-server
```

Beneficios:

- crashes de Metal o del modelo quedan aislados de la UI;
- no se expone un puerto TCP localhost;
- el servidor puede reiniciarse o intercambiarse independientemente;
- las decisiones de presión de memoria pueden tomarse antes de cargar un modelo.

### Módulos principales

| Módulo | Responsabilidad |
|---|---|
| `CoreDomain` | Modelos de dominio, perfil de hardware, protocolos de motor, preferencias de generación. |
| `PersistenceStore` | SQLite WAL, migraciones, repositorios, registros de embeddings locales. |
| `InferenceEngine` | Cliente HTTP por socket UNIX, streaming SSE, supervisión del servidor, inspección GGUF, motor OpenRouter. |
| `ModelHub` | Descubrimiento de modelos, importación GGUF, integración Ollama/HuggingFace, catálogo. |
| `MemorySystem` | Memoria de largo plazo, coordinador, compactación y conciencia local. |
| `AgentHarness` | Ciclo ReAct, registro de herramientas, reparación de tool calls, herramientas de código, aprobaciones, workflows. |

### Soporte dual de motores

El `llama-server` principal sigue siendo el motor estable para familias que ya funcionan. Un compañero `llama-server-next` puede vendorizarse para arquitecturas nuevas como `minicpm5_moe`.

Esto es intencional: reemplazar el motor estable de todos los modelos solo para soportar una familia nueva crearía riesgo innecesario de regresión.

### Principios del harness agéntico

- El modelo propone; las herramientas actúan.
- Las ediciones deben ser quirúrgicas e inspeccionables.
- La verificación de compilador/tests es preferible al autoreporte de éxito.
- El contexto largo debe compactarse o transmitirse antes de degradarse.
- La aprobación del usuario es la frontera por defecto para operaciones sensibles.
- El Autopiloto es una conveniencia, no una prueba de seguridad.

### Filosofía de routing de modelos

Actualmente no hay router automático invisible entre Gemma y MiniCPM. En una máquina de 16 GB, cambiar modelos grandes tiene costo real. El usuario elige explícitamente el modelo de código en el Taller.

### Experimento de Respuestas Vivas

Respuestas Vivas v0 es intencionalmente conservador. Al modelo no se le pide generar HTML ejecutable ni JavaScript para elementos confiables de interfaz. En cambio, metadata tipada de componente puede adjuntarse a un mensaje del asistente y renderizarse con código SwiftUI revisado.

Los primeros componentes son `clockCard` y `newsDigest`: una pregunta explícita por la hora actual produce un reloj vivo alimentado por el reloj del sistema, mientras una pregunta explícita por noticias frescas consulta titulares RSS estructurados sin inferencia de modelo y los renderiza como un digest editorial nativo. Los componentes se persisten con el mensaje, tienen fallback de texto plano para copiar/historial y pueden desactivarse en Ajustes.

Esta es la base para un futuro registro local de componentes y evaluador. El HTML libre generado permanece separado en el sistema actual de artifacts, donde puede tratarse con un modelo de confianza distinto.
