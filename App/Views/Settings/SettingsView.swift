import SwiftUI
import CoreDomain

struct SettingsView: View {
    @Environment(AppState.self) private var appState
    @State private var selectedTab: SettingsTab = .general
    @State private var showNewSkillForm = false
    @State private var newSkillName = ""
    @State private var newSkillInstructions = ""
    @State private var expandedSkillID: UUID?
    @State private var apiKeyDraft = ""
    @State private var customModelIDDraft = ""
    @State private var customModelError: String? = nil
    @State private var isAddingCustomModel = false

    private enum SettingsTab: String, CaseIterable, Identifiable {
        case general = "General y Calor"
        case cloud = "Nube & Costos"
        case agentStudio = "Soul & Skills"
        var id: String { rawValue }
    }

    private var headerIcon: String {
        switch selectedTab {
        case .general: "slider.horizontal.3"
        case .cloud: "cloud.fill"
        case .agentStudio: "sparkles.rectangle.stack.fill"
        }
    }

    private var headerTitle: String {
        switch selectedTab {
        case .general: "Ajustes de Respuesta y Temperatura"
        case .cloud: "Nube Opcional · OpenRouter y Costos"
        case .agentStudio: "Estudio de Agente · Soul & Skills"
        }
    }

    private var headerSubtitle: String {
        switch selectedTab {
        case .general: "Formato limpio, citas y ahorro térmico para MacBook Air"
        case .cloud: "Usa Gemini, DeepSeek o Claude en proyectos grandes con control real del gasto"
        case .agentStudio: "Personaliza el alma (Soul), reglas base y habilidades activas de tu IA"
        }
    }

    var body: some View {
        @Bindable var state = appState

        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill((selectedTab == .cloud ? Color.blue : Color.accentColor).opacity(0.14))
                        .frame(width: 34, height: 34)
                    Image(systemName: headerIcon)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(selectedTab == .cloud ? Color.blue : Color.accentColor)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(headerTitle)
                        .font(.system(size: 15, weight: .semibold))
                    Text(headerSubtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            Picker("", selection: $selectedTab) {
                ForEach(SettingsTab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            Divider().opacity(0.5)

            switch selectedTab {
            case .general:
                generalSection(state: $state)
            case .cloud:
                cloudSection(state: $state)
            case .agentStudio:
                agentStudioSection(state: $state)
            }
        }
        .padding(20)
        .frame(width: 540)
    }

    // MARK: - Tab 1: Simple & Thermal Controls

    @ViewBuilder
    private func generalSection(state: Bindable<AppState>) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Toggle(isOn: state.preferences.thinkingEnabled) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text("Razonamiento profundo (Thinking)")
                            .font(.system(size: 13, weight: .semibold))
                        Image(systemName: appState.preferences.thinkingEnabled ? "brain" : "bolt.fill")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(appState.preferences.thinkingEnabled ? .orange : .green)
                    }
                    Text("Apagado = modo ⚡ Rápido instantáneo. Encendido = piensa a fondo reservando tokens para la respuesta.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .toggleStyle(.switch)

            Toggle(isOn: state.preferences.plainCleanText) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Texto limpio sin negritas (**)")
                        .font(.system(size: 13, weight: .semibold))
                    Text("Evita exceso de **negritas** y símbolos Markdown, ahorrando tokens de salida.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .toggleStyle(.switch)

            Toggle(isOn: state.preferences.livingResponsesEnabled) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text("Respuestas vivas")
                            .font(.system(size: 13, weight: .semibold))
                        Image(systemName: "sparkles.rectangle.stack.fill")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.teal)
                    }
                    Text("Muestra componentes locales interactivos cuando una respuesta se beneficia de ellos, como un reloj vivo al preguntar la hora.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .toggleStyle(.switch)

            Toggle(isOn: state.preferences.includeSources) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Mostrar fuentes al final")
                        .font(.system(size: 13, weight: .semibold))
                    Text("Añade una línea breve con los medios web o libros consultados.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .toggleStyle(.switch)

            Toggle(isOn: state.preferences.macBookAirCoolMode) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text("Modo Fresco · MacBook Air")
                            .font(.system(size: 13, weight: .semibold))
                        Image(systemName: "thermometer.low")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.teal)
                    }
                    Text("Acorta el razonamiento interno y elimina texto de relleno para enfriar la GPU Metal y cuidar batería.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .toggleStyle(.switch)

            VStack(alignment: .leading, spacing: 6) {
                Text("Extensión de las respuestas")
                    .font(.system(size: 13, weight: .semibold))
                Picker("", selection: state.preferences.verbosity) {
                    ForEach(ResponseVerbosity.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text("Piscina de Contexto Unificada (-kvu)")
                        .font(.system(size: 13, weight: .semibold))
                    Image(systemName: "infinity")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Color.accentColor)
                }
                Picker(
                    "",
                    selection: Binding(
                        get: { appState.preferences.contextWindowTier },
                        set: { newTier in Task { await appState.applyContextWindowTier(newTier) } }
                    )
                ) {
                    ForEach(ContextWindowTier.allCases) { tier in
                        Text(tier.title).tag(tier)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                Text("Con -kvu un agente solitario disfruta el 100% de la piscina (128K por defecto en 16 GB; más el Compresor de Relevo automático para sesiones infinitas).")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Tab 2: Cloud & Cost Tracking (OpenRouter)

    @ViewBuilder
    private func cloudSection(state: Bindable<AppState>) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Toggle(isOn: state.preferences.openRouterEnabled) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Mostrar modelos de nube (OpenRouter) en el selector")
                            .font(.system(size: 13, weight: .semibold))
                        Text("Al elegir un modelo de nube se apaga llama-server para liberar toda la RAM. Apágalo si quieres modo 100% local.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .toggleStyle(.switch)

                // API Key Card
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Label("API Key de OpenRouter (Llavero de macOS)", systemImage: "key.fill")
                            .font(.system(size: 12.5, weight: .semibold))
                        Spacer()
                        if appState.hasOpenRouterKey {
                            Label("Configurada", systemImage: "checkmark.seal.fill")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.green)
                        }
                    }

                    HStack(spacing: 6) {
                        SecureField(appState.hasOpenRouterKey ? "sk-or-v1-•••••••• (guardada en Llavero)" : "sk-or-v1-...", text: $apiKeyDraft)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12, design: .monospaced))

                        Button("Guardar") {
                            let key = apiKeyDraft
                            apiKeyDraft = ""
                            Task { await appState.saveOpenRouterAPIKey(key) }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                        if appState.hasOpenRouterKey {
                            Button {
                                Task { await appState.refreshOpenRouterCredits() }
                            } label: {
                                if appState.isCheckingOpenRouter {
                                    ProgressView().controlSize(.mini)
                                } else {
                                    Text("Saldo")
                                }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)

                            Button(role: .destructive) {
                                Task { await appState.clearOpenRouterAPIKey() }
                            } label: {
                                Image(systemName: "trash")
                                    .font(.system(size: 11))
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .help("Eliminar API Key del Llavero")
                        }
                    }

                    if let status = appState.openRouterStatusMessage, !status.isEmpty {
                        Text(status)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    if let credits = appState.openRouterCredits {
                        HStack(spacing: 12) {
                            Text("Créditos cargados: \(CloudCostFormatter.formatUSD(credits.totalCreditsUSD))")
                            Text("Usado en cuenta: \(CloudCostFormatter.formatUSD(credits.totalUsageUSD))")
                            Text("Disponible: \(CloudCostFormatter.formatUSD(credits.remainingUSD))")
                                .fontWeight(.semibold)
                                .foregroundStyle(.green)
                        }
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                    }
                }
                .padding(10)
                .background(Color.blue.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.blue.opacity(0.16), lineWidth: 0.8)
                )

                // Cost Dashboard
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Label("Control de Gastos", systemImage: "dollarsign.circle.fill")
                            .font(.system(size: 12.5, weight: .semibold))
                        Spacer()
                        if appState.cloudUsageSummary.totalTurns > 0 {
                            Button("Reiniciar contador") {
                                Task { await appState.clearCloudUsageHistory() }
                            }
                            .font(.caption2)
                            .buttonStyle(.link)
                        }
                    }

                    HStack(spacing: 8) {
                        costMetricTile(title: "Esta sesión", value: CloudCostFormatter.formatUSD(appState.sessionCloudCostUSD), tint: .blue)
                        costMetricTile(title: "Hoy", value: CloudCostFormatter.formatUSD(appState.cloudUsageSummary.todayUSD), tint: .teal)
                        costMetricTile(
                            title: "Este mes",
                            value: CloudCostFormatter.formatUSD(appState.cloudUsageSummary.monthUSD),
                            tint: appState.isOverMonthlyCloudBudget ? .orange : .indigo
                        )
                        costMetricTile(title: "Total", value: CloudCostFormatter.formatUSD(appState.cloudUsageSummary.allTimeUSD), tint: .secondary)
                    }

                    HStack(spacing: 10) {
                        Text("Alerta de presupuesto mensual (USD):")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField("5.0", value: state.preferences.monthlyCloudBudgetWarningUSD, format: .number)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 11.5).monospacedDigit())
                            .frame(width: 66)
                        Spacer()
                        Text("\(appState.cloudUsageSummary.totalTurns) turnos · \(CloudCostFormatter.formatTokens(appState.cloudUsageSummary.totalPromptTokens + appState.cloudUsageSummary.totalCompletionTokens)) tok")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.tertiary)
                    }

                    if !appState.cloudUsageSummary.byModel.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(appState.cloudUsageSummary.byModel) { item in
                                HStack {
                                    Text(item.modelDisplayName)
                                        .font(.caption.weight(.medium))
                                        .lineLimit(1)
                                    Spacer()
                                    Text("\(item.turnsCount) turnos · \(CloudCostFormatter.formatTokens(item.promptTokens + item.completionTokens)) tok")
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                    Text(CloudCostFormatter.formatUSD(item.totalCostUSD))
                                        .font(.caption.weight(.semibold).monospacedDigit())
                                        .foregroundStyle(.blue)
                                        .frame(width: 60, alignment: .trailing)
                                }
                            }
                        }
                        .padding(8)
                        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                }

                Divider().opacity(0.4)

                // Curated & Custom Models
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Modelos visibles en el selector (tarifa Entrada/Salida por 1M tokens)")
                            .font(.system(size: 12.5, weight: .semibold))
                        Spacer()
                        if !appState.preferences.hiddenCuratedCloudModelIDs.isEmpty {
                            Button("Restaurar sugeridos") {
                                appState.restoreDefaultCloudModels()
                            }
                            .buttonStyle(.borderless)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                    }

                    ForEach(appState.allCloudSpecs) { spec in
                        let isEnabled = appState.preferences.enabledCloudModelIDs.contains {
                            $0.caseInsensitiveCompare(spec.id) == .orderedSame
                        }
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(spec.displayName)
                                        .font(.system(size: 12.5, weight: .semibold))
                                    Text(CloudCostFormatter.formatRatePair(
                                        promptPerMillion: spec.promptPricePerMillion,
                                        completionPerMillion: spec.completionPricePerMillion
                                    ))
                                    .font(.system(size: 10, weight: .semibold).monospacedDigit())
                                    .foregroundStyle(spec.isFree ? .green : .blue)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background((spec.isFree ? Color.green : Color.blue).opacity(0.11), in: Capsule())
                                }
                                Text(spec.summary.isEmpty ? spec.id : spec.summary)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Button {
                                appState.removeCloudModel(spec.id)
                            } label: {
                                Image(systemName: "trash")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .help("Quitar de la lista")
                            Toggle(
                                "",
                                isOn: Binding(
                                    get: { isEnabled },
                                    set: { _ in appState.toggleCloudModel(spec.id) }
                                )
                            )
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .labelsHidden()
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }

                    HStack(spacing: 6) {
                        TextField("Agregar otro ID de OpenRouter (ej. openai/gpt-4.1-mini)", text: $customModelIDDraft)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 11.5, design: .monospaced))
                        Button {
                            let target = customModelIDDraft
                            isAddingCustomModel = true
                            customModelError = nil
                            Task {
                                let err = await appState.addCustomCloudModel(modelID: target)
                                isAddingCustomModel = false
                                if let err {
                                    customModelError = err
                                } else {
                                    customModelIDDraft = ""
                                }
                            }
                        } label: {
                            if isAddingCustomModel {
                                ProgressView().controlSize(.mini)
                            } else {
                                Text("Agregar")
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(customModelIDDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isAddingCustomModel)
                    }
                    if let err = customModelError {
                        Text(err)
                            .font(.caption2)
                            .foregroundStyle(.red)
                    }
                }
            }
            .padding(.trailing, 4)
        }
        .frame(maxHeight: 430)
    }

    @ViewBuilder
    private func costMetricTile(title: String, value: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 13.5, weight: .bold).monospacedDigit())
                .foregroundStyle(tint)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    // MARK: - Tab 3: Pro Agent Studio (Soul & Modular Skills)

    @ViewBuilder
    private func agentStudioSection(state: Bindable<AppState>) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                // 1. SOUL
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Label("Soul · Identidad y Líneas Rojas", systemImage: "heart.text.square.fill")
                            .font(.system(size: 13, weight: .semibold))
                        Spacer()
                        Button("Restaurar base") {
                            appState.preferences.agentSoul = GenerationPreferences.defaultSoul
                        }
                        .font(.caption)
                        .buttonStyle(.link)
                    }
                    Text("Define el carácter permanente y reglas inquebrantables que aplican a todos tus agentes.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)

                    TextEditor(text: state.preferences.agentSoul)
                        .font(.system(size: 12))
                        .frame(height: 78)
                        .padding(6)
                        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.8)
                        )
                }

                Divider().opacity(0.4)

                // 2. SKILLS
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Label("Skills Modulares (\(appState.preferences.skills.filter(\.isEnabled).count) activas)", systemImage: "wand.and.stars")
                            .font(.system(size: 13, weight: .semibold))
                        Spacer()
                        Button {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                showNewSkillForm.toggle()
                            }
                        } label: {
                            Label(showNewSkillForm ? "Cerrar" : "Nueva Skill", systemImage: showNewSkillForm ? "xmark" : "plus")
                                .font(.caption.weight(.semibold))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }

                    if showNewSkillForm {
                        VStack(alignment: .leading, spacing: 8) {
                            TextField("Nombre de la Skill (ej. Revisor de Contratos)", text: $newSkillName)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 12))
                            TextEditor(text: $newSkillInstructions)
                                .font(.system(size: 11.5))
                                .frame(height: 58)
                                .padding(4)
                                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                            HStack {
                                Spacer()
                                Button("Guardar Skill") {
                                    let cleanName = newSkillName.trimmingCharacters(in: .whitespacesAndNewlines)
                                    let cleanInst = newSkillInstructions.trimmingCharacters(in: .whitespacesAndNewlines)
                                    guard !cleanName.isEmpty, !cleanInst.isEmpty else { return }
                                    appState.preferences.skills.append(
                                        AgentSkill(name: cleanName, instructions: cleanInst, isEnabled: true, isBuiltIn: false)
                                    )
                                    newSkillName = ""
                                    newSkillInstructions = ""
                                    showNewSkillForm = false
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                                .disabled(newSkillName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                                          newSkillInstructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            }
                        }
                        .padding(10)
                        .background(Color.accentColor.opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }

                    ForEach(state.preferences.skills) { $skill in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 8) {
                                Image(systemName: skill.icon)
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(skill.isEnabled ? Color.accentColor : .secondary)
                                    .frame(width: 20)

                                Button {
                                    expandedSkillID = (expandedSkillID == skill.id) ? nil : skill.id
                                } label: {
                                    HStack(spacing: 5) {
                                        Text(skill.name)
                                            .font(.system(size: 12.5, weight: .semibold))
                                            .foregroundStyle(.primary)
                                        Image(systemName: "chevron.right")
                                            .font(.system(size: 9, weight: .bold))
                                            .foregroundStyle(.tertiary)
                                            .rotationEffect(.degrees(expandedSkillID == skill.id ? 90 : 0))
                                    }
                                }
                                .buttonStyle(.plain)

                                Spacer()

                                if !skill.isBuiltIn {
                                    Button {
                                        let removeID = skill.id
                                        appState.preferences.skills.removeAll { $0.id == removeID }
                                    } label: {
                                        Image(systemName: "trash")
                                            .font(.system(size: 11))
                                            .foregroundStyle(.secondary)
                                    }
                                    .buttonStyle(.plain)
                                }

                                Toggle("", isOn: $skill.isEnabled)
                                    .toggleStyle(.switch)
                                    .controlSize(.small)
                                    .labelsHidden()
                            }

                            if expandedSkillID == skill.id {
                                TextEditor(text: $skill.instructions)
                                    .font(.system(size: 11.5))
                                    .frame(height: 62)
                                    .padding(4)
                                    .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 6))
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(Color.primary.opacity(0.03))
                        )
                    }
                }

                Divider().opacity(0.4)

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Especialistas y Carpetas RAG (\(appState.personas.count))")
                            .font(.system(size: 12.5, weight: .semibold))
                        Text("Crea o edita especialistas dedicados en la vista Cerebro.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Abrir Especialistas →") {
                        appState.sidebarSection = .knowledge
                    }
                    .controlSize(.small)
                }
            }
            .padding(.trailing, 4)
        }
        .frame(maxHeight: 410)
    }
}
