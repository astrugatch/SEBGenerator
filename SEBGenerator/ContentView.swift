import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct ContentView: View {
    @State private var examTitle: String = ""
    @State private var config = ExamConfiguration()
    @State private var isShowingFilterModal = false

    @State private var sebDocument = SEBFileDocument()
    @State private var isExporting = false
    @State private var statusMessage: String?
    @State private var errorMessage: String?

    private var activeAllowCount: Int {
        config.filterRules.filter { $0.isActive && $0.isAllowed }.count
    }

    private var activeBlockCount: Int {
        config.filterRules.filter { $0.isActive && !$0.isAllowed }.count
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                // Header
                VStack(alignment: .leading, spacing: 4) {
                    Text("iPad Safe Exam Generator for Google Forms")
                        .font(.title2.bold())
                    Text("Paste a Google Form link to create a locked-down iPad .seb exam file.")
                        .foregroundStyle(.secondary)
                }

                Form {
                    Section("1. Exam Details") {
                        TextField("Exam File Name (e.g., Biology_Unit_3_Quiz)", text: $examTitle)
                        TextField("Google Form URL", text: $config.rawFormURL, prompt: Text("https://docs.google.com/forms/d/e/.../viewform"))
                        if config.rawFormURL.contains("/edit") {
                            Text("Editor link detected — this app will automatically convert `/edit` to `/viewform` for students.")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                    }

                    Section("2. Passwords & Unlocking") {
                        SecureField("Teacher Quit / Unlock Password (Required)", text: $config.quitPassword)
                        Text("Used by the teacher to exit an iPad mid-exam if needed.")
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        SecureField("Exam Start Password (Optional — Recommended)", text: $config.examStartPassword)
                        Text("Encrypts the .seb file so students cannot open the test until you announce this password in class.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Section("3. Student Exit After Submitting") {
                        Toggle("Enable One-Tap Exit Link for Confirmation Screen", isOn: $config.enableConfirmationQuitLink)

                        if config.enableConfirmationQuitLink {
                            HStack {
                                TextField("Quit URL", text: $config.customQuitURL)
                                Button("Copy Link") {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(config.customQuitURL, forType: .string)
                                    statusMessage = "Copied Quit Link! Paste it into your Google Form's Confirmation Message."
                                }
                            }
                            Text("In Google Forms → Settings → Presentation → Confirmation message, paste this link (e.g., \"Tap https://safeexambrowser.org/quit to unlock your iPad\").")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Section("4. Classroom & Login Options") {
                        Toggle("Force Fresh Google Sign-In (Clear Cookies on Start & End)", isOn: $config.clearCookies)
                        Toggle("Allow iPad Spell Check During Exam", isOn: $config.allowSpellCheck)
                        TextField("School SSO Domain (Optional)", text: $config.optionalSSODomain, prompt: Text("e.g., login.microsoftonline.com or *.classlink.com"))
                        Text("Quick single-exam SSO entry, or use the Filter List below to save permanent domains.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Section("5. URL & Content Filter") {
                        Toggle("Show Alert When a Link Is Blocked", isOn: $config.showBlockedURLAlert)
                        Text("Displays which URL was blocked if a student clicks an external link or if your school uses a custom login redirect.")
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Active Filter Rules: \(activeAllowCount) Allowed, \(activeBlockCount) Blocked")
                                    .font(.subheadline.weight(.medium))
                                Text("Pre-populated with Google Forms & Sign-In domains. Edit to add or remove allowed websites.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button {
                                isShowingFilterModal = true
                            } label: {
                                Label("Edit Filter List...", systemImage: "slider.horizontal.3")
                            }
                        }
                        .padding(.top, 4)
                    }
                }
                .formStyle(.grouped)

                if let errorMessage {
                    Text(errorMessage)
                        .foregroundStyle(.red)
                        .font(.callout)
                }

                if let statusMessage {
                    Text(statusMessage)
                        .foregroundStyle(.green)
                        .font(.callout)
                }

                HStack {
                    Spacer()
                    Button(action: prepareExport) {
                        Label("Generate .SEB File...", systemImage: "lock.ipad")
                            .padding(.horizontal, 12)
                            .padding(.vertical, 4)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                }
            }
            .padding(24)
        }
        .frame(minWidth: 640, minHeight: 720)
        .sheet(isPresented: $isShowingFilterModal) {
            FilterRulesModalView(rules: $config.filterRules) { savedCount in
                statusMessage = "Saved \(savedCount) content filter rules."
            }
        }
        .fileExporter(
            isPresented: $isExporting,
            document: sebDocument,
            contentType: UTType(filenameExtension: "seb", conformingTo: .data) ?? .data,
            defaultFilename: sanitizedFilename()
        ) { result in
            switch result {
            case .success(let url):
                errorMessage = nil
                statusMessage = "Saved \(url.lastPathComponent) successfully!"
            case .failure(let error):
                errorMessage = "Failed to save file: \(error.localizedDescription)"
            }
        }
    }

    private func prepareExport() {
        errorMessage = nil
        statusMessage = nil

        do {
            let data = try SEBGenerator.generateSEBData(from: config)
            sebDocument = SEBFileDocument(data: data)
            isExporting = true
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func sanitizedFilename() -> String {
        let trimmed = examTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "GoogleFormExam" }
        return trimmed
            .replacingOccurrences(of: ".seb", with: "", options: .caseInsensitive)
            .replacingOccurrences(of: "/", with: "-")
    }
}

/// Modal window for adding, editing, toggling, and removing SEB URL filter rules.
struct FilterRulesModalView: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var rules: [URLFilterRule]
    var onSave: ((Int) -> Void)?

    @State private var draftRules: [URLFilterRule] = []
    @State private var newExpression: String = ""
    @State private var newNote: String = ""
    @State private var newRuleIsAllowed: Bool = true
    @FocusState private var focusedField: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            // Modal Header
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("URL & Content Filter Rules")
                        .font(.title3.bold())
                    Text("Safe Exam Browser evaluates Block rules before Allow rules. Any unlisted website is blocked automatically.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text("\(draftRules.count) total rules")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(.quaternary, in: Capsule())
            }

            // Add New Rule Bar
            GroupBox("Add New Rule") {
                HStack(spacing: 10) {
                    Picker("", selection: $newRuleIsAllowed) {
                        Text("Allow").tag(true)
                        Text("Block").tag(false)
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(width: 90)

                    TextField("Domain or URL pattern (e.g., *.edpuzzle.com/*)", text: $newExpression)
                        .textFieldStyle(.roundedBorder)
                        .focused($focusedField, equals: "newExpression")
                        .onSubmit(addNewRule)

                    TextField("Note (optional)", text: $newNote)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 175)
                        .focused($focusedField, equals: "newNote")
                        .onSubmit(addNewRule)

                    Button(action: addNewRule) {
                        Label("Add", systemImage: "plus")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(SEBGenerator.sanitizeFilterExpression(newExpression).isEmpty)
                }
                .padding(6)
            }

            // Column Labels
            HStack(spacing: 10) {
                Text("On")
                    .frame(width: 28, alignment: .leading)
                Text("Action")
                    .frame(width: 85, alignment: .leading)
                Text("Domain / Wildcard Expression")
                Spacer()
                Text("Description")
                    .frame(width: 185, alignment: .leading)
                Spacer()
                    .frame(width: 24)
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)

            // Editable Rule List
            List {
                ForEach(draftRules) { rule in
                    if let ruleBinding = binding(for: rule.id) {
                        HStack(spacing: 10) {
                            Toggle("", isOn: ruleBinding.isActive)
                                .labelsHidden()
                                .frame(width: 28)
                                .help("Enable or disable this rule")

                            Picker("", selection: ruleBinding.isAllowed) {
                                Text("Allow").tag(true)
                                Text("Block").tag(false)
                            }
                            .labelsHidden()
                            .pickerStyle(.menu)
                            .frame(width: 85)

                            TextField("Expression", text: ruleBinding.expression)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(.body, design: .monospaced))
                                .opacity(rule.isActive ? 1.0 : 0.5)

                            TextField("Description", text: ruleBinding.note)
                                .textFieldStyle(.roundedBorder)
                                .foregroundStyle(.secondary)
                                .frame(width: 185)
                                .opacity(rule.isActive ? 1.0 : 0.5)

                            Button(role: .destructive) {
                                removeRule(id: rule.id)
                            } label: {
                                Image(systemName: "trash")
                                    .foregroundStyle(.red)
                            }
                            .buttonStyle(.borderless)
                            .frame(width: 24)
                            .help("Remove rule")
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
            .listStyle(.inset(alternatesRowBackgrounds: true))

            // Footer Actions
            HStack {
                Button("Reset to Google Forms Defaults") {
                    focusedField = nil
                    draftRules = URLFilterRule.defaultRules
                }

                Spacer()

                Button("Cancel") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Button("Save Changes") {
                    saveAndClose()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(minWidth: 740, minHeight: 540)
        .onAppear {
            draftRules = rules
        }
    }

    private func binding(for id: UUID) -> Binding<URLFilterRule>? {
        guard draftRules.contains(where: { $0.id == id }) else { return nil }
        return Binding(
            get: {
                draftRules.first(where: { $0.id == id }) ?? URLFilterRule(expression: "", isAllowed: true)
            },
            set: { updated in
                if let index = draftRules.firstIndex(where: { $0.id == id }) {
                    draftRules[index] = updated
                }
            }
        )
    }

    private func addNewRule() {
        let cleaned = SEBGenerator.sanitizeFilterExpression(newExpression)
        guard !cleaned.isEmpty else { return }

        let trimmedNote = newNote.trimmingCharacters(in: .whitespacesAndNewlines)
        let rule = URLFilterRule(
            expression: cleaned,
            isAllowed: newRuleIsAllowed,
            isActive: true,
            note: trimmedNote.isEmpty ? "Custom rule" : trimmedNote
        )

        draftRules.insert(rule, at: 0)
        newExpression = ""
        newNote = ""
        focusedField = "newExpression"
    }

    private func removeRule(id: UUID) {
        focusedField = nil
        draftRules.removeAll { $0.id == id }
    }

    private func saveAndClose() {
        // Commit any pending text typed into the Add bar before saving
        let pending = SEBGenerator.sanitizeFilterExpression(newExpression)
        if !pending.isEmpty {
            addNewRule()
        }

        let cleanedRules = draftRules.compactMap { rule -> URLFilterRule? in
            let sanitized = SEBGenerator.sanitizeFilterExpression(rule.expression)
            guard !sanitized.isEmpty else { return nil }
            var copy = rule
            copy.expression = sanitized
            return copy
        }

        rules = cleanedRules
        if cleanedRules == URLFilterRule.defaultRules {
            _ = URLFilterRule.resetSavedRules()
        } else {
            URLFilterRule.saveRules(cleanedRules)
        }

        onSave?(cleanedRules.count)
        dismiss()
    }
}
