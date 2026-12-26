//
//  ComposerMediaSheetsModifier.swift
//  Psyche - custom photo-library / camera floating sheets for the composer
//
//  Shared by the main chat composer and group-room composer. Both sheets layer
//  above the app window through `floatingSheet(isPresented:content:)` (see
//  FloatingMediaSheet.swift), so triggering the existing `showPhotoPicker` /
//  `showCamera` bindings opens the in-app floating cards instead of a system
//  PhotosPicker screen or full-screen camera cover.
//

import Photos
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct ComposerMediaSheetsModifier: ViewModifier {
    @Binding var showPhotoLibrary: Bool
    @Binding var showCamera: Bool
    let onImportPhotos: ([PHAsset]) -> Void
    let onCapturePhoto: (UIImage) -> Void
    /// Called when the camera card actually appears (used by the home-screen
    /// quick-action workflow to mark its cover presented).
    var onCameraPresented: (() -> Void)? = nil

    func body(content: Content) -> some View {
        content
            .floatingSheet(isPresented: $showPhotoLibrary) {
                PhotoLibraryFloatingSheet(onAdd: onImportPhotos)
            }
            .floatingSheet(isPresented: $showCamera) {
                CameraFloatingSheet(onCapture: onCapturePhoto)
                    .onAppear { onCameraPresented?() }
            }
    }
}

/// Chat needs an independent attachment, never edit-in-place access to the
/// user's document. Ask the provider for a local import copy. Delegate work
/// must stay small so UIKit can finish dismissing the picker immediately.
struct ComposerDocumentPicker: UIViewControllerRepresentable {
    @Binding var isPresented: Bool
    let onPick: @MainActor ([URL]) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(isPresented: $isPresented, onPick: onPick)
    }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(
            forOpeningContentTypes: [.image, .pdf, .plainText, .json, .sourceCode, .presentation, .spreadsheet, .data],
            asCopy: true
        )
        picker.allowsMultipleSelection = true
        picker.delegate = context.coordinator
        AppLogger(category: "AttachmentImport").info("[FilePick] presented mode=copy")
        return picker
    }

    func updateUIViewController(_ picker: UIDocumentPickerViewController, context: Context) {}

    @MainActor
    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        private let isPresented: Binding<Bool>
        private let onPick: @MainActor ([URL]) -> Void
        private var finished = false

        init(isPresented: Binding<Bool>, onPick: @escaping @MainActor ([URL]) -> Void) {
            self.isPresented = isPresented
            self.onPick = onPick
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            guard !finished else { return }
            finished = true
            isPresented.wrappedValue = false
            AppLogger(category: "AttachmentImport").info("[FilePick] received count=\(urls.count)")
            guard !urls.isEmpty else {
                PsycheToast.show(AppLocalized("Couldn't add attachment."), duration: 2.4,
                                 systemImage: "exclamationmark.triangle.fill")
                return
            }
            onPick(urls)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            guard !finished else { return }
            finished = true
            isPresented.wrappedValue = false
            AppLogger(category: "AttachmentImport").info("[FilePick] cancelled")
        }
    }
}
