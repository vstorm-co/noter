import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// Who uses Noter on this Mac. There is no account: the name is a preference and the picture one file.
@Observable
final class Profile {
    static let shared = Profile(folder: .applicationSupportDirectory.appending(path: "Noter"), defaults: .standard)
    private static let nameKey = "profileName"

    var name: String { didSet { defaults.set(name, forKey: Self.nameKey) } }
    private(set) var picture: NSImage?

    @ObservationIgnored private let file: URL
    @ObservationIgnored private let defaults: UserDefaults

    init(folder: URL, defaults: UserDefaults) {
        file = folder.appending(path: "profile.png")
        self.defaults = defaults
        name = defaults.string(forKey: Self.nameKey) ?? ""
        picture = NSImage(contentsOf: file)
    }

    var displayName: String {
        let typed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return typed.isEmpty ? NSFullUserName() : typed
    }

    /// First letters of the first and the last word.
    nonisolated static func initials(of name: String) -> String {
        let letters = name.split(whereSeparator: \.isWhitespace).compactMap { $0.first(where: \.isLetter) }
        return (letters.prefix(1) + letters.dropFirst().suffix(1)).map { $0.uppercased() }.joined()
    }

    func setPicture(from source: URL) async throws {
        let file = file
        let data = try await Task.detached(priority: .userInitiated) {
            let data = try ProfilePicture.png(from: source)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: file, options: .atomic)
            return data
        }.value
        picture = NSImage(data: data)
    }

    func removePicture() throws {
        try FileManager.default.removeItem(at: file)
        picture = nil
    }
}

nonisolated enum ProfilePicture {
    struct Unreadable: LocalizedError {
        var errorDescription: String? { tr("This file cannot be opened as a picture.") }
    }

    static let side = 512

    /// The centred square of a picture as a new PNG. Only pixels are copied, so the place and camera saved in a photo are left out.
    static func png(from file: URL) throws -> Data {
        // A picture dragged from a browser is a web address, and this feature never uses the network.
        guard file.isFileURL,
              let source = CGImageSourceCreateWithURL(file as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0
        else { throw Unreadable() }
        let (short, long) = (min(width, height), max(width, height))
        let side = min(short, side)
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: (Double(long) * Double(side) / Double(short)).rounded(.up),
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw Unreadable() }
        context.interpolationQuality = .high
        let scale = Double(side) / Double(min(image.width, image.height))
        let size = CGSize(width: Double(image.width) * scale, height: Double(image.height) * scale)
        context.draw(image, in: CGRect(origin: CGPoint(x: (Double(side) - size.width) / 2, y: (Double(side) - size.height) / 2), size: size))

        let data = NSMutableData()
        guard let square = context.makeImage(),
              let output = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
        else { throw Unreadable() }
        CGImageDestinationAddImage(output, square, nil)
        guard CGImageDestinationFinalize(output) else { throw Unreadable() }
        return data as Data
    }
}

struct AvatarView: View {
    let size: CGFloat
    var profile = Profile.shared

    var body: some View {
        let initials = Profile.initials(of: profile.displayName)
        ZStack {
            Color(\.selection)
            if let picture = profile.picture {
                Image(nsImage: picture).resizable().interpolation(.high).scaledToFill()
            } else if initials.isEmpty {
                Image(systemName: "person.fill").font(.system(size: size * 0.45))
            } else {
                Text(initials).font(.system(size: size * 0.4, weight: .semibold))
            }
        }
        .foregroundStyle(Color(\.secondary))
        .frame(width: size, height: size)
        .clipShape(Circle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(tr("Profile: \(profile.displayName)"))
    }
}
