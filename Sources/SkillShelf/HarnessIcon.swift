import AppKit
import SkillShelfCore
import SwiftUI

struct HarnessIcon: View {
    @Environment(\.colorScheme) private var colorScheme
    let harness: HarnessID
    var size: CGFloat = 17

    var body: some View {
        if let image = HarnessIcons.shared.image(for: harness, dark: colorScheme == .dark) {
            Image(nsImage: image)
                .renderingMode(.original)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: size, height: size)
        } else {
            Image(systemName: "terminal")
        }
    }
}

@MainActor
final class HarnessIcons {
    static let shared = HarnessIcons()
    private var cache: [String: NSImage] = [:]

    func image(for harness: HarnessID, dark: Bool) -> NSImage? {
        let name = Self.resourceName(for: harness, dark: dark)
        if let cached = cache[name] { return cached }
        guard let url = Bundle.module.url(forResource: name, withExtension: "png", subdirectory: "HarnessIcons"),
              let image = NSImage(contentsOf: url)
        else { return nil }
        cache[name] = image
        return image
    }

    private static func resourceName(for harness: HarnessID, dark: Bool) -> String {
        let suffix = dark ? "dark" : "light"
        switch harness {
        case .claude: return "claude"
        case .codex: return "codex-\(suffix)"
        case .cursor: return "cursor-\(suffix)"
        case .opencode: return "opencode-\(suffix)"
        case .grok: return "grok-\(suffix)"
        case .antigravity: return "antigravity"
        case .muse: return "muse"
        }
    }
}
