import SwiftUI
import ImageIO
import UniformTypeIdentifiers
#if canImport(UIKit)
import UIKit
#endif

/// The picture in the top bar. A photo the user picks is shrunk, written into the app's own
/// Documents folder and drawn in the circle; with no photo the account's first letter stands in.
@MainActor
final class Avatar: ObservableObject {
    @Published private(set) var picture: CGImage?
    /// The largest side kept on disk: more than the circle can show, small enough to stay a few KB.
    private let side = 512
    private let file: URL

    init() {
        file = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("avatar.jpg")
        picture = Self.decode(try? Data(contentsOf: file))
    }

    /// Keeps the picked photo, shrunk to what the circle can show.
    func set(_ data: Data) {
        guard let shrunk = Self.shrink(data, to: side) else { return }
        if let jpeg = Self.jpeg(shrunk) { try? jpeg.write(to: file, options: .atomic) }
        picture = shrunk
    }

    /// Back to the letter.
    func remove() {
        try? FileManager.default.removeItem(at: file)
        picture = nil
    }

    private static func decode(_ data: Data?) -> CGImage? {
        guard let data, let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    /// Downsamples while decoding, so a twelve-megapixel pick never becomes a twelve-megapixel bitmap.
    private static func shrink(_ data: Data, to side: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: side,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    private static func jpeg(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }
}

/// The account picture: the chosen photo, or the letter when none is set. A thin ring around it,
/// the way the reference shows the account in the top bar.
struct AvatarCircle: View {
    @ObservedObject var avatar: Avatar
    var letter: String
    var size: CGFloat = 44

    var body: some View {
        Group {
            if let picture = avatar.picture {
                Image(decorative: picture, scale: 1)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                ZStack {
                    Circle().fill(Theme.raised)
                    Text(letter)
                        .font(.system(size: size * 0.38, weight: .bold))
                        .foregroundStyle(.primary)
                }
            }
        }
        .frame(width: size - 10, height: size - 10)
        .clipShape(Circle())
        .overlay(Circle().strokeBorder(Theme.accent.opacity(0.85), lineWidth: 1.6))
        .padding(4)
        .frame(width: size, height: size)
        .contentShape(Circle())
    }
}
