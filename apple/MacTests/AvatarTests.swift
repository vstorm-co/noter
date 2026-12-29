import AppKit
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Noter

struct AvatarTests {
    private let folder = FileManager.default.temporaryDirectory.appending(path: "noter-avatar-" + UUID().uuidString)
    private var stored: URL { folder.appending(path: "Noter/profile.png") }

    init() throws { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }

    /// Runs with preferences and a folder of its own, so the real profile is never touched.
    private func withProfile(_ work: @MainActor (Profile, UserDefaults) async throws -> Void) async throws {
        let suite = "noter-avatar-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        try await work(Profile(folder: folder.appending(path: "Noter"), defaults: defaults), defaults)
    }

    /// Red, green and blue vertical thirds.
    private func photo(_ width: Int, _ height: Int, properties: [CFString: Any] = [:]) throws -> URL {
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        for (index, color) in [(1.0, 0.0, 0.0), (0.0, 1.0, 0.0), (0.0, 0.0, 1.0)].enumerated() {
            context.setFillColor(red: color.0, green: color.1, blue: color.2, alpha: 1)
            context.fill(CGRect(x: Double(index * width) / 3, y: 0, width: Double(width) / 3, height: Double(height)))
        }
        let file = folder.appending(path: UUID().uuidString + ".jpg")
        let output = try #require(CGImageDestinationCreateWithURL(file as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(output, try #require(context.makeImage()), properties as CFDictionary)
        #expect(CGImageDestinationFinalize(output))
        return file
    }

    private func properties(_ file: URL) throws -> [CFString: Any] {
        let source = try #require(CGImageSourceCreateWithURL(file as CFURL, nil))
        return try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
    }

    @Test(arguments: [
        ("Kacper Włodarczyk", "KW"), ("łukasz żak", "ŁŻ"), ("Święta", "Ś"), ("Jan Maria Rokita", "JR"),
        ("  Anna   Nowak-Kowalska ", "AN"), ("“Ola” (Ćma)", "OĆ"), ("", ""), ("   ", ""), ("123 🙂", ""),
    ])
    func initials(name: String, expected: String) {
        #expect(Profile.initials(of: name) == expected)
    }

    @Test func nameIsKeptAndAnEmptyOneFallsBackToTheSystem() async throws {
        try await withProfile { profile, defaults in
            #expect(profile.displayName == NSFullUserName())
            profile.name = " Zofia Łęcka "
            #expect(profile.displayName == "Zofia Łęcka")
            #expect(Profile(folder: folder, defaults: defaults).name == " Zofia Łęcka ")
            profile.name = "  "
            #expect(profile.displayName == NSFullUserName())
        }
    }

    @Test func pictureIsACentredSquareOf512PixelsAndIsKept() async throws {
        try await withProfile { profile, defaults in
            try await profile.setPicture(from: try photo(2400, 800))
            let bitmap = try #require(NSBitmapImageRep(data: Data(contentsOf: stored)))
            #expect(bitmap.pixelsWide == 512 && bitmap.pixelsHigh == 512)
            // The middle third of a 3:1 photo is all green.
            for x in [8, 256, 503] {
                let color = try #require(bitmap.colorAt(x: x, y: 256))
                #expect(color.greenComponent > 0.9 && color.redComponent < 0.15 && color.blueComponent < 0.15)
            }
            #expect(profile.picture != nil)
            #expect(Profile(folder: folder.appending(path: "Noter"), defaults: defaults).picture != nil)
        }
    }

    @Test func smallPictureIsNotEnlarged() async throws {
        try await withProfile { profile, _ in
            try await profile.setPicture(from: try photo(90, 120))
            let saved = try properties(stored)
            #expect(saved[kCGImagePropertyPixelWidth] as? Int == 90)
            #expect(saved[kCGImagePropertyPixelHeight] as? Int == 90)
        }
    }

    @Test func metadataIsRemovedAndRotationApplied() async throws {
        try await withProfile { profile, _ in
            let source = try photo(900, 600, properties: [
                kCGImagePropertyOrientation: 6,
                kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 51.1, kCGImagePropertyGPSLatitudeRef: "N"],
                kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: "Camera"],
                kCGImagePropertyExifDictionary: [kCGImagePropertyExifUserComment: "private"],
            ])
            #expect(try properties(source)[kCGImagePropertyGPSDictionary] != nil)
            try await profile.setPicture(from: source)
            let saved = try properties(stored)
            #expect(saved[kCGImagePropertyGPSDictionary] == nil)
            #expect((saved[kCGImagePropertyTIFFDictionary] as? [CFString: Any])?[kCGImagePropertyTIFFModel] == nil)
            #expect((saved[kCGImagePropertyExifDictionary] as? [CFString: Any])?[kCGImagePropertyExifUserComment] == nil)
            #expect((saved[kCGImagePropertyOrientation] as? Int ?? 1) == 1)
            // Orientation 6 turns the photo clockwise: its left side, red, is now at the top.
            let bitmap = try #require(NSBitmapImageRep(data: Data(contentsOf: stored)))
            #expect(try #require(bitmap.colorAt(x: 256, y: 8)).redComponent > 0.9)
            #expect(try #require(bitmap.colorAt(x: 256, y: 503)).blueComponent > 0.9)
        }
    }

    @Test func badFileIsRefusedAndKeepsTheOldPicture() async throws {
        try await withProfile { profile, _ in
            try await profile.setPicture(from: try photo(60, 60))
            let before = try Data(contentsOf: stored)
            let text = folder.appending(path: "notes.jpg")
            try Data("not a picture".utf8).write(to: text)
            for bad in [text, folder, folder.appending(path: "missing.png"), URL(string: "https://example.com/a.png")!] {
                await #expect(throws: ProfilePicture.Unreadable.self) { try await profile.setPicture(from: bad) }
            }
            #expect(try Data(contentsOf: stored) == before)
            #expect(profile.picture != nil)
        }
    }

    @Test func removingThePictureDeletesTheFile() async throws {
        try await withProfile { profile, defaults in
            try await profile.setPicture(from: try photo(60, 60))
            try profile.removePicture()
            #expect(profile.picture == nil)
            #expect(!FileManager.default.fileExists(atPath: stored.path(percentEncoded: false)))
            #expect(Profile(folder: folder.appending(path: "Noter"), defaults: defaults).picture == nil)
        }
    }
}
