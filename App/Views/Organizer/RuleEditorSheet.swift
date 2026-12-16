import AppKit
import CoreEngine
import SwiftUI

/// Editor di una regola "Se... Allora...". Lavora su una copia: salva solo con "Salva".
struct RuleEditorSheet: View {
    @State private var rule: OrganizerRule
    @State private var foldersText: String
    let onSave: (OrganizerRule) -> Void
    @Environment(\.dismiss) private var dismiss

    init(rule: OrganizerRule, onSave: @escaping (OrganizerRule) -> Void) {
        _rule = State(initialValue: rule)
        _foldersText = State(initialValue: rule.sourceFolders.joined(separator: ", "))
        self.onSave = onSave
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Form {
                Section {
                    TextField("Nome", text: $rule.name)
                    HStack {
                        TextField("Cartelle controllate", text: $foldersText, prompt: Text("~/Downloads, ~/Desktop"))
                        Button("Aggiungi…") {
                            if let path = FolderPicker.choose() {
                                foldersText = (folders + [path]).joined(separator: ", ")
                            }
                        }
                    }
                    Text("Solo i file al primo livello di queste cartelle, separate da virgola.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section {
                    Picker("Condizioni", selection: $rule.match) {
                        Text("Tutte vere").tag(MatchMode.all)
                        Text("Almeno una vera").tag(MatchMode.any)
                    }
                    ForEach(rule.conditions.indices, id: \.self) { index in
                        ConditionEditor(condition: conditionBinding(index)) {
                            if rule.conditions.indices.contains(index) { rule.conditions.remove(at: index) }
                        }
                    }
                    Button {
                        rule.conditions.append(.extensions([]))
                    } label: {
                        Label("Aggiungi condizione", systemImage: "plus")
                    }
                } header: {
                    Text("Se")
                }

                Section {
                    ForEach(rule.actions.indices, id: \.self) { index in
                        ActionEditor(action: actionBinding(index)) {
                            if rule.actions.indices.contains(index) { rule.actions.remove(at: index) }
                        }
                    }
                    Button {
                        rule.actions.append(.move(to: "~/Documents"))
                    } label: {
                        Label("Aggiungi azione", systemImage: "plus")
                    }
                    Text("Segnaposto: {year} {month} {day} {ext} {kind} {name} {originalName} e formati data come {yyyy-MM-dd}.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } header: {
                    Text("Allora")
                }

                Section {
                    Toggle("Dopo questa regola non applicare le successive", isOn: $rule.stopProcessingAfterMatch)
                    Picker("Se la destinazione è occupata", selection: $rule.onCollision) {
                        Text("Aggiungi (1), (2)…").tag(CollisionPolicy.renameUnique)
                        Text("Lascia il file dov'è").tag(CollisionPolicy.skip)
                    }
                }
            }
            .formStyle(.grouped)

            if let warning, problem == nil {
                Label(warning, systemImage: "info.circle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 16)
            }
            HStack {
                if let problem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundStyle(OrderlyTheme.amber)
                }
                Spacer()
                Button("Annulla", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Salva") {
                    var saved = rule
                    saved.sourceFolders = folders
                    onSave(saved)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.glassProminent)
                .tint(OrderlyTheme.amber)
                .disabled(problem != nil)
            }
            .padding(16)
        }
        .frame(width: 640, height: 620)
    }

    /// Avvisi che non bloccano il salvataggio.
    private var warning: String? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let missing = folders.filter { path in
            let expanded = path.hasPrefix("~/") ? home.appending(path: String(path.dropFirst(2))).path(percentEncoded: false) : path
            return !FileSystem.isDirectory(URL(filePath: expanded))
        }
        if let first = missing.first { return "La cartella \(first) non esiste: la regola non troverà nulla lì." }
        if let relative = rule.actions.first(where: { $0.type == .move && !($0.destination ?? "").hasPrefix("~") && !($0.destination ?? "").hasPrefix("/") }) {
            return "«\(relative.destination ?? "")» è relativa: i file andranno in una sottocartella della cartella in cui si trovano. Usa ~/ per partire dalla tua home."
        }
        return nil
    }

    // Binding per indice "sicuri": dopo una rimozione SwiftUI può leggere ancora un indice che non c'è più.
    private func conditionBinding(_ index: Int) -> Binding<RuleCondition> {
        Binding(
            get: { rule.conditions.indices.contains(index) ? rule.conditions[index] : .extensions([]) },
            set: { if rule.conditions.indices.contains(index) { rule.conditions[index] = $0 } }
        )
    }

    private func actionBinding(_ index: Int) -> Binding<RuleAction> {
        Binding(
            get: { rule.actions.indices.contains(index) ? rule.actions[index] : .trash },
            set: { if rule.actions.indices.contains(index) { rule.actions[index] = $0 } }
        )
    }

    private var folders: [String] {
        foldersText.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// Cosa impedisce di salvare, in italiano semplice.
    private var problem: String? {
        if rule.name.trimmingCharacters(in: .whitespaces).isEmpty { return "Dai un nome alla regola." }
        if folders.isEmpty { return "Indica almeno una cartella." }
        if rule.actions.isEmpty { return "Aggiungi almeno un'azione." }
        if rule.conditions.isEmpty { return "Aggiungi almeno una condizione." }
        for condition in rule.conditions where condition.type == .nameRegex {
            if (try? NSRegularExpression(pattern: condition.pattern ?? "")) == nil { return "L'espressione regolare non è valida." }
        }
        if rule.actions.contains(where: { $0.type == .trash }) && rule.actions.count > 1 {
            return "Con «Sposta nel Cestino» le altre azioni non servono: toglile."
        }
        for action in rule.actions {
            switch action.type {
            case .move where (action.destination ?? "").isEmpty: return "Indica la cartella di destinazione."
            case .rename where (action.pattern ?? "").isEmpty: return "Indica il nuovo nome."
            default: break
            }
        }
        return nil
    }
}

private struct ConditionEditor: View {
    @Binding var condition: RuleCondition
    let onDelete: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Picker("", selection: $condition.type) {
                Text("Estensione").tag(RuleCondition.ConditionType.extension)
                Text("Tipo di file").tag(RuleCondition.ConditionType.kind)
                Text("Nome contiene").tag(RuleCondition.ConditionType.nameContains)
                Text("Nome (wildcard)").tag(RuleCondition.ConditionType.nameWildcard)
                Text("Nome (regex)").tag(RuleCondition.ConditionType.nameRegex)
                Text("Dimensione").tag(RuleCondition.ConditionType.size)
                Text("Più vecchio di").tag(RuleCondition.ConditionType.olderThan)
                Text("Più recente di").tag(RuleCondition.ConditionType.newerThan)
            }
            .labelsHidden()
            .frame(width: 160)

            switch condition.type {
            case .extension, .nameContains:
                TextField("", text: listBinding, prompt: Text(condition.type == .extension ? "pdf, docx" : "fattura, ricevuta"))
            case .kind:
                Picker("", selection: Binding(get: { condition.kind ?? .pdf }, set: { condition.kind = $0 })) {
                    ForEach(FileKind.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }
                .labelsHidden()
            case .nameWildcard, .nameRegex:
                TextField("", text: Binding(get: { condition.pattern ?? "" }, set: { condition.pattern = $0 }),
                          prompt: Text(condition.type == .nameWildcard ? "Fattura*.pdf" : "(?i)fattur"))
                    .font(.system(.body, design: .monospaced))
            case .size:
                TextField("min MB", value: megabytes(\.minBytes), format: .number)
                Text("–")
                TextField("max MB", value: megabytes(\.maxBytes), format: .number)
                Text("MB")
            case .olderThan, .newerThan:
                TextField("", value: Binding(get: { condition.days ?? 7 }, set: { condition.days = max(0, $0) }), format: .number)
                    .frame(width: 60)
                Text("giorni, data")
                Picker("", selection: Binding(get: { condition.date ?? .added }, set: { condition.date = $0 })) {
                    ForEach(FileDateAttribute.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }
                .labelsHidden()
                .frame(width: 120)
            }

            Button(role: .destructive, action: onDelete) { Image(systemName: "minus.circle") }
                .buttonStyle(.borderless)
        }
    }

    private var listBinding: Binding<String> {
        Binding(
            get: { (condition.values ?? []).joined(separator: ", ") },
            set: { text in
                condition.values = text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            }
        )
    }

    private func megabytes(_ keyPath: WritableKeyPath<RuleCondition, Int64?>) -> Binding<Double?> {
        Binding(
            get: { condition[keyPath: keyPath].map { Double($0) / 1_000_000 } },
            set: { value in condition[keyPath: keyPath] = value.map { Int64($0 * 1_000_000) } }
        )
    }
}

private struct ActionEditor: View {
    @Binding var action: RuleAction
    let onDelete: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Picker("", selection: $action.type) {
                Text("Sposta in").tag(RuleAction.ActionType.move)
                Text("Rinomina in").tag(RuleAction.ActionType.rename)
                Text("Sposta nel Cestino").tag(RuleAction.ActionType.trash)
            }
            .labelsHidden()
            .frame(width: 160)

            switch action.type {
            case .move:
                TextField("", text: Binding(get: { action.destination ?? "" }, set: { action.destination = $0 }),
                          prompt: Text("~/Documents/Fatture/{year}"))
                    .font(.system(.body, design: .monospaced))
                Button("Scegli…") {
                    if let path = FolderPicker.choose() { action.destination = path }
                }
            case .rename:
                TextField("", text: Binding(get: { action.pattern ?? "" }, set: { action.pattern = $0 }),
                          prompt: Text("{yyyy-MM-dd}_{originalName}"))
                    .font(.system(.body, design: .monospaced))
            case .trash:
                Text("Ripristinabile dalla Cronologia").font(.caption).foregroundStyle(.secondary)
                Spacer()
            }

            Button(role: .destructive, action: onDelete) { Image(systemName: "minus.circle") }
                .buttonStyle(.borderless)
        }
    }
}

/// Selettore di cartella che restituisce il percorso con `~` al posto della home.
enum FolderPicker {
    @MainActor
    static func choose() -> String? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Scegli"
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return OrganizerPlanner.displayPath(url)
    }
}
