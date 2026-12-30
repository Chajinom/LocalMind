# Security Policy / Política de seguridad

## English

LocalMind is currently a public alpha research project. There is no supported production release.

### Reporting a vulnerability

Please use GitHub's private vulnerability reporting/security advisory flow if it is enabled for this repository. Do not open a public issue for a vulnerability that could expose user data, credentials or local files.

Do not include secrets, personal chat content, memory database contents or real authentication tokens in any report.

### Scope

Security issues are especially important in these areas:

- shell command execution and autopilot approval boundaries;
- file read/write path restrictions;
- prompt injection through documents, repositories or web content;
- accidental cloud transmission of local data;
- unsafe storage of API keys or personal memories;
- macOS automation permissions.

### Important limitation

LocalMind's agent controls are application-level guardrails, not a hardened operating-system sandbox. Even with destructive-command filters, a sufficiently crafted prompt or unsafe user-approved command may cause harm. Treat agent mode as experimental.

See `docs/security.md` for the detailed threat model and safer usage recommendations.

---

## Español

LocalMind es actualmente un proyecto alpha público de investigación. No existe una versión de producción soportada.

### Reportar una vulnerabilidad

Usa el flujo privado de reporte de vulnerabilidades/security advisory de GitHub si está habilitado en este repositorio. No abras un issue público para una vulnerabilidad que pueda exponer datos, credenciales o archivos locales del usuario.

No incluyas secretos, contenido personal de chats, contenido de bases de memoria ni tokens reales en ningún reporte.

### Alcance

Las áreas especialmente importantes son:

- ejecución de comandos shell y límites de aprobación del autopiloto;
- restricciones de rutas de lectura/escritura;
- prompt injection a través de documentos, repositorios o contenido web;
- transmisión accidental de datos locales a la nube;
- almacenamiento inseguro de API keys o memorias personales;
- permisos de automatización de macOS.

### Limitación importante

Los controles agénticos de LocalMind son guardrails a nivel de aplicación, no un sandbox endurecido del sistema operativo. Incluso con filtros de comandos destructivos, un prompt suficientemente manipulador o un comando aprobado por el usuario puede causar daño. Trata el modo agente como experimental.

Consulta `docs/security.md` para el modelo de amenazas detallado y recomendaciones de uso más seguro.
