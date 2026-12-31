import SwiftUI

/// Official Perun attribution footer matching Artkollen & VildaLeder.
struct PerunFooter: View {
    private static let website = URL(string: "https://perun.se")!

    var body: some View {
        Link(destination: Self.website) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 14) {
                    logo
                    attribution.fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: 0)
                    arrow
                }
                VStack(alignment: .leading, spacing: 10) {
                    logo
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        attribution
                        Spacer(minLength: 0)
                        arrow
                    }
                }
            }
            .padding(14)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(Color.secondary.opacity(0.16), lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Skapad av Perun. Utforska fler appar")
        .accessibilityHint("Öppnas i webbläsaren")
        .accessibilityIdentifier("perun-footer")
    }

    private var logo: some View {
        Image("PerunLogo")
            .resizable()
            .scaledToFit()
            .frame(width: 118, height: 40)
            .padding(.horizontal, 3)
            .padding(.vertical, 4)
            .background(Color(red: 0.96, green: 0.93, blue: 0.89), in: RoundedRectangle(cornerRadius: 9))
            .accessibilityHidden(true)
    }

    private var attribution: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("Skapad av Perun")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Text("Utforska fler appar")
                .font(.headline)
                .foregroundStyle(Color.accentColor)
        }
    }

    private var arrow: some View {
        Image(systemName: "arrow.up.right")
            .font(.footnote.weight(.semibold))
            .foregroundStyle(Color.accentColor)
            .accessibilityHidden(true)
    }
}
