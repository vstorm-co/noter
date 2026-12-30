import Foundation
import ImageIO
import NoterCore
import Vision

/// Reads the text in pictures on this device, so that a search finds the notes they are in.
nonisolated enum PictureText {
    /// Larger pictures take longer and are not read better.
    private static let widest = 3000

    @concurrent static func read(_ file: URL) async -> String {
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: widest] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil), let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { return "" }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["pl-PL", "en-US"]
        do { try VNImageRequestHandler(cgImage: image).perform([request]) } catch { return "" }
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }
}

extension NotesModel {
    /// Goes through new pictures one by one, behind everything else. Another folder ends it.
    func readPictures() async {
        guard let vault else { return }
        while !Task.isCancelled, self.vault == vault, let paths = try? await run({ try $0.unreadPictures(limit: 20) }), !paths.isEmpty {
            for path in paths where !Task.isCancelled && self.vault == vault {
                let text = await PictureText.read(vault.appending(path: path))
                // Without this the same picture would come back for ever.
                guard (try? await run({ try $0.setPictureText(path: path, text: text) })) != nil else { return }
            }
        }
    }
}
