import AppKit

/// Loads the bundled brand SVGs as monochrome template images so they
/// follow the menu bar's light/dark appearance. Icons are the provider
/// logos redistributed by CodexBar (MIT).
enum BrandIcons {
    /// NSCache is thread-safe; the annotation silences Swift 6's check.
    nonisolated(unsafe) private static let cache = NSCache<NSString, NSImage>()

    static func image(for kind: ProviderKind) -> NSImage? {
        if let cached = cache.object(forKey: kind.iconResourceName as NSString) {
            return cached
        }
        guard let url = Bundle.main.url(forResource: kind.iconResourceName, withExtension: "svg"),
              let image = NSImage(contentsOf: url)
        else { return nil }

        image.size = NSSize(width: 16, height: 16)
        image.isTemplate = true
        cache.setObject(image, forKey: kind.iconResourceName as NSString)
        return image
    }
}
