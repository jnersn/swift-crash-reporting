import SwiftUI

/// Standard Settings row: a toggle bound to ``CrashReporting/isEnabled`` with a footnote.
/// Place it next to `TelemetrySettingsRow`.
public struct CrashReportingSettingsRow: View {
    // Same key/store as `CrashReporting.isEnabled` (UserDefaults.standard), so the row tracks external changes.
    @AppStorage(CrashReportingCore.enabledKey) private var isOn = true

    public init() {}

    public var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle(isOn: $isOn) {
                Text("crashreporting.toggle.title", bundle: .module)
            }
            Text("crashreporting.toggle.footnote", bundle: .module)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .onChange(of: isOn) { _, newValue in
            CrashReporting.isEnabled = newValue
        }
    }
}

#Preview {
    Form { CrashReportingSettingsRow() }
}
