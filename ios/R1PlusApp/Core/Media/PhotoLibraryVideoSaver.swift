import Foundation
import Photos

protocol IntercomVideoPhotoSaving: Sendable {
    func saveMedia(at url: URL) async -> Bool
}

struct PhotoLibraryVideoSaver: IntercomVideoPhotoSaving {
    func saveMedia(at url: URL) async -> Bool {
        let authorized = await requestAddAuthorization()
        guard authorized else { return false }
        let isImage = LocalMediaKind(pathExtension: url.pathExtension) == .stillImage
        return await withCheckedContinuation { continuation in
            PHPhotoLibrary.shared().performChanges {
                let request: PHAssetChangeRequest?
                if isImage {
                    request = PHAssetChangeRequest.creationRequestForAssetFromImage(atFileURL: url)
                } else {
                    request = PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
                }
                let captured = (try? url.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date()
                request?.creationDate = captured
            } completionHandler: { success, _ in
                continuation.resume(returning: success)
            }
        }
    }

    private func requestAddAuthorization() async -> Bool {
        let status = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        switch status {
        case .authorized, .limited:
            return true
        case .notDetermined:
            let newStatus = await withCheckedContinuation { continuation in
                PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
                    continuation.resume(returning: status)
                }
            }
            return newStatus == .authorized || newStatus == .limited
        case .denied, .restricted:
            return false
        @unknown default:
            return false
        }
    }
}
