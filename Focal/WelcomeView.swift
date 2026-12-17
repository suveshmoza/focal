import SwiftUI

struct WelcomeView: View {
    let model: Workspace
    let isTargeted: Bool

    var body: some View {
        GeometryReader { geometry in
            let compact = geometry.size.height < 450
            VStack(spacing: 0) {
                WelcomeArtwork(isTargeted: isTargeted)
                    .scaleEffect(compact ? 0.77 : 1)
                    .frame(height: compact ? 120 : 162)
                    .accessibilityHidden(true)

                Text("Welcome to Focal")
                    .font(.system(size: compact ? 30 : 36, weight: .bold))
                    .accessibilityAddTraits(.isHeader)
                    .padding(.top, compact ? 12 : 22)
                Text("Add folders to your library or open individual photos and videos.")
                    .font(.system(size: compact ? 14 : 15))
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 9)

                HStack(spacing: 12) {
                    Button(action: model.chooseFolders) {
                        Label("Choose Folders…", systemImage: "folder.badge.plus")
                            .frame(minWidth: 138)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color(red: 0.15, green: 0.43, blue: 0.32))
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("welcome.choose")
                    .accessibilityHint("Adds photos and videos from the selected folders and their subfolders.")
                    Button(action: model.choosePhoto) {
                        Label("Open Files…", systemImage: "photo")
                            .frame(minWidth: 126)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("welcome.open")
                    .accessibilityHint("Opens photos and videos without adding their folders to the library.")
                }
                .controlSize(compact ? .large : .extraLarge)
                .padding(.top, compact ? 20 : 28)

                Text(isTargeted ? "Drop to add folders or open files" : "Or drag files and folders here")
                    .font(.callout)
                    .foregroundStyle(isTargeted ? .primary : .secondary)
                    .padding(.top, compact ? 12 : 17)
            }
            .padding(.bottom, geometry.safeAreaInsets.top)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

private struct WelcomeArtwork: View {
    let isTargeted: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var opened = false

    var body: some View {
        let spread: CGFloat = reduceMotion ? 1 : (isTargeted ? 1.18 : (opened ? 1 : 0.75))
        ZStack {
            printView("AlpineLake", spread: -spread)
            printView("SunsetCoast", spread: spread)
            Image("FocalMark")
                .resizable()
                .interpolation(.high)
                .frame(width: 128, height: 128)
                .shadow(color: .black.opacity(0.14), radius: 6, y: 4)
                .shadow(color: .black.opacity(0.12), radius: 1, y: 1)
                .offset(y: 18)
        }
        .frame(width: 360, height: 162)
        .animation(reduceMotion ? nil : .spring(duration: 0.42, bounce: 0.12), value: spread)
        .onAppear { opened = true }
    }

    private func printView(_ name: String, spread: CGFloat) -> some View {
        Image(name)
            .resizable()
            .frame(width: 140, height: 112)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .padding(4)
            .background(.white, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .shadow(color: .black.opacity(0.16), radius: 7, y: 5)
            .shadow(color: .black.opacity(0.08), radius: 1, y: 1)
            .rotationEffect(.degrees(12 * spread))
            .offset(x: 84 * spread, y: -5)
    }
}
