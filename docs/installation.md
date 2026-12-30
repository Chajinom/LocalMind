# Installation / Instalación

## English

### Requirements

- Apple Silicon Mac;
- macOS 15 or newer;
- Xcode with Swift 6 support;
- Homebrew;
- approximately 10-20 GB free disk space for one or two local models.

Install command-line build dependencies:

```bash
brew install xcodegen llama.cpp
```

### Clone and verify the core

```bash
git clone https://github.com/Chajinom/LocalMind.git LocalMind
cd LocalMind
swift build --package-path Packages/LocalMindCore
swift test --package-path Packages/LocalMindCore
```

Expected result on a normal machine: the test suite finishes with no failures. Live model tests are skipped when no local test server/model is available.

### Build the app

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

The Xcode build copies the vendored `llama.cpp` engine into the app bundle under `Contents/Resources/engine/`.

### Build a DMG

```bash
./Scripts/package-dmg.sh
open LocalMind.dmg
```

The DMG is unsigned/not-notarized. It is intended for local development and research use.

### Runtime directories

LocalMind stores runtime data in:

```text
~/Library/Application Support/LocalMind/
```

Important entries:

```text
localmind.sqlite       local database
run/engine.sock        private inference UNIX socket
run/embed.sock         optional embeddings socket
models/                imported/downloaded GGUF files
```

### Common problems

#### `llama-server not found`

Install it first:

```bash
brew install llama.cpp
./Scripts/bootstrap-llama-cpp.sh
```

#### MiniCPM does not launch

MiniCPM5 uses the `minicpm5_moe` architecture and needs a modern `llama.cpp` build. Check that the bundled companion binary exists inside the built app:

```bash
ls .build-app/Build/Products/Debug/LocalMind.app/Contents/Resources/engine/bin/llama-server-next
```

#### The app cannot use a model because memory is tight

Close other large applications, reduce the context tier in settings, or use a smaller quant/model. On 16 GB machines, avoid loading Gemma and MiniCPM at the same time.

#### Xcode project looks stale

Do not edit `LocalMind.xcodeproj` manually. Edit `project.yml`, then run:

```bash
xcodegen generate
```

---

## Español

### Requisitos

- Mac Apple Silicon;
- macOS 15 o superior;
- Xcode con soporte Swift 6;
- Homebrew;
- aproximadamente 10-20 GB libres para uno o dos modelos locales.

Instala dependencias de compilación:

```bash
brew install xcodegen llama.cpp
```

### Clonar y verificar el núcleo

```bash
git clone https://github.com/Chajinom/LocalMind.git LocalMind
cd LocalMind
swift build --package-path Packages/LocalMindCore
swift test --package-path Packages/LocalMindCore
```

Resultado esperado en una máquina normal: la suite termina sin fallos. Los tests vivos de modelos se omiten cuando no hay servidor/modelo local de prueba.

### Compilar la app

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

La compilación de Xcode copia el motor `llama.cpp` vendorizado dentro del bundle en `Contents/Resources/engine/`.

### Crear un DMG

```bash
./Scripts/package-dmg.sh
open LocalMind.dmg
```

El DMG no está firmado por un certificado de desarrollador ni notarizado. Está pensado para desarrollo local e investigación.

### Carpetas de runtime

LocalMind guarda datos en:

```text
~/Library/Application Support/LocalMind/
```

Entradas importantes:

```text
localmind.sqlite       base de datos local
run/engine.sock        socket UNIX privado de inferencia
run/embed.sock         socket opcional de embeddings
models/                archivos GGUF importados/descargados
```

### Problemas comunes

#### `llama-server not found`

Instálalo primero:

```bash
brew install llama.cpp
./Scripts/bootstrap-llama-cpp.sh
```

#### MiniCPM no arranca

MiniCPM5 usa la arquitectura `minicpm5_moe` y necesita un `llama.cpp` moderno. Comprueba que exista el binario compañero dentro de la app compilada:

```bash
ls .build-app/Build/Products/Debug/LocalMind.app/Contents/Resources/engine/bin/llama-server-next
```

#### Memoria ajustada

Cierra apps grandes, baja el nivel de contexto en Ajustes o usa un quant/modelo menor. En Macs de 16 GB evita cargar Gemma y MiniCPM al mismo tiempo.

#### Proyecto Xcode desactualizado

No edites `LocalMind.xcodeproj` a mano. Edita `project.yml` y ejecuta:

```bash
xcodegen generate
```
