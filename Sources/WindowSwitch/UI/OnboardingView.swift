import SwiftUI

struct OnboardingView: View {
    @ObservedObject var permissions: PermissionsManager
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.accentColor.opacity(0.16))
                        .frame(width: 46, height: 46)
                    Image(systemName: "macwindow.on.rectangle")
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text("Welcome to Window Switch")
                        .font(.system(size: 18, weight: .semibold))
                    Text("Grant the two macOS permissions below so Cmd+Tab and Cmd+` can switch windows with live thumbnails.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            VStack(spacing: 12) {
                PermissionRow(
                    icon: "accessibility",
                    title: "Accessibility",
                    description: "Required to intercept Cmd+Tab / Cmd+`, list windows across Spaces, and raise or unminimize windows.",
                    isGranted: permissions.hasAccessibility,
                    buttonTitle: "Open Accessibility Settings",
                    action: { permissions.requestAccessibility() }
                )

                PermissionRow(
                    icon: "rectangle.dashed.badge.record",
                    title: "Screen Recording",
                    description: "Required to capture high-resolution thumbnails of your open windows via ScreenCaptureKit.",
                    isGranted: permissions.hasScreenRecording,
                    buttonTitle: "Open Screen Recording Settings",
                    action: { permissions.requestScreenRecording() }
                )
            }

            Text("Permission status updates automatically. If macOS prompts to quit & reopen after enabling Screen Recording, allow it to restart Window Switch.")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Button("Re-check Status") {
                    permissions.refresh()
                }
                Spacer()
                Button(permissions.allGranted ? "Done" : "Continue Anyway") {
                    onClose()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
            }
            .padding(.top, 4)
        }
        .padding(24)
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct PermissionRow: View {
    let icon: String
    let title: String
    let description: String
    let isGranted: Bool
    let buttonTitle: String
    let action: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(isGranted ? .green : .orange)
                .frame(width: 28, height: 28)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(title)
                        .font(.system(size: 13.5, weight: .semibold))
                    Label(
                        isGranted ? "Granted" : "Required",
                        systemImage: isGranted ? "checkmark.circle.fill" : "exclamationmark.circle.fill"
                    )
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(isGranted ? .green : .orange)
                }

                Text(description)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                if !isGranted {
                    Button(buttonTitle, action: action)
                        .controlSize(.small)
                        .padding(.top, 4)
                }
            }

            Spacer(minLength: 0)
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(0.04))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(
                    isGranted ? Color.green.opacity(0.35) : Color.primary.opacity(0.1),
                    lineWidth: 1
                )
        )
    }
}
