# Contributing / Contribuir

## English

Thank you for helping improve LocalMind. This is an alpha research project, so careful measurement is more valuable than hype.

### Before you start

- Open an issue for large design changes before implementing them.
- Keep pull requests focused. Avoid unrelated refactors.
- Do not commit model weights, DMGs, build products, personal chat logs, memory databases, API keys or secrets.
- Do not weaken tests just to make a benchmark pass.
- Preserve user-facing bilingual behavior where practical.

### Verification

At minimum, run:

```bash
cd Packages/LocalMindCore
swift build
swift test
```

If you modify the app target or `project.yml`, also run:

```bash
xcodegen generate
xcodebuild -project LocalMind.xcodeproj -scheme LocalMind -configuration Debug build
```

Some integration tests require local models or live services and are expected to skip when unavailable. Live model evaluation tests additionally require `LOCALMIND_RUN_LIVE_MODEL_EVALS=1`.

### Benchmark contributions

Good benchmark contributions should include:

- model file name and hash;
- exact quant;
- llama.cpp/server version or build;
- hardware/RAM;
- context size;
- sampling flags;
- fresh-workspace setup;
- final diff;
- independent verification output;
- known failure modes.

Negative results are welcome. A careful negative result is often more useful than an unverified success claim.

### Security-sensitive changes

Changes affecting shell execution, filesystem permissions, autopilot, memory persistence or cloud transmission require extra scrutiny. Explain the threat model in the pull request.

---

## Español

Gracias por ayudar a mejorar LocalMind. Es un proyecto alpha de investigación, así que una medición cuidadosa vale más que el hype.

### Antes de empezar

- Abre un issue para cambios grandes de diseño antes de implementarlos.
- Mantén los pull requests enfocados. Evita refactors no relacionados.
- No subas pesos de modelos, DMGs, productos de build, logs personales de chat, bases de memoria, API keys ni secretos.
- No debilites tests para que un benchmark pase.
- Conserva el comportamiento bilingüe de la interfaz cuando sea práctico.

### Verificación

Como mínimo ejecuta:

```bash
cd Packages/LocalMindCore
swift build
swift test
```

Si modificas el target de la app o `project.yml`, ejecuta también:

```bash
xcodegen generate
xcodebuild -project LocalMind.xcodeproj -scheme LocalMind -configuration Debug build
```

Algunos tests de integración requieren modelos locales o servicios vivos y es esperado que se omitan cuando no estén disponibles. Los tests vivos de evaluación de modelos además requieren `LOCALMIND_RUN_LIVE_MODEL_EVALS=1`.

### Contribuciones de benchmarks

Una buena contribución de benchmark debe incluir:

- nombre y hash del archivo del modelo;
- quant exacto;
- versión/build de llama.cpp/server;
- hardware/RAM;
- tamaño de contexto;
- flags de sampling;
- preparación de workspace limpio;
- diff final;
- salida de verificación independiente;
- modos de fallo conocidos.

Los resultados negativos son bienvenidos. Un resultado negativo cuidadoso suele ser más útil que una afirmación de éxito no verificada.

### Cambios sensibles de seguridad

Los cambios que afecten ejecución shell, permisos de archivos, autopiloto, persistencia de memoria o transmisión a la nube requieren escrutinio adicional. Explica el modelo de amenazas en el pull request.
