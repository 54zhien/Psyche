//
//  ComposerMediaSheetsModifier.swift
//  Psyche
//

import Photos
import SwiftUI
import UIKit

struct ComposerMediaSheetsModifier: ViewModifier {
    @Binding var showPhotoLibrary: Bool
    @Binding var showCamera: Bool
    let onImportPhotos: ([PHAsset]) -> Void
    let onCapturePhoto: (UIImage) -> Void
    /// Called when the camera card actually appears (used by the home-screen quick-action workflow to mark
    /// its cover presented).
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
