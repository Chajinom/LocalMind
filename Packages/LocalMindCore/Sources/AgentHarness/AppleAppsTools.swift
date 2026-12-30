import Foundation
import CoreDomain
#if canImport(EventKit)
import EventKit
#endif
#if canImport(Contacts)
import Contacts
#endif

// MARK: - Native Apple Apps Tool Suite (Calendar, Reminders, Contacts, Notes, Mail Extended, Shortcuts)

public enum AppleAppsTools {
    public static func all() -> [any AgentTool] {
        [
            CalendarEventsTool(),
            CalendarCreateEventTool(),
            CalendarDeleteEventTool(),
            RemindersListTool(),
            RemindersCreateTool(),
            RemindersCompleteTool(),
            ContactsSearchTool(),
            NotesListTool(),
            NotesReadTool(),
            NotesCreateTool(),
            MailSearchMessagesTool(),
            MailReadMessageTool(),
            MailCreateDraftTool(),
            ShortcutsListTool(),
            ShortcutsRunTool(),
        ]
    }

    // MARK: - Shared Helpers

    static func escapeAppleScript(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\n", with: "\\n")
    }

    static func parseISODate(_ raw: String) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let isoFull = ISO8601DateFormatter()
        isoFull.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = isoFull.date(from: trimmed) { return d }

        let isoStd = ISO8601DateFormatter()
        isoStd.formatOptions = [.withInternetDateTime]
        if let d = isoStd.date(from: trimmed) { return d }

        let formats = [
            "yyyy-MM-dd'T'HH:mm:ss",
            "yyyy-MM-dd'T'HH:mm",
            "yyyy-MM-dd HH:mm:ss",
            "yyyy-MM-dd HH:mm",
            "yyyy-MM-dd",
        ]
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = .current
        for fmt in formats {
            df.dateFormat = fmt
            if let d = df.date(from: trimmed) { return d }
        }
        return nil
    }

    static func formatDisplayDate(_ date: Date) -> String {
        let df = DateFormatter()
        df.locale = Locale(identifier: "es_ES")
        df.timeZone = .current
        df.dateFormat = "EEE dd MMM yyyy · HH:mm"
        return df.string(from: date)
    }

    static func runProcess(
        executable: String,
        arguments: [String],
        stdinText: String? = nil,
        timeoutSeconds: TimeInterval = 15
    ) -> (exitCode: Int32, stdout: String, stderr: String, timedOut: Bool) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments

        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        if let stdinText {
            let inPipe = Pipe()
            process.standardInput = inPipe
            if let data = stdinText.data(using: .utf8) {
                inPipe.fileHandleForWriting.write(data)
            }
            try? inPipe.fileHandleForWriting.close()
        }

        do {
            try process.run()
        } catch {
            return (-1, "", error.localizedDescription, false)
        }

        let deadline = Date().addingTimeInterval(timeoutSeconds)
        var timedOut = false
        while process.isRunning {
            if Date() > deadline {
                timedOut = true
                process.terminate()
                usleep(120_000)
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                break
            }
            usleep(25_000)
        }
        process.waitUntilExit()

        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        return (
            process.terminationStatus,
            String(decoding: outData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines),
            String(decoding: errData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines),
            timedOut
        )
    }

    static func runAppleScript(_ script: String, timeoutSeconds: TimeInterval = 18) -> (ok: Bool, output: String) {
        let res = runProcess(
            executable: "/usr/bin/osascript",
            arguments: ["-"],
            stdinText: script,
            timeoutSeconds: timeoutSeconds
        )
        if res.timedOut {
            return (false, "Tiempo agotado (\(Int(timeoutSeconds))s) esperando respuesta de la app de macOS.")
        }
        if res.exitCode != 0 {
            let err = res.stderr.isEmpty ? "osascript devolvió código \(res.exitCode)" : res.stderr
            return (false, err)
        }
        return (true, res.stdout)
    }
}

// MARK: - 1. Calendar (EventKit)

public struct CalendarEventsTool: AgentTool {
    public let descriptor = ToolDescriptor(
        name: "calendar_events",
        description: "Consulta los calendarios y eventos de Apple Calendar en un rango de fechas (por defecto desde hoy hasta los próximos 7 días).",
        parametersJSON: #"""
        {
          "type": "object",
          "properties": {
            "days_back": { "type": "integer", "description": "Días hacia atrás desde hoy (default: 0)." },
            "days_ahead": { "type": "integer", "description": "Días hacia adelante desde hoy (default: 7, máx 90)." },
            "start_date": { "type": "string", "description": "Opcional. Fecha inicio ISO (ej. '2026-12-06')." },
            "end_date": { "type": "string", "description": "Opcional. Fecha fin ISO (ej. '2026-12-14')." },
            "calendar_name": { "type": "string", "description": "Opcional. Filtra por nombre de calendario." }
          }
        }
        """#,
        permissionTier: .greenAuto
    )

    public init() {}

    public func summarize(arguments: [String: Any]) -> (summary: String, preview: String?) {
        let days = (arguments["days_ahead"] as? Int) ?? 7
        return ("Eventos próximos \(days)d", nil)
    }

    public func execute(arguments: [String: Any]) async throws -> String {
        #if canImport(EventKit)
        let store = EKEventStore()
        let granted: Bool
        do {
            granted = try await store.requestFullAccessToEvents()
        } catch {
            return "Permiso de Calendario requerido: \(error.localizedDescription). Actívalo en Ajustes del Sistema → Privacidad y Seguridad → Calendarios."
        }
        guard granted else {
            return "Permiso denegado para Calendario. Actívalo en Ajustes del Sistema → Privacidad y Seguridad → Calendarios → LocalMind."
        }

        let now = Date()
        let cal = Calendar.current
        let daysBack = min(max((arguments["days_back"] as? Int) ?? 0, 0), 60)
        let daysAhead = min(max((arguments["days_ahead"] as? Int) ?? 7, 1), 90)
        let start = (arguments["start_date"] as? String).flatMap(AppleAppsTools.parseISODate)
            ?? cal.startOfDay(for: cal.date(byAdding: .day, value: -daysBack, to: now) ?? now)
        let end = (arguments["end_date"] as? String).flatMap(AppleAppsTools.parseISODate)
            ?? cal.date(byAdding: .day, value: daysAhead, to: cal.startOfDay(for: now))
            ?? now.addingTimeInterval(Double(daysAhead) * 86_400)

        let filterCal = (arguments["calendar_name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let allCalendars = store.calendars(for: .event)
        let targetCalendars: [EKCalendar]
        if let filterCal, !filterCal.isEmpty {
            targetCalendars = allCalendars.filter { $0.title.lowercased().contains(filterCal) }
        } else {
            targetCalendars = allCalendars
        }

        let predicate = store.predicateForEvents(withStart: start, end: end, calendars: targetCalendars.isEmpty ? nil : targetCalendars)
        let events = store.events(matching: predicate).sorted { $0.startDate < $1.startDate }

        let calNames = allCalendars.map(\.title).sorted().joined(separator: ", ")
        guard !events.isEmpty else {
            return "No hay eventos en Calendario entre \(AppleAppsTools.formatDisplayDate(start)) y \(AppleAppsTools.formatDisplayDate(end)).\nCalendarios disponibles: \(calNames)"
        }

        var lines: [String] = [
            "CALENDARIO (\(events.count) eventos del \(AppleAppsTools.formatDisplayDate(start)) al \(AppleAppsTools.formatDisplayDate(end))):",
            "Calendarios: \(calNames)",
            ""
        ]
        for ev in events.prefix(60) {
            let when = ev.isAllDay
                ? "\(AppleAppsTools.formatDisplayDate(ev.startDate).prefix(15)) (Todo el día)"
                : "\(AppleAppsTools.formatDisplayDate(ev.startDate)) – \(AppleAppsTools.formatDisplayDate(ev.endDate))"
            let loc = (ev.location?.isEmpty == false) ? " | 📍 \(ev.location!)" : ""
            let idStr = ev.eventIdentifier ?? ""
            lines.append("• [\(ev.calendar.title)] \(ev.title ?? "(Sin título)") — \(when)\(loc) [id: \(idStr)]")
        }
        return lines.joined(separator: "\n")
        #else
        return "EventKit no disponible en esta plataforma."
        #endif
    }
}

public struct CalendarCreateEventTool: AgentTool {
    public let descriptor = ToolDescriptor(
        name: "calendar_create_event",
        description: "Crea un nuevo evento en Apple Calendar. Requiere aprobación explícita del usuario antes de guardarlo.",
        parametersJSON: #"""
        {
          "type": "object",
          "properties": {
            "title": { "type": "string", "description": "Título del evento." },
            "start_iso": { "type": "string", "description": "Inicio en formato ISO (ej. '2026-12-07T09:00:00' o '2026-12-07 09:00')." },
            "end_iso": { "type": "string", "description": "Opcional. Fin en formato ISO (por defecto +1 hora)." },
            "calendar_name": { "type": "string", "description": "Opcional. Nombre del calendario destino." },
            "location": { "type": "string", "description": "Opcional. Ubicación o enlace." },
            "notes": { "type": "string", "description": "Opcional. Notas del evento." },
            "all_day": { "type": "boolean", "description": "Opcional. Evento de todo el día." }
          },
          "required": ["title", "start_iso"]
        }
        """#,
        permissionTier: .redExplicitApproval
    )

    public init() {}

    public func summarize(arguments: [String: Any]) -> (summary: String, preview: String?) {
        let title = (arguments["title"] as? String) ?? "Evento"
        let start = (arguments["start_iso"] as? String) ?? ""
        return ("Crear: \(title)", "Inicio: \(start)")
    }

    public func execute(arguments: [String: Any]) async throws -> String {
        #if canImport(EventKit)
        let title = ((arguments["title"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let startRaw = ((arguments["start_iso"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, let startDate = AppleAppsTools.parseISODate(startRaw) else {
            return "Error: `title` y `start_iso` válidos son obligatorios (ej. '2026-12-07 09:00')."
        }
        let endDate = (arguments["end_iso"] as? String).flatMap(AppleAppsTools.parseISODate)
            ?? startDate.addingTimeInterval(3600)

        let store = EKEventStore()
        let granted = try await store.requestFullAccessToEvents()
        guard granted else {
            return "Permiso denegado para Calendario."
        }

        let event = EKEvent(eventStore: store)
        event.title = title
        event.startDate = startDate
        event.endDate = max(endDate, startDate.addingTimeInterval(300))
        event.isAllDay = (arguments["all_day"] as? Bool) ?? false
        event.location = arguments["location"] as? String
        event.notes = arguments["notes"] as? String

        if let calName = (arguments["calendar_name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !calName.isEmpty,
           let matched = store.calendars(for: .event).first(where: { $0.title.localizedCaseInsensitiveContains(calName) }) {
            event.calendar = matched
        } else {
            event.calendar = store.defaultCalendarForNewEvents ?? store.calendars(for: .event).first
        }

        try store.save(event, span: .thisEvent)
        return "Evento '\(title)' creado en [\(event.calendar.title)] el \(AppleAppsTools.formatDisplayDate(startDate)) [id: \(event.eventIdentifier ?? "")]."
        #else
        return "EventKit no disponible."
        #endif
    }
}

public struct CalendarDeleteEventTool: AgentTool {
    public let descriptor = ToolDescriptor(
        name: "calendar_delete_event",
        description: "Elimina un evento de Apple Calendar por su `event_id`. Siempre requiere aprobación humana explícita.",
        parametersJSON: #"""
        {
          "type": "object",
          "properties": {
            "event_id": { "type": "string", "description": "ID exacto del evento obtenido con `calendar_events`." }
          },
          "required": ["event_id"]
        }
        """#,
        permissionTier: .redExplicitApproval
    )

    public init() {}

    public func summarize(arguments: [String: Any]) -> (summary: String, preview: String?) {
        let id = (arguments["event_id"] as? String) ?? ""
        return ("Eliminar evento", "event_id: \(id)")
    }

    public func execute(arguments: [String: Any]) async throws -> String {
        #if canImport(EventKit)
        let eventID = ((arguments["event_id"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !eventID.isEmpty else { return "Error: `event_id` es obligatorio." }
        let store = EKEventStore()
        let granted = try await store.requestFullAccessToEvents()
        guard granted else { return "Permiso denegado para Calendario." }
        guard let ev = store.event(withIdentifier: eventID) else {
            return "No se encontró ningún evento con id '\(eventID)'."
        }
        let title = ev.title ?? "(Sin título)"
        try store.remove(ev, span: .thisEvent)
        return "Evento '\(title)' eliminado correctamente."
        #else
        return "EventKit no disponible."
        #endif
    }
}

// MARK: - 2. Reminders (EventKit)

private struct ReminderSnapshot: Sendable {
    let id: String
    let title: String
    let listName: String
    let isCompleted: Bool
    let dueDate: Date?
    let notes: String?
}

public struct RemindersListTool: AgentTool {
    public let descriptor = ToolDescriptor(
        name: "reminders_list",
        description: "Lista los recordatorios pendientes (o todos) de Apple Reminders con su lista, fecha de vencimiento e ID.",
        parametersJSON: #"""
        {
          "type": "object",
          "properties": {
            "list_name": { "type": "string", "description": "Opcional. Filtra por nombre de lista." },
            "include_completed": { "type": "boolean", "description": "Si es true, incluye también los ya completados (default: false)." }
          }
        }
        """#,
        permissionTier: .greenAuto
    )

    public init() {}

    public func summarize(arguments: [String: Any]) -> (summary: String, preview: String?) {
        let list = (arguments["list_name"] as? String) ?? "todas las listas"
        return ("Recordatorios (\(list))", nil)
    }

    public func execute(arguments: [String: Any]) async throws -> String {
        #if canImport(EventKit)
        let store = EKEventStore()
        let granted: Bool
        do {
            granted = try await store.requestFullAccessToReminders()
        } catch {
            return "Permiso de Recordatorios requerido: \(error.localizedDescription). Actívalo en Ajustes del Sistema → Privacidad y Seguridad → Recordatorios."
        }
        guard granted else {
            return "Permiso denegado para Recordatorios. Actívalo en Ajustes del Sistema → Privacidad y Seguridad → Recordatorios → LocalMind."
        }

        let includeCompleted = (arguments["include_completed"] as? Bool) ?? false
        let filterList = (arguments["list_name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let allLists = store.calendars(for: .reminder)
        let targetLists: [EKCalendar]? = {
            guard let filterList, !filterList.isEmpty else { return nil }
            let matched = allLists.filter { $0.title.localizedCaseInsensitiveContains(filterList) }
            return matched.isEmpty ? nil : matched
        }()

        let predicate = includeCompleted
            ? store.predicateForReminders(in: targetLists)
            : store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: targetLists)

        let snapshots: [ReminderSnapshot] = await withCheckedContinuation { cont in
            store.fetchReminders(matching: predicate) { reminders in
                let mapped = (reminders ?? []).map { r in
                    ReminderSnapshot(
                        id: r.calendarItemIdentifier,
                        title: r.title ?? "(Sin título)",
                        listName: r.calendar.title,
                        isCompleted: r.isCompleted,
                        dueDate: r.dueDateComponents?.date,
                        notes: r.notes
                    )
                }
                cont.resume(returning: mapped)
            }
        }

        let listNames = allLists.map(\.title).sorted().joined(separator: ", ")
        guard !snapshots.isEmpty else {
            return "No hay recordatorios pendientes.\nListas disponibles: \(listNames)"
        }

        var lines: [String] = [
            "RECORDATORIOS (\(snapshots.count) encontrados · Listas: \(listNames)):",
            ""
        ]
        for r in snapshots.prefix(60) {
            let mark = r.isCompleted ? "[x]" : "[ ]"
            let due = r.dueDate.map { " · vence: \(AppleAppsTools.formatDisplayDate($0))" } ?? ""
            lines.append("\(mark) [\(r.listName)] \(r.title)\(due) [id: \(r.id)]")
        }
        return lines.joined(separator: "\n")
        #else
        return "EventKit no disponible."
        #endif
    }
}

public struct RemindersCreateTool: AgentTool {
    public let descriptor = ToolDescriptor(
        name: "reminders_create",
        description: "Crea un nuevo recordatorio en Apple Reminders. Requiere aprobación del usuario.",
        parametersJSON: #"""
        {
          "type": "object",
          "properties": {
            "title": { "type": "string", "description": "Texto del recordatorio." },
            "list_name": { "type": "string", "description": "Opcional. Lista destino." },
            "due_iso": { "type": "string", "description": "Opcional. Fecha/hora de vencimiento ISO (ej. '2026-12-07 10:00')." },
            "notes": { "type": "string", "description": "Opcional. Notas adicionales." }
          },
          "required": ["title"]
        }
        """#,
        permissionTier: .redExplicitApproval
    )

    public init() {}

    public func summarize(arguments: [String: Any]) -> (summary: String, preview: String?) {
        let title = (arguments["title"] as? String) ?? "Recordatorio"
        let due = (arguments["due_iso"] as? String)
        return ("Recordatorio: \(title)", due.map { "Vence: \($0)" })
    }

    public func execute(arguments: [String: Any]) async throws -> String {
        #if canImport(EventKit)
        let title = ((arguments["title"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return "Error: `title` es obligatorio." }

        let store = EKEventStore()
        let granted = try await store.requestFullAccessToReminders()
        guard granted else { return "Permiso denegado para Recordatorios." }

        let reminder = EKReminder(eventStore: store)
        reminder.title = title
        reminder.notes = arguments["notes"] as? String
        if let dueRaw = arguments["due_iso"] as? String, let due = AppleAppsTools.parseISODate(dueRaw) {
            reminder.dueDateComponents = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: due)
        }
        if let listName = (arguments["list_name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !listName.isEmpty,
           let matched = store.calendars(for: .reminder).first(where: { $0.title.localizedCaseInsensitiveContains(listName) }) {
            reminder.calendar = matched
        } else {
            reminder.calendar = store.defaultCalendarForNewReminders() ?? store.calendars(for: .reminder).first
        }

        try store.save(reminder, commit: true)
        return "Recordatorio '\(title)' guardado en [\(reminder.calendar.title)] [id: \(reminder.calendarItemIdentifier)]."
        #else
        return "EventKit no disponible."
        #endif
    }
}

public struct RemindersCompleteTool: AgentTool {
    public let descriptor = ToolDescriptor(
        name: "reminders_complete",
        description: "Marca un recordatorio como completado usando su `reminder_id`. Requiere aprobación del usuario.",
        parametersJSON: #"""
        {
          "type": "object",
          "properties": {
            "reminder_id": { "type": "string", "description": "ID del recordatorio obtenido con `reminders_list`." }
          },
          "required": ["reminder_id"]
        }
        """#,
        permissionTier: .redExplicitApproval
    )

    public init() {}

    public func summarize(arguments: [String: Any]) -> (summary: String, preview: String?) {
        let id = (arguments["reminder_id"] as? String) ?? ""
        return ("Completar recordatorio", "id: \(id)")
    }

    public func execute(arguments: [String: Any]) async throws -> String {
        #if canImport(EventKit)
        let id = ((arguments["reminder_id"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else { return "Error: `reminder_id` es obligatorio." }
        let store = EKEventStore()
        let granted = try await store.requestFullAccessToReminders()
        guard granted else { return "Permiso denegado para Recordatorios." }
        guard let item = store.calendarItem(withIdentifier: id) as? EKReminder else {
            return "No se encontró el recordatorio '\(id)'."
        }
        item.isCompleted = true
        item.completionDate = Date()
        try store.save(item, commit: true)
        return "Recordatorio '\(item.title ?? id)' marcado como completado."
        #else
        return "EventKit no disponible."
        #endif
    }
}

// MARK: - 3. Contacts (Contacts.framework)

public struct ContactsSearchTool: AgentTool {
    public let descriptor = ToolDescriptor(
        name: "contacts_search",
        description: "Busca personas en Contactos de macOS por nombre, correo o teléfono (solo lectura).",
        parametersJSON: #"""
        {
          "type": "object",
          "properties": {
            "query": { "type": "string", "description": "Nombre, apellido o correo a buscar." },
            "limit": { "type": "integer", "description": "Máximo de resultados (default: 15)." }
          },
          "required": ["query"]
        }
        """#,
        permissionTier: .greenAuto
    )

    public init() {}

    public func summarize(arguments: [String: Any]) -> (summary: String, preview: String?) {
        ("Buscar contacto: \((arguments["query"] as? String) ?? "")", nil)
    }

    public func execute(arguments: [String: Any]) async throws -> String {
        #if canImport(Contacts)
        let query = ((arguments["query"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return "Error: `query` es obligatorio." }
        let limit = min(max((arguments["limit"] as? Int) ?? 15, 1), 40)

        let store = CNContactStore()
        let granted = try await store.requestAccess(for: .contacts)
        guard granted else {
            return "Permiso denegado para Contactos. Actívalo en Ajustes del Sistema → Privacidad y Seguridad → Contactos → LocalMind."
        }

        let keys: [CNKeyDescriptor] = [
            CNContactGivenNameKey as CNKeyDescriptor,
            CNContactFamilyNameKey as CNKeyDescriptor,
            CNContactOrganizationNameKey as CNKeyDescriptor,
            CNContactEmailAddressesKey as CNKeyDescriptor,
            CNContactPhoneNumbersKey as CNKeyDescriptor,
        ]
        let predicate = CNContact.predicateForContacts(matchingName: query)
        let contacts = try store.unifiedContacts(matching: predicate, keysToFetch: keys)
        guard !contacts.isEmpty else {
            return "No se encontraron contactos para '\(query)'."
        }

        var lines = ["CONTACTOS (\(contacts.count) resultados para '\(query)'):"]
        for c in contacts.prefix(limit) {
            let full = [c.givenName, c.familyName].filter { !$0.isEmpty }.joined(separator: " ")
            let name = full.isEmpty ? c.organizationName : full
            let emails = c.emailAddresses.map { $0.value as String }.joined(separator: ", ")
            let phones = c.phoneNumbers.map { $0.value.stringValue }.joined(separator: ", ")
            lines.append("• \(name)\(emails.isEmpty ? "" : " | ✉️ \(emails)")\(phones.isEmpty ? "" : " | 📞 \(phones)")")
        }
        return lines.joined(separator: "\n")
        #else
        return "Contacts no disponible."
        #endif
    }
}

// MARK: - 4. Apple Notes (AppleScript)

public struct NotesListTool: AgentTool {
    public let descriptor = ToolDescriptor(
        name: "notes_list",
        description: "Lista las notas recientes de Apple Notes (título, carpeta y fecha de modificación).",
        parametersJSON: #"""
        {
          "type": "object",
          "properties": {
            "query": { "type": "string", "description": "Opcional. Filtra notas cuyo título contenga este texto." },
            "limit": { "type": "integer", "description": "Máximo de notas a listar (default: 30)." }
          }
        }
        """#,
        permissionTier: .greenAuto
    )

    public init() {}

    public func summarize(arguments: [String: Any]) -> (summary: String, preview: String?) {
        let q = (arguments["query"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return (q.isEmpty ? "Listar Apple Notes" : "Buscar notas: \(q)", nil)
    }

    public func execute(arguments: [String: Any]) async throws -> String {
        let query = ((arguments["query"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let limit = min(max((arguments["limit"] as? Int) ?? 30, 1), 80)

        let script = """
        tell application "Notes"
            set outLines to {}
            repeat with f in folders
                set fName to name of f
                try
                    set noteNames to name of notes of f
                    repeat with nName in noteNames
                        set end of outLines to (fName & "|||" & (nName as text))
                    end repeat
                end try
            end repeat
            set AppleScript's text item delimiters to linefeed
            return outLines as text
        end tell
        """
        let res = AppleAppsTools.runAppleScript(script, timeoutSeconds: 18)
        guard res.ok else {
            return "No se pudo leer Apple Notes: \(res.output)"
        }
        let rows = res.output.components(separatedBy: .newlines).filter { !$0.isEmpty }
        let filtered = query.isEmpty ? rows : rows.filter { $0.lowercased().contains(query) }
        guard !filtered.isEmpty else {
            return query.isEmpty ? "No hay notas en Apple Notes." : "No se encontraron notas con '\(query)'."
        }
        var out = ["APPLE NOTES (\(filtered.count) coincidencias, mostrando \(min(filtered.count, limit))):"]
        for row in filtered.prefix(limit) {
            let parts = row.components(separatedBy: "|||")
            if parts.count == 2 {
                out.append("• [\(parts[0])] \(parts[1])")
            } else {
                out.append("• \(row)")
            }
        }
        return out.joined(separator: "\n")
    }
}

public struct NotesReadTool: AgentTool {
    public let descriptor = ToolDescriptor(
        name: "notes_read",
        description: "Lee el contenido de texto de una nota específica de Apple Notes por su título.",
        parametersJSON: #"""
        {
          "type": "object",
          "properties": {
            "title": { "type": "string", "description": "Título exacto o parcial de la nota a leer." }
          },
          "required": ["title"]
        }
        """#,
        permissionTier: .greenAuto
    )

    public init() {}

    public func summarize(arguments: [String: Any]) -> (summary: String, preview: String?) {
        ("Leer nota: \((arguments["title"] as? String) ?? "")", nil)
    }

    public func execute(arguments: [String: Any]) async throws -> String {
        let title = ((arguments["title"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return "Error: `title` es obligatorio." }
        let escaped = AppleAppsTools.escapeAppleScript(title)

        let script = """
        tell application "Notes"
            set matchedNotes to (notes whose name contains "\(escaped)")
            if (count of matchedNotes) is 0 then
                return "NOT_FOUND"
            end if
            set targetNote to item 1 of matchedNotes
            return (name of targetNote) & linefeed & "---" & linefeed & (plaintext of targetNote)
        end tell
        """
        let res = AppleAppsTools.runAppleScript(script, timeoutSeconds: 15)
        guard res.ok else { return "Error leyendo nota: \(res.output)" }
        if res.output == "NOT_FOUND" {
            return "No se encontró ninguna nota cuyo título contenga '\(title)'."
        }
        return String(res.output.prefix(8_000))
    }
}

public struct NotesCreateTool: AgentTool {
    public let descriptor = ToolDescriptor(
        name: "notes_create",
        description: "Crea una nueva nota en Apple Notes. Requiere aprobación explícita del usuario.",
        parametersJSON: #"""
        {
          "type": "object",
          "properties": {
            "title": { "type": "string", "description": "Título de la nota." },
            "body": { "type": "string", "description": "Contenido de texto de la nota." },
            "folder": { "type": "string", "description": "Opcional. Carpeta destino en Apple Notes." }
          },
          "required": ["title", "body"]
        }
        """#,
        permissionTier: .redExplicitApproval
    )

    public init() {}

    public func summarize(arguments: [String: Any]) -> (summary: String, preview: String?) {
        let title = (arguments["title"] as? String) ?? "Nota"
        let body = (arguments["body"] as? String) ?? ""
        return ("Crear nota: \(title)", String(body.prefix(160)))
    }

    public func execute(arguments: [String: Any]) async throws -> String {
        let title = ((arguments["title"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let body = ((arguments["body"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return "Error: `title` es obligatorio." }
        let folder = ((arguments["folder"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        let safeTitle = AppleAppsTools.escapeAppleScript(title)
        let htmlBody = "<h1>\(title)</h1><br>" + body.replacingOccurrences(of: "\n", with: "<br>")
        let safeHTML = AppleAppsTools.escapeAppleScript(htmlBody)

        let script: String
        if !folder.isEmpty {
            let safeFolder = AppleAppsTools.escapeAppleScript(folder)
            script = """
            tell application "Notes"
                if exists folder "\(safeFolder)" then
                    make new note at folder "\(safeFolder)" with properties {name:"\(safeTitle)", body:"\(safeHTML)"}
                else
                    make new note with properties {name:"\(safeTitle)", body:"\(safeHTML)"}
                end if
                return "OK"
            end tell
            """
        } else {
            script = """
            tell application "Notes"
                make new note with properties {name:"\(safeTitle)", body:"\(safeHTML)"}
                return "OK"
            end tell
            """
        }
        let res = AppleAppsTools.runAppleScript(script, timeoutSeconds: 15)
        guard res.ok else { return "Error creando nota: \(res.output)" }
        return "Nota '\(title)' creada correctamente en Apple Notes."
    }
}

// MARK: - 5. Extended Apple Mail (Fast Search, Read Body, Safe Draft-Only Composer)

public struct MailSearchMessagesTool: AgentTool {
    public let descriptor = ToolDescriptor(
        name: "mail_search_messages",
        description: "Busca correos recientes en Apple Mail por remitente o asunto (solo lectura, ultra-rápido por columnas sobre los últimos mensajes sin bloquear Mail).",
        parametersJSON: #"""
        {
          "type": "object",
          "properties": {
            "query": { "type": "string", "description": "Texto a buscar en remitente o asunto (ej. 'PSE', 'factura', 'Banco de Bogotá')." },
            "scan_limit": { "type": "integer", "description": "Cuántos correos recientes escanear (default: 400, máx 1500)." },
            "max_results": { "type": "integer", "description": "Máximo de resultados a devolver (default: 20)." }
          },
          "required": ["query"]
        }
        """#,
        permissionTier: .greenAuto
    )

    public init() {}

    public func summarize(arguments: [String: Any]) -> (summary: String, preview: String?) {
        ("Buscar Mail: \((arguments["query"] as? String) ?? "")", nil)
    }

    public func execute(arguments: [String: Any]) async throws -> String {
        let query = ((arguments["query"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return "Error: `query` es obligatorio." }
        let scanLimit = min(max((arguments["scan_limit"] as? Int) ?? 400, 50), 1500)
        let maxResults = min(max((arguments["max_results"] as? Int) ?? 20, 1), 50)

        let script = """
        tell application "Mail"
            set boxCount to count of messages of inbox
            if boxCount is 0 then return ""
            set n to \(scanLimit)
            if boxCount < n then set n to boxCount
            set sList to sender of messages 1 thru n of inbox
            set subList to subject of messages 1 thru n of inbox
            set readList to read status of messages 1 thru n of inbox
            set outLines to {}
            repeat with i from 1 to n
                set end of outLines to ((i as text) & "|||" & (item i of readList as text) & "|||" & (item i of sList as text) & "|||" & (item i of subList as text))
            end repeat
            set AppleScript's text item delimiters to linefeed
            return outLines as text
        end tell
        """
        let res = AppleAppsTools.runAppleScript(script, timeoutSeconds: 20)
        guard res.ok else { return "Error buscando en Mail: \(res.output)" }

        var matches: [String] = []
        for line in res.output.components(separatedBy: .newlines) where !line.isEmpty {
            if line.lowercased().contains(query) {
                let parts = line.components(separatedBy: "|||")
                if parts.count >= 4 {
                    let idx = parts[0]
                    let unreadTag = parts[1] == "false" ? "● SIN LEER" : "leído"
                    let sender = parts[2]
                    let subject = parts[3]
                    matches.append("#\(idx) [\(unreadTag)] \(sender) — \(subject)")
                    if matches.count >= maxResults { break }
                }
            }
        }
        guard !matches.isEmpty else {
            return "No se encontraron correos con '\(query)' en los últimos \(scanLimit) mensajes de la bandeja."
        }
        return "CORREOS ENCONTRADOS (\(matches.count) coincidencias para '\(query)'):\n" + matches.joined(separator: "\n")
    }
}

public struct MailReadMessageTool: AgentTool {
    public let descriptor = ToolDescriptor(
        name: "mail_read_message",
        description: "Lee el contenido completo de un correo específico de Apple Mail usando su número de índice `#` obtenido con `mail_search_messages` (solo lectura).",
        parametersJSON: #"""
        {
          "type": "object",
          "properties": {
            "inbox_index": { "type": "integer", "description": "Índice `#` del correo en la bandeja (ej. 1 para el más reciente, o el # devuelto por `mail_search_messages`)." }
          },
          "required": ["inbox_index"]
        }
        """#,
        permissionTier: .greenAuto
    )

    public init() {}

    public func summarize(arguments: [String: Any]) -> (summary: String, preview: String?) {
        ("Leer correo #\((arguments["inbox_index"] as? Int) ?? 1)", nil)
    }

    public func execute(arguments: [String: Any]) async throws -> String {
        let index = max((arguments["inbox_index"] as? Int) ?? 1, 1)
        let script = """
        tell application "Mail"
            if (count of messages of inbox) < \(index) then return "NOT_FOUND"
            set m to message \(index) of inbox
            set s to sender of m
            set sub to subject of m
            set d to (date received of m) as text
            set b to content of m
            return "De: " & s & linefeed & "Asunto: " & sub & linefeed & "Fecha: " & d & linefeed & "---" & linefeed & b
        end tell
        """
        let res = AppleAppsTools.runAppleScript(script, timeoutSeconds: 15)
        guard res.ok else { return "Error leyendo correo #\(index): \(res.output)" }
        if res.output == "NOT_FOUND" {
            return "El correo #\(index) no existe en la bandeja."
        }
        return String(res.output.prefix(8_000))
    }
}

public struct MailCreateDraftTool: AgentTool {
    public let descriptor = ToolDescriptor(
        name: "mail_create_draft",
        description: "Abre un BORRADOR en Apple Mail sin enviarlo jamás automáticamente. Requiere aprobación explícita del usuario; tú solo preparas el borrador para que el usuario lo revise y haga clic en Enviar.",
        parametersJSON: #"""
        {
          "type": "object",
          "properties": {
            "to": { "type": "string", "description": "Correo del destinatario." },
            "subject": { "type": "string", "description": "Asunto del correo." },
            "body": { "type": "string", "description": "Cuerpo del mensaje." }
          },
          "required": ["to", "subject", "body"]
        }
        """#,
        permissionTier: .redExplicitApproval
    )

    public init() {}

    public func summarize(arguments: [String: Any]) -> (summary: String, preview: String?) {
        let to = (arguments["to"] as? String) ?? ""
        let subject = (arguments["subject"] as? String) ?? ""
        return ("Borrador para \(to)", "Asunto: \(subject) (NO se envía automáticamente)")
    }

    public func execute(arguments: [String: Any]) async throws -> String {
        let to = ((arguments["to"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let subject = ((arguments["subject"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let body = ((arguments["body"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !to.isEmpty, !subject.isEmpty else {
            return "Error: `to` y `subject` son obligatorios."
        }

        let safeTo = AppleAppsTools.escapeAppleScript(to)
        let safeSub = AppleAppsTools.escapeAppleScript(subject)
        let safeBody = AppleAppsTools.escapeAppleScript(body)

        // SAFETY INVARIANT: visible:true draft ONLY — NEVER calls `send`!
        let script = """
        tell application "Mail"
            set newMsg to make new outgoing message with properties {subject:"\(safeSub)", content:"\(safeBody)", visible:true}
            tell newMsg
                make new to recipient at end of to recipients with properties {address:"\(safeTo)"}
            end tell
            activate
            return "DRAFT_READY"
        end tell
        """
        let res = AppleAppsTools.runAppleScript(script, timeoutSeconds: 15)
        guard res.ok else { return "Error creando borrador: \(res.output)" }
        return "Borrador creado y abierto en Apple Mail para '\(to)' (Asunto: '\(subject)'). NO ha sido enviado; revísalo y haz clic en Enviar cuando quieras."
    }
}

// MARK: - 6. macOS Shortcuts CLI

public struct ShortcutsListTool: AgentTool {
    public let descriptor = ToolDescriptor(
        name: "shortcuts_list",
        description: "Lista los Atajos (Shortcuts) instalados en este Mac.",
        parametersJSON: #"{"type":"object","properties":{}}"#,
        permissionTier: .greenAuto
    )

    public init() {}

    public func summarize(arguments: [String: Any]) -> (summary: String, preview: String?) {
        ("Listar Atajos de macOS", nil)
    }

    public func execute(arguments: [String: Any]) async throws -> String {
        let res = AppleAppsTools.runProcess(executable: "/usr/bin/shortcuts", arguments: ["list"], timeoutSeconds: 10)
        guard res.exitCode == 0 else {
            return "No se pudieron listar los Atajos: \(res.stderr)"
        }
        let items = res.stdout.components(separatedBy: .newlines).filter { !$0.isEmpty }
        guard !items.isEmpty else { return "No hay Atajos (Shortcuts) configurados en este Mac." }
        return "ATAJOS DISPONIBLES (\(items.count)):\n" + items.prefix(60).map { "• \($0)" }.joined(separator: "\n")
    }
}

public struct ShortcutsRunTool: AgentTool {
    public let descriptor = ToolDescriptor(
        name: "shortcuts_run",
        description: "Ejecuta un Atajo (Shortcut) de macOS por nombre. Requiere aprobación explícita del usuario.",
        parametersJSON: #"""
        {
          "type": "object",
          "properties": {
            "name": { "type": "string", "description": "Nombre exacto del Atajo (consúltalo primero con `shortcuts_list`)." },
            "input": { "type": "string", "description": "Opcional. Texto de entrada para el Atajo." }
          },
          "required": ["name"]
        }
        """#,
        permissionTier: .redExplicitApproval
    )

    public init() {}

    public func summarize(arguments: [String: Any]) -> (summary: String, preview: String?) {
        let name = (arguments["name"] as? String) ?? ""
        return ("Ejecutar Atajo: \(name)", arguments["input"] as? String)
    }

    public func execute(arguments: [String: Any]) async throws -> String {
        let name = ((arguments["name"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return "Error: `name` es obligatorio." }
        let input = arguments["input"] as? String
        let res = AppleAppsTools.runProcess(
            executable: "/usr/bin/shortcuts",
            arguments: ["run", name],
            stdinText: input,
            timeoutSeconds: 25
        )
        if res.timedOut {
            return "El Atajo '\(name)' excedió el tiempo máximo (25s)."
        }
        guard res.exitCode == 0 else {
            return "Error ejecutando Atajo '\(name)': \(res.stderr)"
        }
        return res.stdout.isEmpty ? "Atajo '\(name)' ejecutado correctamente." : String(res.stdout.prefix(6_000))
    }
}
