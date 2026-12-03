import SwiftUI

/// The app's settings, in the window behind ⌘, and the sliders button in the
/// header: how still the backdrop is, and where a stamp lands.
struct SettingsView: View {
    @AppStorage(Preference.livingGradient) private var living = Preference.livingGradientDefault
    @AppStorage(Preference.snapToBeat) private var snap = true

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $living) {
                    VStack(alignment: .leading, spacing: Theme.tight) {
                        Text("Living backdrop")
                        Theme.Caption(text: "The glow behind the window breathes slowly. The colours themselves never change.")
                    }
                }
                .toggleStyle(.switch)
            } header: {
                Theme.SectionLabel(text: "Backdrop")
            } footer: {
                Theme.Caption(text: "One fixed palette: deep navy, a cool blue for anything you can press, and a single warm glow. Nothing turns with the clock, so no combination here is accidental. Off by default, so the window is still until you ask otherwise.")
            }

            Section {
                Toggle(isOn: $snap) {
                    VStack(alignment: .leading, spacing: Theme.tight) {
                        Text("Snap to beat")
                        Theme.Caption(text: "A stamp lands on the nearest quarter beat instead of wherever the playhead was.")
                    }
                }
                .toggleStyle(.switch)
            } header: {
                Theme.SectionLabel(text: "Timing")
            } footer: {
                Theme.Caption(text: "Needs a BPM and a first beat. The zoom strip in the Beat face draws the grid it snaps to.")
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .preferredColorScheme(.dark)
    }
}
