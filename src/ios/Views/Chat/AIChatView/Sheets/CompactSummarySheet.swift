//
//  CompactSummarySheet.swift
//  Psyche
//

import SwiftUI
import UIKit

// MARK: - Compact Summary Sheet

struct CompactSummarySheet: View {
    let summary: String
    /// Optional revert action.
    var onRevert: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var copied = false
    @State private var showRevertConfirm = false

    var body: some View {
        let cardShape = RoundedRectangle(cornerRadius: PsycheRadius.surface, style: .continuous)
        NavigationStack {
            VStack(spacing: 0) {
                SelectableTextView(text: summary)
                    .padding(PsycheSpacing.lg)
                    .background(cardShape.fill(PsycheColors.bgGroupedSurface))
                    .clipShape(cardShape)
                    .overlay {
                        cardShape.strokeBorder(PsycheColors.borderLight, lineWidth: PsycheSpacing.px)
                            .allowsHitTesting(false)
                    }
                    .padding(PsycheSpacing.lg)

                if onRevert != nil {
                    VStack(spacing: 0) {
                        Button(role: .destructive) {
                            showRevertConfirm = true
                        } label: {
                            HStack(spacing: PsycheSpacing.xsPlus) {
                                PsycheIconView(systemName: "arrow.uturn.backward")
                                    .accessibilityHidden(true)
                                Text("Revert Compact")
                            }
                            .font(PsycheTypography.labelLarge)
                            .foregroundStyle(PsycheColors.statusErrorText)
                            .frame(maxWidth: .infinity, minHeight: PsycheControlHeight.standard)
                            .background(
                                RoundedRectangle(cornerRadius: PsycheRadius.pill, style: .continuous)
                                    .fill(PsycheColors.statusErrorBg)
                            )
                            .overlay {
                                RoundedRectangle(cornerRadius: PsycheRadius.pill, style: .continuous)
                                    .strokeBorder(PsycheColors.statusErrorText.opacity(0.25), lineWidth: PsycheSpacing.px)
                                    .allowsHitTesting(false)
                            }
                            .contentShape(Capsule())
                        }
                        .buttonStyle(PsychePressableButtonStyle())
                        .padding(.horizontal, PsycheSpacing.lg)
                        .padding(.vertical, PsycheSpacing.md)
                    }
                    .background {
                        if reduceTransparency {
                            PsycheColors.bgGroupedSurface
                        } else {
                            Rectangle().fill(.bar)
                        }
                    }
                    .overlay(alignment: .top) {
                        PsycheColors.separator.frame(height: PsycheSpacing.px)
                    }
                }
            }
            .background(PsycheColors.bgGrouped)
            .navigationTitle("Compact Summary")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { dismiss() } label: {
                        PsycheIconView(systemName: "xmark.circle.fill")
                            .foregroundStyle(PsycheColors.iconSecondary)
                    }
                    .accessibilityLabel(AppLocalized("Close"))
                }
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        UIPasteboard.general.string = summary
                        copied = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
                    } label: {
                        PsycheIconView(systemName: copied ? "checkmark.circle.fill" : "doc.on.doc.fill", size: 17)
                            .foregroundStyle(copied ? PsycheColors.statusSuccessText : PsycheColors.iconSecondary)
                    }
                    .accessibilityLabel(copied ? AppLocalized("Copied") : AppLocalized("Copy"))
                }
            }
            .alert("Revert this compact?", isPresented: $showRevertConfirm) {
                Button("Cancel", role: .cancel) {}
                Button("Revert", role: .destructive) {
                    let action = onRevert
                    dismiss()
                    action?()
                }
            } message: {
                Text("The summary will be discarded and the messages it covered will become active again. This may push the conversation past the model's context window — if that happens, long-press a message to re-compact from that point.")
            }
        }
        .presentationDetents([.large])
    }
}

/// UITextView wrapper for efficient rendering of long selectable text.
private struct SelectableTextView: UIViewRepresentable {
    let text: String

    func makeUIView(context: Context) -> UITextView {
        let tv = UITextView()
        tv.isEditable = false
        tv.isSelectable = true
        tv.dataDetectorTypes = []
        tv.font = .preferredFont(forTextStyle: .subheadline)
        tv.adjustsFontForContentSizeCategory = true
        tv.textColor = PsycheUIColors.textPrimary
        tv.backgroundColor = .clear
        tv.textContainerInset = UIEdgeInsets(top: 0, left: 0, bottom: 20, right: 0)
        tv.textContainer.lineFragmentPadding = 0
        tv.showsVerticalScrollIndicator = true
        tv.alwaysBounceVertical = true
        return tv
    }

    func updateUIView(_ tv: UITextView, context: Context) {
        if tv.text != text {
            tv.text = text
        }
    }
}
