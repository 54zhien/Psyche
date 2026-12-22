//
//  SessionSkillsView.swift
//  Psyche
//

import SwiftUI

struct SessionSkillsView: View {
    /// The real session id, or nil for a draft chat that hasn't sent its first message yet.
    let sessionId: String?
    /// Materializes the draft into a real, persisted session and returns its id.
    var ensureSessionId: (() async -> String)?
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var store = SkillStore.shared
    @State private var searchQuery = ""
    /// The id reads/writes resolve against.
    @State private var resolvedSessionId: String?

    init(sessionId: String?, ensureSessionId: (() async -> String)? = nil) {
        self.sessionId = sessionId
        self.ensureSessionId = ensureSessionId
        _resolvedSessionId = State(initialValue: sessionId)
    }

    /// Whether `skill` is enabled for this session.
    private func isEnabled(_ skill: Skill) -> Bool {
        if let sid = resolvedSessionId {
            return store.isEnabledForSession(skill.id, sessionId: sid)
        }
        return skill.isEnabled
    }

    /// Apply a toggle: materialize the draft session if needed, then write the override against the real
    /// id.
    private func setOverride(_ skill: Skill, _ enabled: Bool) {
        if let sid = resolvedSessionId {
            store.setSessionOverride(skillId: skill.id, sessionId: sid, enabled: enabled)
            return
        }
        Task {
            guard let sid = await ensureSessionId?() else { return }
            await MainActor.run {
                resolvedSessionId = sid
                store.setSessionOverride(skillId: skill.id, sessionId: sid, enabled: enabled)
            }
        }
    }

    /// Enable/Disable All: materialize the draft session ONCE (not per-skill, to avoid racing N
    /// createSession calls), then write every override.
    private func applyToAll(_ scope: [Skill], enabled: Bool) {
        if let sid = resolvedSessionId {
            for skill in scope {
                store.setSessionOverride(skillId: skill.id, sessionId: sid, enabled: enabled)
            }
            return
        }
        Task {
            guard let sid = await ensureSessionId?() else { return }
            await MainActor.run {
                resolvedSessionId = sid
                for skill in scope {
                    store.setSessionOverride(skillId: skill.id, sessionId: sid, enabled: enabled)
                }
            }
        }
    }

    private var filteredSkills: [Skill] {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return store.skills }
        return store.skills.filter {
            $0.name.lowercased().contains(q) || $0.description.lowercased().contains(q)
        }
    }

    var body: some View {
        let _ = store.sessionOverrideVersion

        NavigationStack {
            List {
                if store.skills.isEmpty {
                    Section {
                        SessionOverrideEmptyCard(systemImage: "doc.text",
                                                 title: AppLocalized("No skills installed"),
                                                 subtitle: AppLocalized("Import skills from Settings → Skills."))
                            .psycheGroupedRow()
                    }
                } else if filteredSkills.isEmpty {
                    Section {
                        Text(AppLocalized("No skills match \"\(searchQuery)\"."))
                            .foregroundStyle(PsycheColors.textSecondary)
                            .font(PsycheTypography.bodyMedium)
                            .psycheGroupedRow()
                    }
                } else {
                    Section {
                        ForEach(filteredSkills) { skill in
                            NavigationLink {
                                SessionSkillDetailView(skill: skill)
                            } label: {
                                HStack(spacing: PsycheSpacing.md) {
                                    PsycheSettingsIconBadge(
                                        systemImage: "doc.text",
                                        tint: isEnabled(skill) ? .orange : .neutral
                                    )
                                    VStack(alignment: .leading, spacing: PsycheSpacing.xxs) {
                                        Text(skill.name)
                                            .font(PsycheTypography.bodyLarge)
                                            .foregroundStyle(PsycheColors.textPrimary)
                                        if !skill.description.isEmpty {
                                            Text(skill.description)
                                                .font(PsycheTypography.bodySmall)
                                                .foregroundStyle(PsycheColors.textSecondary)
                                                .lineLimit(2)
                                        }
                                    }
                                    Spacer()
                                    Toggle("", isOn: Binding(
                                        get: { isEnabled(skill) },
                                        set: { setOverride(skill, $0) }
                                    ))
                                    .labelsHidden()
                                }
                                .padding(.vertical, PsycheSpacing.xxs)
                            }
                            .psycheGroupedRow()
                            .modifier(SkillSourceURLContextMenu(url: skill.importSource.copyableURL) {})
                        }
                    } header: {
                        let scope = filteredSkills
                        SessionBulkToggleHeader(
                            availability: SessionBulkToggleRules.availability(scope.map { isEnabled($0) })
                        ) { applyToAll(scope, enabled: $0) }
                    } footer: {
                        SessionOverrideListFooter(
                            note: Text("Toggles override the skill's default for this session only."),
                            searchQuery: searchQuery)
                            .settingsSectionFooter()
                    }
                }
            }
            .psycheGroupedListCanvas()
            .navigationTitle("Skills in Session")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $searchQuery, placement: .navigationBarDrawer(displayMode: .always),
                        prompt: Text(AppLocalized("Search skills")))
            .onAppear { store.reload() }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

private struct SessionSkillDetailView: View {
    let skill: Skill
    @ObservedObject private var store = SkillStore.shared

    private var additionalFiles: [String] {
        store.listSkillFiles(skill.id).filter { $0 != "SKILL.md" }
    }

    var body: some View {
        List {
            Section {
                let content = store.readSkillContent(skill.id) ?? "(empty)"
                Text(content)
                    .font(PsycheTypography.code)
                    .foregroundStyle(PsycheColors.textPrimary)
                    .textSelection(.enabled)
                    .psycheGroupedRow()
            } header: {
                Text("SKILL.md")
                    .settingsSectionHeading()
            }

            if !additionalFiles.isEmpty {
                Section {
                    ForEach(additionalFiles, id: \.self) { relativePath in
                        NavigationLink {
                            SkillFilePreviewView(skillId: skill.id, relativePath: relativePath)
                        } label: {
                            Label {
                                Text(relativePath)
                                    .font(PsycheTypography.code)
                                    .foregroundStyle(PsycheColors.textPrimary)
                            } icon: {
                                PsycheSettingsIconBadge(systemImage: iconName(for: relativePath), tint: .neutral)
                            }
                        }
                        .psycheGroupedRow()
                    }
                } header: {
                    Text("Other Files")
                        .settingsSectionHeading()
                }
            }
        }
        .psycheGroupedListCanvas()
        .navigationTitle(skill.name)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func iconName(for path: String) -> String {
        switch (path as NSString).pathExtension.lowercased() {
        case "md": return "doc.text"
        case "py": return "chevron.left.forwardslash.chevron.right"
        case "json": return "curlybraces"
        case "sh": return "terminal"
        case "yaml", "yml": return "list.bullet.indent"
        case "png", "jpg", "jpeg", "gif", "webp": return "photo"
        default: return "doc"
        }
    }
}

private struct SkillFilePreviewView: View {
    let skillId: String
    let relativePath: String

    @ObservedObject private var store = SkillStore.shared
    @State private var content: String = ""

    private var fileName: String {
        (relativePath as NSString).lastPathComponent
    }

    private var isImage: Bool {
        ["png", "jpg", "jpeg", "gif", "webp"].contains((relativePath as NSString).pathExtension.lowercased())
    }

    var body: some View {
        Group {
            if isImage {
                let fileURL = store.skillDirectoryURL(for: skillId).appendingPathComponent(relativePath)
                if let data = try? Data(contentsOf: fileURL),
                   let uiImage = UIImage(data: data) {
                    ScrollView {
                        Image(uiImage: uiImage)
                            .resizable()
                            .scaledToFit()
                            .padding(PsycheSpacing.lg)
                    }
                } else {
                    Text("Could not load image.")
                        .font(PsycheTypography.bodyMedium)
                        .foregroundStyle(PsycheColors.textSecondary)
                }
            } else {
                ScrollView {
                    Text(content)
                        .font(PsycheTypography.code)
                        .foregroundStyle(PsycheColors.textPrimary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(PsycheSpacing.lg)
                }
            }
        }
        .background(PsycheColors.bgGrouped)
        .navigationTitle(fileName)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if !isImage {
                content = store.readSkillFile(skillId, relativePath: relativePath) ?? ""
            }
        }
    }
}
