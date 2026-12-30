# Model Guide / Guía de modelos

## English

LocalMind does not include model weights. Download models from their official or trusted repositories and import them as GGUF files.

### Recommended division of labor

| Role | Model | Why |
|---|---|---|
| General assistant | Gemma 4 12B QAT `Q4_0` | Best overall balance for chat, research and general use in testing. |
| Coding specialist | MiniCPM5 15B-A2.5B `Q4_K_M` | Fastest tested model to complete the visible SwiftPM agent benchmark. |
| Tool-calling experiment | Ministral 3 14B `Q4_K_M` | Strong native tool discipline, but slower in interactive use. |

This division is pragmatic, not ideological. MiniCPM is not “better at everything”; Gemma is not “better at coding”. They have different strengths.

### Memory reality on 16 GB Macs

Approximate weight sizes:

- Gemma 4 12B QAT `Q4_0`: 7 GB;
- MiniCPM5 15B-A2.5B `Q4_K_M`: 8.5 GB;
- Ministral 3 14B `Q4_K_M`: 8.2 GB.

Weights are only the starting point. KV cache, Metal buffers, macOS, the app itself and other applications add more memory pressure. On 16 GB, running two large models at once is not a good default.

LocalMind therefore uses explicit model switching rather than invisible automatic routing.

### MiniCPM5 setup

Repository:

```text
openbmb/MiniCPM5-15B-A2.5B-GGUF
```

Benchmarked file:

```text
MiniCPM5-15B-A2.5B-Q4_K_M.gguf
```

SHA-256 of the benchmarked file:

```text
658e7b698a9ad0a7bd061b9a676a48c5c6acc0cf8bb98e327d6b3c8b306cf523
```

Important launch requirements:

- modern `llama.cpp` with `minicpm5_moe` support;
- `--jinja` enabled;
- `--min-p 0`;
- non-thinking mode for the current coding harness;
- 32K context was the successful configuration on a 16 GB test machine.

Why `--min-p 0` matters: the default sampling configuration in `llama.cpp` can make MiniCPM degenerate or repeat. This is one of those small details that completely changes benchmark outcomes.

### MiniCPM thinking mode

Thinking mode was tested and is **not recommended** for the current agent loop. The model often produced a useful diagnosis but consumed the generation budget reasoning instead of emitting the next tool call.

That does not mean the model is bad. It means the harness needs a separate reasoning/action budget or a different orchestration strategy before thinking mode is useful here.

### DSpark speculative decoding

DSpark speculative decoding was also tested. It technically worked, and draft acceptance sometimes reached roughly half of the proposed tokens, but net generation was slower on the 16 GB M4 test machine with memory fitting enabled.

Measured comparison from the experiment:

| Configuration | Decode speed |
|---|---:|
| MiniCPM without draft | 49.4 tok/s |
| DSpark Q8, `n_max=2` | 41.3 tok/s |
| DSpark Q8, `n_max=7` | 35.0 tok/s |
| DSpark Q4, `n_max=2` | 42.6 tok/s |
| DSpark Q4, `n_max=7` | 36.9 tok/s |

Conclusion: speculative decoding is implemented as a technical possibility, but it is not enabled by default.

### Gemma setup

Recommended repository:

```text
google/gemma-4-12B-it-qat-q4_0-gguf
```

Recommended file:

```text
gemma-4-12b-it-qat-q4_0.gguf
```

Example manual download:

```bash
mkdir -p "$HOME/Library/Application Support/LocalMind/models"
curl -L --fail \
  -o "$HOME/Library/Application Support/LocalMind/models/gemma-4-12b-it-qat-q4_0.gguf" \
  "https://huggingface.co/google/gemma-4-12B-it-qat-q4_0-gguf/resolve/main/gemma-4-12b-it-qat-q4_0.gguf"
```

The QAT `Q4_0` build is preferable to a generic community `Q4_K_M` conversion when available because it is trained/quantized for that target. A multimodal projector (`mmproj`) is optional. If manually installing one, name it as a companion of the main model using the same basename plus `.mmproj.gguf`.

### Model licenses

Model weights are not part of LocalMind and are not redistributed here.

- MiniCPM5: check the OpenBMB repository; the benchmarked model is Apache-2.0.
- Ministral: check the Mistral AI repository; the tested model is Apache-2.0.
- Gemma: subject to Google's Gemma terms, not a plain Apache/MIT license.

Always review the license and usage policy of the exact model file you download.

---

## Español

LocalMind no incluye pesos de modelos. Descarga los modelos desde sus repositorios oficiales o confiables e impórtalos como archivos GGUF.

### División recomendada de trabajo

| Rol | Modelo | Por qué |
|---|---|---|
| Asistente general | Gemma 4 12B QAT `Q4_0` | Mejor equilibrio general para chat, investigación y uso cotidiano en las pruebas. |
| Especialista de código | MiniCPM5 15B-A2.5B `Q4_K_M` | Modelo más rápido que completó el benchmark agéntico SwiftPM visible. |
| Experimento de tool-calling | Ministral 3 14B `Q4_K_M` | Buena disciplina nativa de herramientas, pero más lento interactivamente. |

Esta división es pragmática, no ideológica. MiniCPM no es “mejor en todo”; Gemma no es “mejor programando”. Tienen fortalezas distintas.

### Realidad de memoria en Macs de 16 GB

Tamaños aproximados de pesos:

- Gemma 4 12B QAT `Q4_0`: 7 GB;
- MiniCPM5 15B-A2.5B `Q4_K_M`: 8.5 GB;
- Ministral 3 14B `Q4_K_M`: 8.2 GB.

Los pesos son solo el punto de partida. KV cache, buffers Metal, macOS, la propia app y otras aplicaciones añaden presión. En 16 GB no es buena idea tener dos modelos grandes cargados a la vez.

Por eso LocalMind usa cambio explícito de modelo en vez de routing automático invisible.

### Configuración de MiniCPM5

Repositorio:

```text
openbmb/MiniCPM5-15B-A2.5B-GGUF
```

Archivo evaluado:

```text
MiniCPM5-15B-A2.5B-Q4_K_M.gguf
```

SHA-256 del archivo evaluado:

```text
658e7b698a9ad0a7bd061b9a676a48c5c6acc0cf8bb98e327d6b3c8b306cf523
```

Requisitos importantes de arranque:

- `llama.cpp` moderno con soporte `minicpm5_moe`;
- `--jinja` activado;
- `--min-p 0`;
- modo non-thinking para el harness actual;
- contexto 32K fue la configuración exitosa en la Mac de prueba de 16 GB.

Por qué importa `--min-p 0`: el sampling por defecto de `llama.cpp` puede hacer que MiniCPM degenere o repita. Es uno de esos detalles pequeños que cambian completamente el resultado de un benchmark.

### Modo thinking de MiniCPM

El modo thinking fue probado y **no se recomienda** con el ciclo agéntico actual. El modelo producía diagnósticos útiles, pero consumía el presupuesto de generación razonando en vez de emitir el siguiente tool call.

Eso no significa que el modelo sea malo. Significa que el harness necesita presupuestos separados de razonamiento/acción o una orquestación distinta antes de que thinking sea útil aquí.

### Speculative decoding DSpark

DSpark también fue probado. Funcionó técnicamente y la aceptación del draft llegó aproximadamente a la mitad de tokens en algunas configuraciones, pero la generación neta fue más lenta en la Mac M4 de 16 GB con memory fitting activado.

Comparación medida:

| Configuración | Velocidad decode |
|---|---:|
| MiniCPM sin draft | 49.4 tok/s |
| DSpark Q8, `n_max=2` | 41.3 tok/s |
| DSpark Q8, `n_max=7` | 35.0 tok/s |
| DSpark Q4, `n_max=2` | 42.6 tok/s |
| DSpark Q4, `n_max=7` | 36.9 tok/s |

Conclusión: speculative decoding existe como posibilidad técnica, pero no está activado por defecto.

### Configuración de Gemma

Repositorio recomendado:

```text
google/gemma-4-12B-it-qat-q4_0-gguf
```

Archivo recomendado:

```text
gemma-4-12b-it-qat-q4_0.gguf
```

Descarga manual de ejemplo:

```bash
mkdir -p "$HOME/Library/Application Support/LocalMind/models"
curl -L --fail \
  -o "$HOME/Library/Application Support/LocalMind/models/gemma-4-12b-it-qat-q4_0.gguf" \
  "https://huggingface.co/google/gemma-4-12B-it-qat-q4_0-gguf/resolve/main/gemma-4-12b-it-qat-q4_0.gguf"
```

El build QAT `Q4_0` es preferible a una conversión comunitaria genérica `Q4_K_M` cuando esté disponible porque fue entrenado/cuantizado para ese objetivo. Un projector multimodal (`mmproj`) es opcional. Si lo instalas manualmente, nómbralo como compañero del modelo principal usando el mismo basename más `.mmproj.gguf`.

### Licencias de modelos

Los pesos no forman parte de LocalMind y no se redistribuyen aquí.

- MiniCPM5: revisa el repositorio OpenBMB; el modelo evaluado es Apache-2.0.
- Ministral: revisa el repositorio de Mistral AI; el modelo probado es Apache-2.0.
- Gemma: sujeto a los términos Gemma de Google, no a una licencia simple Apache/MIT.

Revisa siempre la licencia y política de uso del archivo exacto que descargues.
