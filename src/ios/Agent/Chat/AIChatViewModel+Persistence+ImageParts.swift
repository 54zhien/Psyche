import Foundation

private let logger = AppLogger(category: "AIChatVM")

// MARK: - Images when a turn is persisted [T-image-real-seams]

// BEGIN PersistImageParts
extension AIChatViewModel {
    /// The mediaRef stored with a tool result: the tool snapshot's image, but
    /// only when the result actually carried image data to the model.
    static func toolResultMediaRef(imageData: Data?, snapshot: ToolSnapshot?) -> MediaRef? {
        // Only persist mediaRef for tool results that carried image data to the model
        // (i.e. screenshot action). Snapshot images are for display only and should
        // NOT be resent to the model on session reload.
        imageData != nil ? snapshot?.mediaRef : nil
    }

    /// A user-message `.imageData` part written to the session's media store;
    /// the returned ref replaces the bytes in the stored message.
    static func persistedUserImageRef(data: Data, mimeType: String, sessionId: String, linuxPath: String?,
                                      store: ChatStore = .shared) async -> MediaRef {
        await store.saveMedia(
            data: data, mimeType: mimeType, sessionId: sessionId,
            linuxPath: linuxPath
        )
    }
}
// END PersistImageParts
