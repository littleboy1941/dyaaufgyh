import Foundation
import Photos
import SwiftSignalKit
import TelegramCore
import DeviceAccess
import AccountContext

public enum AyuSaveToCameraRollError: Error {
    case accessDenied
    case saveFailed
}

public func ayuSaveToCameraRoll(context: AccountContext, userLocation: MediaResourceUserLocation, customUserContentType: MediaResourceUserContentType? = nil, mediaReference: AnyMediaReference) -> Signal<Float, AyuSaveToCameraRollError> {
    let file = mediaReference.media as? TelegramMediaFile
    guard mediaReference.media is TelegramMediaImage || file?.isVideo == true || file?.mimeType.hasPrefix("video/") == true else {
        return .fail(.saveFailed)
    }

    let mediaData = fetchMediaData(context: context, userLocation: userLocation, customUserContentType: customUserContentType, mediaReference: mediaReference)
    return Signal { subscriber in
        let cancelled = Atomic<Bool>(value: false)
        var startedSaving = false
        let disposable = (mediaData |> deliverOnMainQueue).start(next: { state, isImage in
            guard !startedSaving else {
                return
            }
            switch state {
            case let .progress(progress):
                subscriber.putNext(progress * 0.95)
            case let .data(data):
                guard data.isComplete else {
                    return
                }
                startedSaving = true
                DeviceAccess.authorizeAccess(to: .mediaLibrary(.save), presentationData: context.sharedContext.currentPresentationData.with { $0 }, present: { controller, arguments in
                    context.sharedContext.presentGlobalController(controller, arguments)
                }, openSettings: context.sharedContext.applicationBindings.openSettings, { authorized in
                    guard !cancelled.with({ $0 }) else {
                        return
                    }
                    guard authorized else {
                        subscriber.putError(.accessDenied)
                        return
                    }
                    Queue.concurrentDefaultQueue().async {
                        guard !cancelled.with({ $0 }) else {
                            return
                        }
                        let sourceURL = URL(fileURLWithPath: data.path)
                        let videoURL = isImage ? nil : FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("mp4")
                        let imageData: Data?
                        do {
                            if let videoURL {
                                imageData = nil
                                try FileManager.default.copyItem(at: sourceURL, to: videoURL)
                            } else {
                                imageData = try Data(contentsOf: sourceURL, options: .mappedIfSafe)
                            }
                        } catch {
                            if let videoURL {
                                try? FileManager.default.removeItem(at: videoURL)
                            }
                            subscriber.putError(.saveFailed)
                            return
                        }

                        guard !cancelled.with({ $0 }) else {
                            if let videoURL {
                                try? FileManager.default.removeItem(at: videoURL)
                            }
                            return
                        }
                        PHPhotoLibrary.shared().performChanges({
                            if let imageData {
                                PHAssetCreationRequest.forAsset().addResource(with: .photo, data: imageData, options: nil)
                            } else if let videoURL {
                                PHAssetCreationRequest.forAsset().addResource(with: .video, fileURL: videoURL, options: nil)
                            }
                        }, completionHandler: { success, _ in
                            if let videoURL {
                                try? FileManager.default.removeItem(at: videoURL)
                            }
                            guard !cancelled.with({ $0 }) else {
                                return
                            }
                            if success {
                                subscriber.putNext(1.0)
                                subscriber.putCompletion()
                            } else {
                                subscriber.putError(.saveFailed)
                            }
                        })
                    }
                })
            }
        }, completed: {
            if !startedSaving {
                subscriber.putError(.saveFailed)
            }
        })
        return ActionDisposable {
            let _ = cancelled.swap(true)
            disposable.dispose()
        }
    }
}
