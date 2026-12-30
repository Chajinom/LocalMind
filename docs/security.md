# Security and Privacy / Seguridad y privacidad

## English

### Threat model

LocalMind is local-first, but “local-first” does not automatically mean safe. The application combines several sensitive capabilities:

- local file reading and writing;
- shell command execution;
- repository editing;
- memory persistence;
- document/web ingestion;
- macOS app automation;
- optional cloud inference through OpenRouter.

The main risks are:

1. **Prompt injection.** A malicious repository, webpage, document or email can instruct the model to misuse tools.
2. **Unsafe agent actions.** The model may attempt to delete, overwrite or exfiltrate data.
3. **Over-permissive autopilot.** Auto-approved shell commands are still real commands on your Mac.
4. **Data leakage through tools.** Web search, web reading or cloud inference necessarily send some content off-device.
5. **Sensitive memory persistence.** Local memory can accumulate personal facts and should be treated as private data.
6. **Dependency/model provenance.** GGUF files and inference binaries are executable-adjacent supply-chain inputs and must come from trusted sources.

### What LocalMind does by design

- Uses a private UNIX socket for local inference rather than exposing a localhost TCP port.
- Runs `llama-server` as a supervised subprocess so engine crashes do not directly crash the app.
- Stores the optional OpenRouter API key in the macOS Keychain.
- Keeps local chats, memory and embeddings under `~/Library/Application Support/LocalMind/`.
- Requires user approval for sensitive operations in normal mode.
- Blocks a set of obviously destructive or high-risk shell patterns in Code Workshop Autopilot.
- Restricts automatic file edits to the active workspace in Autopilot mode.

### Important limitation

These are application-level guardrails, not a hardened sandbox.

Autopilot can still auto-approve non-destructive-looking shell commands. A command can be harmful without matching a simple destructive pattern. Do not treat the current filters as a complete security boundary.

### Safer usage recommendations

- Start with a disposable directory such as `/tmp/localmind-agent-test`.
- Use git in any real workspace so every agent edit can be inspected and reverted.
- Keep Autopilot off for unfamiliar projects.
- Read permission prompts instead of approving them reflexively.
- Do not ask the agent to inspect directories containing `.env`, SSH keys, browser profiles, password databases or private documents.
- Prefer read-only exploration before allowing edits or shell execution.
- Keep OpenRouter disabled if you need strict local-only behavior.
- Review model hashes and repository provenance before importing GGUF files.
- Periodically inspect and delete memories you do not want persisted.

### OpenRouter/cloud warning

Local models do not require OpenRouter. If you enable OpenRouter:

- prompts and context sent to cloud models leave your Mac;
- usage may incur real cost;
- the privacy behavior depends on OpenRouter and the selected model provider.

LocalMind shows cloud cost accounting, but cost visibility is not a privacy guarantee.

### macOS permissions

Some optional bots can integrate with Mail, Calendar, Reminders, Contacts, Notes, Shortcuts or desktop awareness. macOS will request permission for those domains. Grant only what you actually need.

### Reporting

See `SECURITY.md`. Never publish real secrets or personal data in a security report.

---

## Español

### Modelo de amenazas

LocalMind es local-first, pero “local-first” no significa automáticamente seguro. La aplicación combina varias capacidades sensibles:

- lectura y escritura de archivos locales;
- ejecución de comandos shell;
- edición de repositorios;
- persistencia de memoria;
- ingestión de documentos/web;
- automatización de apps de macOS;
- inferencia opcional en la nube mediante OpenRouter.

Los riesgos principales son:

1. **Prompt injection.** Un repositorio, página web, documento o correo malicioso puede instruir al modelo para que abuse de herramientas.
2. **Acciones agénticas inseguras.** El modelo puede intentar borrar, sobrescribir o exfiltrar datos.
3. **Autopiloto demasiado permisivo.** Los comandos shell autoaprobados siguen siendo comandos reales en tu Mac.
4. **Fuga de datos por herramientas.** Búsqueda web, lectura web o inferencia en nube envían necesariamente contenido fuera del dispositivo.
5. **Persistencia de memoria sensible.** La memoria local puede acumular hechos personales y debe tratarse como dato privado.
6. **Procedencia de dependencias/modelos.** Los GGUF y binarios de inferencia son parte de la cadena de suministro y deben venir de fuentes confiables.

### Qué hace LocalMind por diseño

- Usa un socket UNIX privado para inferencia local en vez de exponer un puerto TCP localhost.
- Ejecuta `llama-server` como subproceso supervisado para que un crash del motor no tumbe directamente la app.
- Guarda la API key opcional de OpenRouter en el Llavero de macOS.
- Mantiene chats, memoria y embeddings locales dentro de `~/Library/Application Support/LocalMind/`.
- Requiere aprobación del usuario para operaciones sensibles en modo normal.
- Bloquea un conjunto de patrones shell obviamente destructivos o de alto riesgo en el Autopiloto del Taller.
- Restringe las ediciones automáticas de archivos al workspace activo en modo Autopiloto.

### Limitación importante

Estos controles son guardrails a nivel de aplicación, no un sandbox endurecido.

El Autopiloto todavía puede autoaprobar comandos shell que parecen no destructivos. Un comando puede ser dañino sin coincidir con un patrón destructivo simple. No trates los filtros actuales como una frontera de seguridad completa.

### Recomendaciones de uso más seguro

- Empieza con una carpeta desechable como `/tmp/localmind-agent-test`.
- Usa git en cualquier workspace real para poder inspeccionar y revertir cada edición.
- Mantén el Autopiloto apagado en proyectos desconocidos.
- Lee los prompts de permisos en vez de aprobarlos por reflejo.
- No pidas al agente inspeccionar carpetas con `.env`, claves SSH, perfiles de navegador, bases de contraseñas o documentos privados.
- Prefiere exploración de solo lectura antes de permitir edición o shell.
- Mantén OpenRouter desactivado si necesitas comportamiento estrictamente local.
- Revisa hashes y procedencia antes de importar GGUF.
- Inspecciona y borra periódicamente memorias que no quieras persistir.

### Advertencia sobre OpenRouter/nube

Los modelos locales no requieren OpenRouter. Si activas OpenRouter:

- los prompts y contexto enviados a modelos de nube salen de tu Mac;
- el uso puede tener costo real;
- la privacidad depende de OpenRouter y del proveedor del modelo elegido.

LocalMind muestra contabilidad de costos, pero visibilidad de costo no es garantía de privacidad.

### Permisos de macOS

Algunos bots opcionales pueden integrarse con Mail, Calendario, Recordatorios, Contactos, Notas, Atajos o conciencia del escritorio. macOS pedirá permiso para esos dominios. Concede solo lo que realmente necesites.

### Reportes

Consulta `SECURITY.md`. Nunca publiques secretos reales ni datos personales en un reporte de seguridad.
