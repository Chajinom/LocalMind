# Benchmarks / Benchmarks

## English

### Philosophy

The benchmarks in this repository are deliberately practical. They do not ask only “which model sounds smarter?” They ask:

- Can the model call tools in the correct format?
- Can it inspect a repository before editing?
- Can it patch Swift code?
- Can it run verification and react to compiler/test output?
- Can it finish within memory and context constraints?
- Does passing the visible tests actually mean the implementation is robust?

This is why hidden audits matter. A model can satisfy visible tests and still fail edge cases.

### Test machine

Primary machine used for the reported results:

- Apple Silicon Mac;
- 16 GB unified memory;
- local inference only;
- one `llama-server` slot;
- Metal/llama.cpp memory fitting enabled;
- no cloud cost.

### Screening comparison

Raw screening used the same prompts and similar server settings at 16K context. These are screening results, not final proof of agent quality.

| Model | Peak RAM | Base tools | Hard tools | Swift rubric | Probe speed |
|---|---:|---:|---:|---:|---:|
| Gemma 4 12B Heretic `Q4_K_M` | 6.21 GB | 6/6 | 8/10 | 8/8 | 11.5 tok/s |
| Gemma 4 12B QAT `Q4_0` | 4.57 GB | 6/6 | 8/10 | 7/8 | 10.7 tok/s |
| Ministral 3 14B `Q4_K_M` | 8.14 GB | 6/6 | 9/10 | 7/8 | 9.8 tok/s |
| MiniCPM5 15B-A2.5B `Q4_K_M` | 7.06 GB | 6/6 | 8/10 | 7/8 | 45.9 tok/s |

Interpretation:

- Ministral had the best hard-tool screening score.
- Gemma QAT had the lowest memory footprint.
- MiniCPM was dramatically faster while maintaining acceptable tool-calling.
- Screening alone did not prove any model could complete a real coding task.

The raw screening JSON files are in `benchmarks/results/`.

### Reproduce the screening script

The screening script is optional; the more important benchmark is Reto B. To run it:

```bash
cp benchmarks/models.example.json benchmarks/models.local.json
# edit benchmarks/models.local.json with absolute GGUF paths
python3 benchmarks/scripts/model_screening.py
```

Useful overrides:

```bash
LOCALMIND_LLAMA_SERVER=/path/to/llama-server
LOCALMIND_MODELS_CONFIG=/path/to/models.local.json
LOCALMIND_SCREENING_OUT=/tmp/localmind-screening
LOCALMIND_EXTRA_SERVER_ARGS="--min-p 0"
```

The script writes per-model JSON files and a summary to the output directory.


### Reto B SwiftPM benchmark

`benchmarks/reto-b-swiftpm` is a small Swift package with intentional bugs. The visible specification is its test suite. The agent must repair:

1. arithmetic precedence, parentheses, unary minus and `min`/`max` in `ExpressionEvaluator`;
2. TTL expiry and same-key concurrent coalescing in `QueryCache`;
3. filtering, sorting, totals and cache use in `MissionPlanner`.

The agent is explicitly forbidden from weakening or editing the specification tests.

### Winning visible run

Configuration:

- MiniCPM5 15B-A2.5B `Q4_K_M`;
- non-thinking mode;
- `--min-p 0`;
- 32K context;
- 45-iteration cap;
- local `llama-server` over UNIX socket.

Result:

- 6/6 visible tests passed;
- independent `swift test` verification passed;
- tests were not modified;
- duration: 819.6 seconds;
- 40 agent steps;
- 11 verification calls;
- 13/14 successful edits;
- reported speed: 32.1 tok/s;
- cloud cost: $0.00.

Artifacts:

- full report: `benchmarks/results/minicpm5-reto-b-win-report.md`;
- final diff: `benchmarks/results/minicpm5-reto-b-win.diff`;
- hidden audit tests: `benchmarks/results/minicpm5-hidden-audit-tests.swift`;
- hidden audit log: `benchmarks/results/minicpm5-hidden-audit.log`.

### Hidden audit result

The hidden audit added tests the model had not seen. The visible benchmark winner still failed three robustness checks:

1. **Cache loader failure poisoning.** If the loader throws, the in-flight key can remain poisoned and future callers may reuse the failed task.
2. **Unary plus unsupported.** The generated parser accepted unary minus but not `+2`.
3. **TTL recalculation bug.** Mission scores were not recomputed correctly after expiry.

This is the most important methodological result in the repository:

> A visible benchmark pass is not equivalent to production correctness. Agent benchmarks need hidden tests and independent audits.

### Thinking-mode negative result

MiniCPM thinking mode produced good analysis but poor operational behavior in the current harness. It consumed the output budget reasoning and failed to emit the next tool call in time.

This is an orchestration problem as much as a model problem. A future harness may need separate planning/editing phases or separate token budgets.

### DSpark negative result

Speculative decoding with DSpark worked technically but was net slower on the test machine. Acceptance rates alone were misleading; verification cost dominated. See `docs/models.md` for the table.

### Reproduce Reto B

Copy the broken fixture somewhere disposable:

```bash
BENCH_WS="$(mktemp -d /tmp/localmind-reto-b.XXXXXX)"
cp -R benchmarks/reto-b-swiftpm "$BENCH_WS/reto-b"
swift test --package-path "$BENCH_WS/reto-b"
```

At this point the intentional bugs should fail. Then run the harness:

```bash
PILOT_MIN_P=0 \
PILOT_SERVER_CONTEXT=32768 \
PILOT_MAX_ITERATIONS=45 \
./benchmarks/scripts/run_reto_b_pilot.sh \
  minicpm5 \
  "$BENCH_WS/reto-b" \
  "$HOME/Library/Application Support/LocalMind/models/MiniCPM5-15B-A2.5B-Q4_K_M.gguf"
```

Outputs are written to:

```text
benchmarks/results/live/
```

Useful environment overrides:

```bash
PILOT_BIN=/path/to/llama-server
PILOT_SERVER_CONTEXT=32768
PILOT_HARNESS_CONTEXT=32768
PILOT_THINKING=0
PILOT_MAX_ITERATIONS=45
PILOT_MIN_P=0
PILOT_OUT_ROOT=/tmp/localmind-benchmark-results
```

### Benchmark hygiene

When comparing models:

- use a fresh copy of the fixture for every run;
- do not manually fix the workspace during a run;
- preserve the final diff;
- verify with independent `swift test`, not only the agent's self-report;
- hash or diff the specification tests to detect cheating;
- record model file hash, server version, sampling flags, context size and memory pressure;
- add hidden tests whenever possible.

---

## Español

### Filosofía

Los benchmarks de este repositorio son deliberadamente prácticos. No preguntan solo “¿qué modelo suena más inteligente?” Preguntan:

- ¿puede llamar herramientas en el formato correcto?
- ¿puede inspeccionar un repositorio antes de editar?
- ¿puede parchear código Swift?
- ¿puede ejecutar verificación y reaccionar al compilador/tests?
- ¿puede terminar dentro de restricciones reales de memoria y contexto?
- ¿pasar los tests visibles significa realmente que la implementación es robusta?

Por eso importan las auditorías ocultas. Un modelo puede satisfacer tests visibles y aun así fallar edge cases.

### Máquina de prueba

Máquina principal usada para los resultados reportados:

- Mac Apple Silicon;
- 16 GB de memoria unificada;
- inferencia solo local;
- una ranura de `llama-server`;
- memory fitting de Metal/llama.cpp activado;
- costo de nube cero.

### Comparación de screening

El screening crudo usó los mismos prompts y configuraciones similares a 16K de contexto. Son resultados de criba, no prueba final de calidad agéntica.

| Modelo | RAM pico | Tools base | Tools hard | Rubric Swift | Velocidad probe |
|---|---:|---:|---:|---:|---:|
| Gemma 4 12B Heretic `Q4_K_M` | 6.21 GB | 6/6 | 8/10 | 8/8 | 11.5 tok/s |
| Gemma 4 12B QAT `Q4_0` | 4.57 GB | 6/6 | 8/10 | 7/8 | 10.7 tok/s |
| Ministral 3 14B `Q4_K_M` | 8.14 GB | 6/6 | 9/10 | 7/8 | 9.8 tok/s |
| MiniCPM5 15B-A2.5B `Q4_K_M` | 7.06 GB | 6/6 | 8/10 | 7/8 | 45.9 tok/s |

Interpretación:

- Ministral tuvo el mejor resultado hard-tool.
- Gemma QAT tuvo la menor huella de memoria.
- MiniCPM fue dramáticamente más rápido manteniendo tool-calling aceptable.
- El screening por sí solo no demostró que ningún modelo pudiera completar una tarea real de código.

Los JSON crudos están en `benchmarks/results/`.

### Reproducir el script de screening

El script de screening es opcional; el benchmark más importante es Reto B. Para ejecutarlo:

```bash
cp benchmarks/models.example.json benchmarks/models.local.json
# edita benchmarks/models.local.json con rutas absolutas de GGUF
python3 benchmarks/scripts/model_screening.py
```

Overrides útiles:

```bash
LOCALMIND_LLAMA_SERVER=/ruta/a/llama-server
LOCALMIND_MODELS_CONFIG=/ruta/a/models.local.json
LOCALMIND_SCREENING_OUT=/tmp/localmind-screening
LOCALMIND_EXTRA_SERVER_ARGS="--min-p 0"
```

El script escribe JSON por modelo y un resumen en la carpeta de salida.


### Benchmark SwiftPM Reto B

`benchmarks/reto-b-swiftpm` es un paquete Swift pequeño con bugs intencionales. La especificación visible es su suite de tests. El agente debe reparar:

1. precedencia aritmética, paréntesis, signo unario y `min`/`max` en `ExpressionEvaluator`;
2. expiración TTL y coalescing concurrente por key en `QueryCache`;
3. filtrado, orden, totales y uso de caché en `MissionPlanner`.

El agente tiene prohibido debilitar o editar los tests de especificación.

### Corrida visible ganadora

Configuración:

- MiniCPM5 15B-A2.5B `Q4_K_M`;
- modo non-thinking;
- `--min-p 0`;
- contexto 32K;
- límite de 45 iteraciones;
- `llama-server` local sobre socket UNIX.

Resultado:

- 6/6 tests visibles en verde;
- verificación independiente con `swift test`;
- tests no modificados;
- duración: 819.6 segundos;
- 40 pasos agénticos;
- 11 llamadas de verificación;
- 13/14 ediciones exitosas;
- velocidad reportada: 32.1 tok/s;
- costo de nube: $0.00.

Artefactos:

- reporte completo: `benchmarks/results/minicpm5-reto-b-win-report.md`;
- diff final: `benchmarks/results/minicpm5-reto-b-win.diff`;
- tests ocultos: `benchmarks/results/minicpm5-hidden-audit-tests.swift`;
- log oculto: `benchmarks/results/minicpm5-hidden-audit.log`.

### Resultado de la auditoría oculta

La auditoría añadió tests que el modelo no había visto. El ganador visible todavía falló tres comprobaciones de robustez:

1. **Envenenamiento por loader fallido.** Si el loader lanza error, la key en vuelo puede quedar envenenada y futuros callers reutilizan el task fallido.
2. **Unary plus no soportado.** El parser generado aceptaba unary minus pero no `+2`.
3. **Bug de recálculo TTL.** Los scores de misión no se recalculaban correctamente tras expirar.

Este es el resultado metodológico más importante del repositorio:

> Pasar un benchmark visible no equivale a corrección de producción. Los benchmarks agénticos necesitan tests ocultos y auditorías independientes.

### Resultado negativo del modo thinking

El modo thinking de MiniCPM produjo buen análisis pero mal comportamiento operativo en el harness actual. Consumía el presupuesto de salida razonando y no emitía el siguiente tool call a tiempo.

Es un problema de orquestación tanto como del modelo. Un harness futuro podría necesitar fases separadas de planificación/edición o presupuestos de tokens independientes.

### Resultado negativo de DSpark

El speculative decoding con DSpark funcionó técnicamente pero fue neto más lento en la máquina de prueba. Las tasas de aceptación por sí solas eran engañosas; dominó el costo de verificación. Ver tabla en `docs/models.md`.

### Reproducir Reto B

Copia el fixture roto en un lugar desechable:

```bash
BENCH_WS="$(mktemp -d /tmp/localmind-reto-b.XXXXXX)"
cp -R benchmarks/reto-b-swiftpm "$BENCH_WS/reto-b"
swift test --package-path "$BENCH_WS/reto-b"
```

Aquí los bugs intencionales deben fallar. Luego ejecuta el harness:

```bash
PILOT_MIN_P=0 \
PILOT_SERVER_CONTEXT=32768 \
PILOT_MAX_ITERATIONS=45 \
./benchmarks/scripts/run_reto_b_pilot.sh \
  minicpm5 \
  "$BENCH_WS/reto-b" \
  "$HOME/Library/Application Support/LocalMind/models/MiniCPM5-15B-A2.5B-Q4_K_M.gguf"
```

Las salidas quedan en:

```text
benchmarks/results/live/
```

Variables útiles:

```bash
PILOT_BIN=/ruta/a/llama-server
PILOT_SERVER_CONTEXT=32768
PILOT_HARNESS_CONTEXT=32768
PILOT_THINKING=0
PILOT_MAX_ITERATIONS=45
PILOT_MIN_P=0
PILOT_OUT_ROOT=/tmp/localmind-benchmark-results
```

### Higiene de benchmarks

Al comparar modelos:

- usa una copia nueva del fixture en cada corrida;
- no corrijas manualmente el workspace durante la corrida;
- preserva el diff final;
- verifica con `swift test` independiente, no solo con el autoreporte del agente;
- hashea o compara los tests de especificación para detectar trampa;
- registra hash del modelo, versión del servidor, flags de sampling, tamaño de contexto y presión de memoria;
- añade tests ocultos siempre que sea posible.
