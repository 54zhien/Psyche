//
//  TokenUsageSheet.swift
//  Psyche - chat page (AIChatView)
//
//  Token usage of this session (input / output / cache) and its StatRow.
//
//  Map of the AIChatView files: AIChatView/AIChatView.swift.
//

import SwiftUI

// MARK: - Token Usage Sheet

struct TokenUsageSheet: View {
    @ObservedObject var vm: AIChatViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                let s = vm.sessionTokenStats

                Section {
                    if let window = vm.currentModelContextWindow, window > 0 {
                        let ratio = min(max(Double(s.context) / Double(window), 0), 1)
                        VStack(alignment: .leading, spacing: PsycheSpacing.sm) {
                            HStack {
                                Text(verbatim: "\(formatted(s.context)) / \(formatted(window))")
                                    .font(PsycheTypography.code.monospacedDigit())
                                    .foregroundStyle(PsycheColors.textPrimary)
                                Spacer()
                                Text(ratio, format: .percent.precision(.fractionLength(0)))
                                    .font(PsycheTypography.labelMedium.monospacedDigit())
                                    .foregroundStyle(PsycheColors.textSecondary)
                            }
                            PsycheProgressBar(progress: ratio)
                        }
                        .padding(.vertical, PsycheSpacing.xs)
                        .listRowBackground(PsycheColors.bgGroupedSurface)
                        .listRowSeparatorTint(PsycheColors.separator)
                    }
                    StatRow(label: "Context Used", value: formatted(s.context), icon: "text.alignleft")
                    if let window = vm.currentModelContextWindow {
                        StatRow(label: "Context Window", value: formatted(window), icon: "arrow.left.and.right")
                    }
                    if let maxOut = vm.currentModelMaxOutputTokens {
                        StatRow(label: "Max Output", value: formatted(maxOut), icon: "arrow.up.to.line")
                    }
                } header: {
                    Text("Context")
                        .font(PsycheTypography.sectionHeader)
                        .foregroundStyle(PsycheColors.textSecondary)
                }

                if let thinkingInfo = vm.currentModelThinkingInfo {
                    Section {
                        StatRow(label: "Thinking", value: thinkingInfo.enabled ? "On" : "Off", icon: "ThinkingIcon")
                        if thinkingInfo.enabled {
                            StatRow(label: "Level", value: thinkingInfo.level, icon: "slider.horizontal.3")
                        }
                        StatRow(label: "Supported", value: thinkingInfo.supported ? "Yes" : "No", icon: "checkmark.circle")
                    } header: {
                        Text("Thinking")
                            .font(PsycheTypography.sectionHeader)
                            .foregroundStyle(PsycheColors.textSecondary)
                    }
                }

                Section {
                    let inputTotal = s.input + s.cacheRead + s.cacheWrite
                    StatRow(label: "Input (incl. cache)", value: formatted(inputTotal), icon: "arrow.down.circle")
                    StatRow(label: "Output", value: formatted(s.output), icon: "arrow.up.circle")
                    rawTokenBreakdown(input: s.input, output: s.output, cacheRead: s.cacheRead, cacheWrite: s.cacheWrite)
                } header: {
                    Text("Tokens (Session Total)")
                        .font(PsycheTypography.sectionHeader)
                        .foregroundStyle(PsycheColors.textSecondary)
                }

                Section {
                    StatRow(label: "Cache Read", value: formatted(s.cacheRead), icon: "arrow.triangle.2.circlepath")
                    StatRow(label: "Cache Write", value: formatted(s.cacheWrite), icon: "square.and.arrow.down")
                    // [T-ios-token-usage-cache-hit-rate] Cache hit rate = cache read
                    // over total input (incl. cache) — the same denominator as the
                    // "Input (incl. cache)" row above (input + cacheRead + cacheWrite).
                    // Shows how much of this session's input was served from cache.
                    let totalInput = s.input + s.cacheRead + s.cacheWrite
                    if totalInput > 0 && s.cacheRead > 0 {
                        let hitRate = Double(s.cacheRead) / Double(totalInput) * 100
                        StatRow(label: "Cache Hit Rate", value: String(format: "%.1f%%", hitRate), icon: "percent")
                    }
                } header: {
                    Text("Cache (Session Total)")
                        .font(PsycheTypography.sectionHeader)
                        .foregroundStyle(PsycheColors.textSecondary)
                }

                Section {
                    let speed = vm.sessionOutputTokensPerSecond
                    StatRow(label: "Output Speed", value: speed > 0 ? String(format: "%.1f tok/s", speed) : "—", icon: "speedometer")
                } header: {
                    Text("Speed")
                        .font(PsycheTypography.sectionHeader)
                        .foregroundStyle(PsycheColors.textSecondary)
                }

                Section {
                    StatRow(label: "Total Loops", value: "\(s.loopCount)", icon: "repeat")
                } header: {
                    Text("Agent Loop")
                        .font(PsycheTypography.sectionHeader)
                        .foregroundStyle(PsycheColors.textSecondary)
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(PsycheColors.bgGrouped)
            .navigationTitle("Session Token Usage")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .font(PsycheTypography.labelLarge)
                        .foregroundStyle(PsycheColors.textPrimary)
                }
            }
        }
    }

    private func rawTokenBreakdown(input: Int, output: Int, cacheRead: Int, cacheWrite: Int) -> some View {
        let shape = RoundedRectangle(cornerRadius: PsycheRadius.control, style: .continuous)
        return Text(verbatim: "in=\(input)  out=\(output)  cache_r=\(cacheRead)  cache_w=\(cacheWrite)")
            .font(PsycheTypography.code.monospacedDigit())
            .foregroundStyle(PsycheColors.textSecondary)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, PsycheSpacing.md)
            .padding(.vertical, PsycheSpacing.sm)
            .background(shape.fill(PsycheColors.bgCodeBlock))
            .overlay {
                shape.strokeBorder(PsycheColors.borderLight, lineWidth: PsycheSpacing.px)
                    .allowsHitTesting(false)
            }
            .listRowBackground(PsycheColors.bgGroupedSurface)
            .listRowSeparatorTint(PsycheColors.separator)
    }

    private func formatted(_ n: Int) -> String {
        if n >= 1_000_000 { return String(format: "%.1fM", Double(n) / 1_000_000) }
        if n >= 1_000 { return String(format: "%.1fK", Double(n) / 1_000) }
        return "\(n)"
    }
}

private struct StatRow: View {
    let label: LocalizedStringKey
    let value: String
    let icon: String
    var customIcon: Image?

    var body: some View {
        HStack(spacing: PsycheSpacing.md) {
            if let customIcon {
                let shape = RoundedRectangle(cornerRadius: PsycheRadius.md, style: .continuous)
                customIcon
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(PsycheColors.iconPrimary)
                    .frame(width: 14, height: 14)
                    .frame(width: PsycheMetrics.Sidebar.iconSize, height: PsycheMetrics.Sidebar.iconSize)
                    .background(shape.fill(PsycheColors.bgListIcon))
                    .clipShape(shape)
                    .overlay {
                        shape.strokeBorder(PsycheColors.borderListIcon, lineWidth: PsycheSpacing.px)
                            .allowsHitTesting(false)
                    }
                    .accessibilityHidden(true)
            } else {
                PsycheListIconBadge(systemImage: icon, tint: .neutral)
            }
            Text(label)
                .font(PsycheTypography.bodyLarge)
                .foregroundStyle(PsycheColors.textPrimary)
            Spacer(minLength: PsycheSpacing.sm)
            Text(value)
                .font(PsycheTypography.bodyMedium.monospacedDigit())
                .foregroundStyle(PsycheColors.textSecondary)
        }
        .frame(minHeight: PsycheControlHeight.sm)
        .listRowBackground(PsycheColors.bgGroupedSurface)
        .listRowSeparatorTint(PsycheColors.separator)
    }
}
