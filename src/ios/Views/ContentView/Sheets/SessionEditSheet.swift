//
//  SessionEditSheet.swift
//  Psyche
//

import SwiftUI

// MARK: - Session Edit Sheet

struct SessionEditSheet: View {
    let session: ChatSession
    let onSave: (String, String?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var editTitle: String = ""
    @State private var editCategory: String = ""
    @State private var isRegenerating = false

    private static let categories: [(key: String, label: String, icon: String, tint: PsycheCategoryTint)] = [
        ("code",         "Code",         "terminal.fill",               .orange),
        ("writing",      "Writing",      "doc.text.fill",               .blue),
        ("research",     "Research",     "globe.americas.fill",         .green),
        ("analysis",     "Analysis",     "chart.pie.fill",              .purple),
        ("creative",     "Creative",     "paintbrush.pointed.fill",     .red),
        ("chat",         "Chat",         "bubble.left.fill",            .green),
        ("math",         "Math",         "number.circle.fill",          .purple),
        ("translation",  "Translation",  "character.bubble",            .blue),
        ("health",       "Health",       "heart.fill",                  .red),
        ("finance",      "Finance",      "banknote.fill",               .green),
        ("travel",       "Travel",       "map.fill",                    .orange),
        ("education",    "Education",    "book.closed.fill",            .blue),
        ("design",       "Design",       "paintpalette.fill",           .red),
        ("productivity", "Productivity", "calendar.badge.checkmark",    .orange),
        ("support",      "Support",      "gearshape.fill",              .orange),
        ("other",        "Other",        "square.grid.2x2.fill",        .neutral),
    ]

    var body: some View {
        NavigationStack {
            List {
                Section {
                    TextField("Session title", text: $editTitle)
                        .font(PsycheTypography.bodyLarge)
                        .foregroundStyle(PsycheColors.textPrimary)
                        .listRowBackground(PsycheColors.bgGroupedSurface)
                        .listRowSeparatorTint(PsycheColors.separator)
                } header: {
                    Text("Title")
                        .font(PsycheTypography.sectionHeader)
                        .foregroundStyle(PsycheColors.textSecondary)
                }

                Section {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 72), spacing: PsycheSpacing.md)], spacing: PsycheSpacing.md) {
                        ForEach(Self.categories, id: \.key) { cat in
                            let isSelected = editCategory == cat.key
                            Button {
                                editCategory = cat.key
                            } label: {
                                VStack(spacing: PsycheSpacing.xsPlus) {
                                    PsycheIconView(systemName: cat.icon, size: 18, fallbackWeight: .semibold)
                                        .foregroundStyle(cat.tint.color)
                                        .frame(width: PsycheControlHeight.standard, height: PsycheControlHeight.standard)
                                        .background(
                                            Circle()
                                                .fill(isSelected ? cat.tint.color.opacity(0.16) : PsycheColors.bgListIcon)
                                        )
                                        .overlay {
                                            Circle()
                                                .strokeBorder(
                                                    isSelected ? cat.tint.color : PsycheColors.borderListIcon,
                                                    lineWidth: isSelected ? 1.5 : PsycheSpacing.px
                                                )
                                                .allowsHitTesting(false)
                                        }
                                        .accessibilityHidden(true)
                                    Text(LocalizedStringKey(cat.label))
                                        .font(isSelected ? PsycheTypography.labelSmall.weight(.semibold) : PsycheTypography.labelSmall)
                                        .foregroundStyle(isSelected ? PsycheColors.textPrimary : PsycheColors.textSecondary)
                                        .lineLimit(1)
                                }
                            }
                            .buttonStyle(PsychePressableButtonStyle())
                            .accessibilityAddTraits(isSelected ? .isSelected : [])
                        }
                    }
                    .padding(.vertical, PsycheSpacing.sm)
                    .listRowBackground(PsycheColors.bgGroupedSurface)
                    .listRowSeparatorTint(PsycheColors.separator)
                } header: {
                    Text("Category")
                        .font(PsycheTypography.sectionHeader)
                        .foregroundStyle(PsycheColors.textSecondary)
                }

                Section {
                    Button {
                        regenerate()
                    } label: {
                        HStack(spacing: PsycheSpacing.sm) {
                            if isRegenerating {
                                SpinningRing(color: PsycheColors.iconPrimary)
                                    .frame(width: 18, height: 18)
                            } else {
                                PsycheIconView(systemName: "arrow.triangle.2.circlepath")
                                    .accessibilityHidden(true)
                            }
                            Text("Regenerate Title")
                        }
                        .font(PsycheTypography.labelLarge)
                        .foregroundStyle(PsycheColors.textPrimary)
                        .frame(maxWidth: .infinity, minHeight: PsycheControlHeight.standard, alignment: .center)
                    }
                    .buttonStyle(PsychePressableButtonStyle())
                    .disabled(isRegenerating)
                    .listRowBackground(PsycheColors.bgGroupedSurface)
                    .listRowSeparatorTint(PsycheColors.separator)
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(PsycheColors.bgGrouped)
            .navigationTitle("Edit Session")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .foregroundStyle(PsycheColors.textSecondary)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        let title = editTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !title.isEmpty else { return }
                        onSave(title, editCategory.isEmpty ? nil : editCategory)
                    }
                    .bold()
                    .foregroundStyle(PsycheColors.textPrimary)
                    .disabled(editTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .onAppear {
                editTitle = session.title ?? ""
                editCategory = session.category ?? ""
            }
        }
    }

    private func regenerate() {
        guard !isRegenerating else { return }
        isRegenerating = true
        Task { @MainActor in
            defer { isRegenerating = false }
            do {
                try await AIChatViewModel.regenerateSessionTitle(sessionId: session.id)
                if let updated = await ChatStore.shared.getSession(session.id) {
                    if let title = updated.title { editTitle = title }
                    editCategory = updated.category ?? editCategory
                }
            } catch {
                AppLogger(category: "RegenerateTitle").error(
                    "session=\(session.id) failed: \(error.localizedDescription) — \(String(describing: error))"
                )
            }
        }
    }
}

/// A self-contained spinning arc that uses TimelineView to avoid stacking animations on repeated
/// onAppear calls.
struct SpinningRing: View {
    let color: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if reduceMotion {
            Circle()
                .trim(from: 0, to: 0.7)
                .stroke(color, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
        } else {
            TimelineView(.animation) { timeline in
                let angle = timeline.date.timeIntervalSinceReferenceDate.remainder(dividingBy: 1.0) * 360
                Circle()
                    .trim(from: 0, to: 0.3)
                    .stroke(color, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                    .rotationEffect(.degrees(angle))
            }
        }
    }
}
