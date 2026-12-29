import AppKit
import FavSyncCore
import SwiftUI

/// Fondo de color suave: da al cristal algo que refractar.
struct Backdrop: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let strength = scheme == .dark ? 0.34 : 0.26
        ZStack {
            Color(nsColor: .windowBackgroundColor)
            MeshGradient(width: 3, height: 3, points: [
                [0, 0], [0.5, 0], [1, 0],
                [0, 0.5], [0.6, 0.45], [1, 0.5],
                [0, 1], [0.5, 1], [1, 1],
            ], colors: [
                .cyan, .blue, .indigo,
                .blue.opacity(0.4), .clear, .purple,
                .clear, .indigo.opacity(0.5), .pink.opacity(0.7),
            ])
            .opacity(strength)
        }
        .ignoresSafeArea()
    }
}

extension View {
    func card(tint: Color? = nil) -> some View {
        frame(maxWidth: .infinity, alignment: .leading)
            .padding(18)
            .glassEffect(tint.map { .regular.tint($0.opacity(0.28)) } ?? .regular, in: .rect(cornerRadius: 22))
    }
}

struct CardTitle: View {
    let title: String
    let symbol: String
    var detail: String?

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.title3)
                .foregroundStyle(.tint)
                .frame(width: 24)
            Text(title).font(.headline)
            Spacer()
            if let detail { Text(detail).font(.subheadline).foregroundStyle(.secondary) }
        }
    }
}

/// El icono real del navegador instalado.
struct BrowserIcon: View {
    let kind: BrowserKind
    var size: CGFloat = 28

    var body: some View {
        let bundle = switch kind {
        case .chrome: "com.google.Chrome"
        case .edge: "com.microsoft.edgemac"
        case .firefox: "org.mozilla.firefox"
        }
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                .resizable()
                .frame(width: size, height: size)
        } else {
            Image(systemName: "globe").font(.system(size: size * 0.7)).frame(width: size, height: size)
        }
    }
}

struct StatusPill: View {
    let text: String
    let color: Color

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(text).font(.caption.weight(.medium))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(color.opacity(0.14), in: Capsule())
    }
}
