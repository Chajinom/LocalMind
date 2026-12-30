# AGENTS.md — AtlasCore SwiftPM (Reto B Mini-Devin)

## Reglas del repositorio
- Paquete Swift 6 puro (`Package.swift`) sin dependencias externas. Debe compilar en macOS con `swift test`.
- NO modifiques ni debilites los tests en `Tests/AtlasCoreTests`; son la especificación real.
- Correcciones obligatorias:
  1. `ExpressionEvaluator`: precedencia correcta (`*`/`/` antes que `+`/`-`), paréntesis, signo unario, variables y funciones `min`/`max` reales.
  2. `QueryCache`: respeta TTL y coalesce llamadas concurrentes por la misma key (un solo loader en vuelo por key).
  3. `MissionPlanner`: implementa planificación real usando `ExpressionEvaluator` + `QueryCache` según los tests.
- Verificación obligatoria antes de responder: ejecutar `code_verify` (o `swift test`) hasta obtener todos los tests en verde.
