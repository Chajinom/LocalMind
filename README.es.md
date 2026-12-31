# LocalMind

**[English version](README.md)**

LocalMind es un entorno de trabajo de IA agéntica, local-first y nativo de macOS para Apple Silicon. Está escrito en Swift 6 y SwiftUI, usa `llama.cpp` mediante un socket UNIX privado y mantiene chats, memorias, embeddings y actividad agéntica en tu Mac por defecto.

> **Estado: alpha pública / laboratorio de ingeniería.** LocalMind no es un producto terminado ni un reemplazo directo de un agente de código en la nube. El repositorio se publica para que otras personas puedan inspeccionar la arquitectura, reproducir los benchmarks, probar la app y contribuir. Espera bordes rugosos.

## Por qué este proyecto es interesante

La mayoría de demos de modelos locales miden calidad de chat o benchmarks sintéticos. LocalMind intenta algo más difícil: meter modelos locales pequeños dentro de un harness agéntico real que inspecciona repositorios, edita archivos, ejecuta verificación del compilador y se recupera de errores en una Mac Apple Silicon real de 16 GB.

Este repositorio público incluye tanto la app como la evidencia recogida hasta ahora:

- una app nativa de macOS con chat local, memoria, RAG, gestión de modelos y herramientas agénticas;
- un harness zero-trust con reparación de tool calls, límites de aprobación y recordatorios de verificación;
- un benchmark reproducible de código SwiftPM (`benchmarks/reto-b-swiftpm`);
- reportes crudos, diffs finales y una auditoría oculta que muestra dónde falla todavía el modelo ganador;
- notas prácticas sobre Gemma, Ministral y MiniCPM5 en Apple Silicon con memoria limitada.

## Advertencia importante de seguridad

LocalMind puede leer archivos, editar proyectos, ejecutar comandos de shell e interactuar con aplicaciones de macOS cuando el usuario habilita esas capacidades. Es poderoso e inherentemente arriesgado.

Antes de usar el modo agente:

- usa primero un workspace desechable de prueba;
- mantén apagado el Autopiloto del Taller de Código salvo que entiendas exactamente qué hace;
- revisa con cuidado los permisos solicitados;
- nunca apuntes el agente a la única copia de un trabajo importante;
- conserva copias de seguridad o usa git;
- no coloques API keys ni secretos en archivos que el agente vaya a inspeccionar.

La integración opcional de OpenRouter usa la nube y permanece inactiva hasta que configures una API key. Los modelos locales corren localmente, pero cualquier herramienta web/búsqueda/nube que uses explícitamente puede enviar datos fuera de la máquina.

## Funciones actuales

- App macOS en SwiftUI, sin Electron, Python runtime ni Docker.
- Inferencia local mediante `llama.cpp` en socket UNIX privado, no TCP localhost.
- Dimensionado de contexto consciente del hardware y ajuste del motor según presión de memoria.
- Descubrimiento/importación GGUF con escaneo zero-copy de carpetas estilo Ollama/LM Studio.
- Sistema de memoria local con recuperación léxica/vectorial y embeddings neurales opcionales.
- Chat, herramientas de investigación, lectura de documentos, workflows de conocimiento local y navegador de memoria.
- Taller de Código con mapa de repositorio, lectura/edición de archivos, verificación de compilador y modo explícito de codificación MiniCPM.
- Modelos opcionales de OpenRouter con contabilidad de costos por sesión.
- Respuestas Vivas experimentales: componentes locales confiables en SwiftUI pueden acompañar respuestas, empezando con una tarjeta de reloj vivo y un digest nativo de noticias alimentado por titulares RSS en vivo.
- Integraciones experimentales de macOS para Mail, Calendario, Recordatorios, Notas, Atajos y conciencia del escritorio.

## Expectativas de hardware

La máquina principal de desarrollo fue una Mac Apple Silicon de 16 GB. Esa restricción define el proyecto.

Puntos de partida recomendados:

| Caso de uso | Modelo | Pesos aprox. | Notas |
|---|---|---:|---|
| Chat general/investigación | Gemma 4 12B QAT `Q4_0` | 7 GB | Mejor equilibrio general probado hasta ahora. |
| Taller de Código | MiniCPM5 15B-A2.5B `Q4_K_M` | 8.5 GB | Agente de código local más rápido que completó el benchmark. |
| Experimentos de disciplina en tools | Ministral 3 14B `Q4_K_M` | 8.2 GB | Buena disciplina de herramientas, pero más lento interactivamente. |

En una Mac de 16 GB, **no** esperes mantener Gemma y MiniCPM cargados simultáneamente. Solo sus pesos suman aproximadamente 15 GB antes de KV cache, macOS y memoria de aplicación. Cambia de modelo deliberadamente.

## Inicio rápido

### Requisitos

- macOS 15 o superior en Apple Silicon;
- Xcode con soporte Swift 6;
- Homebrew;
- espacio suficiente para la app y uno o varios modelos GGUF.

Instala herramientas de compilación:

```bash
brew install xcodegen llama.cpp
```

### Compilar el paquete core

```bash
git clone https://github.com/Chajinom/LocalMind.git LocalMind
cd LocalMind
swift build --package-path Packages/LocalMindCore
swift test --package-path Packages/LocalMindCore
```

Algunos tests son vivos/de integración y se omiten salvo que actives explícitamente sus variables de entorno.

### Compilar y ejecutar la app

```bash
./Scripts/bootstrap-llama-cpp.sh
xcodegen generate
xcodebuild -project LocalMind.xcodeproj \
  -scheme LocalMind \
  -configuration Debug \
  -derivedDataPath .build-app \
  build
open .build-app/Build/Products/Debug/LocalMind.app
```

La app queda firmada ad-hoc para desarrollo local. No está notarizada.

Para construir un DMG local:

```bash
./Scripts/package-dmg.sh
open LocalMind.dmg
```

## Configuración de modelos

Puedes importar GGUF desde el hub de modelos de la app o colocarlos manualmente en:

```text
~/Library/Application Support/LocalMind/models/
```

### Modelo de código MiniCPM5

Archivo recomendado:

```text
openbmb/MiniCPM5-15B-A2.5B-GGUF
MiniCPM5-15B-A2.5B-Q4_K_M.gguf
```

Descarga manual de ejemplo:

```bash
mkdir -p "$HOME/Library/Application Support/LocalMind/models"
curl -L --fail \
  -o "$HOME/Library/Application Support/LocalMind/models/MiniCPM5-15B-A2.5B-Q4_K_M.gguf" \
  "https://huggingface.co/openbmb/MiniCPM5-15B-A2.5B-GGUF/resolve/main/MiniCPM5-15B-A2.5B-Q4_K_M.gguf"
```

SHA-256 de referencia del archivo usado en el benchmark:

```text
658e7b698a9ad0a7bd061b9a676a48c5c6acc0cf8bb98e327d6b3c8b306cf523
```

Verifica con:

```bash
shasum -a 256 "$HOME/Library/Application Support/LocalMind/models/MiniCPM5-15B-A2.5B-Q4_K_M.gguf"
```

MiniCPM5 requiere una versión moderna de `llama.cpp` que reconozca `minicpm5_moe`. LocalMind vendoriza un compañero `llama-server-next` para esta familia y lanza MiniCPM con `--min-p 0`, necesario en las pruebas para evitar repetición/degeneración.

### Modelo general Gemma

Archivo recomendado:

```text
google/gemma-4-12B-it-qat-q4_0-gguf
gemma-4-12b-it-qat-q4_0.gguf
```

Descarga manual de ejemplo:

```bash
mkdir -p "$HOME/Library/Application Support/LocalMind/models"
curl -L --fail \
  -o "$HOME/Library/Application Support/LocalMind/models/gemma-4-12b-it-qat-q4_0.gguf" \
  "https://huggingface.co/google/gemma-4-12B-it-qat-q4_0-gguf/resolve/main/gemma-4-12b-it-qat-q4_0.gguf"
```

Usa Gemma para chat cotidiano, investigación y experimentos multimodales. Usa MiniCPM explícitamente en el Taller de Código cuando quieras el modelo orientado a programación. Todavía no existe un router automático invisible; cambiar de modelo es costoso en máquinas de 16 GB.

## Resultado principal del benchmark

El resultado clave hasta ahora no es “MiniCPM es perfecto”. Es más específico y más útil:

> MiniCPM5, en modo non-thinking con `--min-p 0`, contexto 32K y límite de 45 iteraciones, fue el primer modelo local probado que completó el benchmark visible SwiftPM Reto B: 6/6 tests en verde, verificados independientemente, con costo de nube cero.

Corrida medida:

- duración: 819.6 segundos;
- 40 pasos agénticos;
- 11 llamadas `code_verify`;
- 13/14 ediciones exitosas;
- velocidad reportada: 32.1 tok/s;
- 560,074 tokens totales procesados, principalmente porque el contexto largo del agente se re-procesó repetidamente;
- costo de nube: $0.00.

La auditoría oculta encontró después tres fallos de calidad de producción:

- loaders de caché que fallan pueden envenenar una key en vuelo;
- el parser generado no acepta unary plus (`+2`);
- los scores de misión no se recalculan correctamente tras expirar el TTL.

Esa es la lección real: ganar un benchmark visible demuestra progreso, no corrección de producción.

Consulta:

- `docs/benchmarks.md`
- `benchmarks/results/minicpm5-reto-b-win-report.md`
- `benchmarks/results/minicpm5-hidden-audit.log`
- `benchmarks/results/minicpm5-reto-b-win.diff`

## Reproducir el benchmark SwiftPM

Copia el fixture roto original en una carpeta desechable:

```bash
BENCH_WS="$(mktemp -d /tmp/localmind-reto-b.XXXXXX)"
cp -R benchmarks/reto-b-swiftpm "$BENCH_WS/reto-b"
swift test --package-path "$BENCH_WS/reto-b"   # esperado: los bugs intencionales fallan
```

Luego ejecuta el benchmark agéntico ajustando la ruta del modelo:

```bash
PILOT_MIN_P=0 \
PILOT_SERVER_CONTEXT=32768 \
PILOT_MAX_ITERATIONS=45 \
./benchmarks/scripts/run_reto_b_pilot.sh \
  minicpm5 \
  "$BENCH_WS/reto-b" \
  "$HOME/Library/Application Support/LocalMind/models/MiniCPM5-15B-A2.5B-Q4_K_M.gguf"
```

El script arranca un `llama-server` temporal, ejecuta el harness agéntico de LocalMind mediante `swift test`, guarda logs en `benchmarks/results/live/` y limpia el proceso del servidor.

Los detalles completos y su interpretación están en `docs/benchmarks.md`.

## Estructura del repositorio

```text
App/                         target SwiftUI de la aplicación
Packages/LocalMindCore/      Swift package modular
Scripts/                     vendorización de llama.cpp y empaquetado DMG
benchmarks/                  fixture, scripts y resultados curados
docs/                        guías de instalación, modelos, seguridad y benchmarks
project.yml                  fuente de verdad de XcodeGen
```

## Contribuir

Las contribuciones son bienvenidas, especialmente en:

- benchmarks reproducibles de agentes locales;
- auditorías ocultas y tests adversariales;
- permisos de agente y UX de aprobación más seguros;
- compactación de memoria/contexto;
- perfiles de arranque por modelo;
- mediciones de rendimiento en Apple Silicon.

Lee `CONTRIBUTING.md` antes de abrir un pull request. No envíes pesos de modelos, logs personales de chat, bases privadas de memoria ni secretos.

## Licencia

El código fuente de LocalMind está bajo Apache-2.0. Consulta `LICENSE` y `NOTICE`.

Los pesos de modelos **no** están incluidos en este repositorio. Cada modelo conserva su propia licencia y términos de uso.
