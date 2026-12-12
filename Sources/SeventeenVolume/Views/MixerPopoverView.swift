import AppKit
import ServiceManagement
import SwiftUI

@available(macOS 14.2, *)
struct MixerPopoverView: View {
    @ObservedObject var mixer: AudioMixerManager
    @State private var launchAtLogin: Bool = SMAppService.mainApp.status == .enabled

    private var activeApps: [AppAudioEntry] {
        mixer.apps.filter { $0.isPlaying || $0.isTapped || $0.isMuted || $0.volume < 0.999 }
    }

    private var displayedApps: [AppAudioEntry] {
        mixer.showAllApps ? mixer.apps : activeApps
    }

    private var hasAnyModifiedApp: Bool {
        mixer.apps.contains { $0.isTapped || $0.isMuted || $0.volume < 0.999 }
    }

    private var masterSliderBinding: Binding<Double> {
        Binding(
            get: { Double(mixer.isMasterMuted ? 0 : mixer.masterVolume) },
            set: { newValue in
                mixer.setMasterVolume(Float(newValue))
            }
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            headerSection

            Divider()

            masterSection

            if let error = mixer.permissionError {
                permissionBanner(message: error)
            }

            Divider()

            appListSection

            Divider()

            footerSection
        }
        .frame(width: 384)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear {
            launchAtLogin = SMAppService.mainApp.status == .enabled
        }
    }

    private var headerSection: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                if let appIcon = NSApp.applicationIconImage {
                    Image(nsImage: appIcon)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 20, height: 20)
                } else {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                }
                Text("17Volume")
                    .font(.system(size: 14, weight: .semibold))
            }

            Spacer()

            Button(action: { mixer.manualRefresh() }) {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("アプリ一覧を更新")

            Picker("", selection: $mixer.showAllApps) {
                Text("再生中 (\(activeApps.count))").tag(false)
                Text("すべて (\(mixer.apps.count))").tag(true)
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .controlSize(.small)
            .frame(width: 164)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var masterSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label(mixer.outputDeviceName, systemImage: "hifispeaker.fill")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer()

                Text(mixer.isMasterMuted ? "ミュート" : "\(Int((mixer.masterVolume * 100).rounded()))%")
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(mixer.isMasterMuted ? .red : .primary)
            }

            HStack(spacing: 8) {
                Button(action: { mixer.toggleMasterMute() }) {
                    Image(systemName: mixer.isMasterMuted || mixer.masterVolume == 0 ? "speaker.slash.fill" : "speaker.wave.3.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(mixer.isMasterMuted ? .red : .primary)
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
                .help(mixer.isMasterMuted ? "マスターミュート解除" : "マスターミュート")

                Slider(value: masterSliderBinding, in: 0.0...1.0)
                    .controlSize(.regular)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func permissionBanner(message: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .font(.system(size: 12))
                Text(message)
                    .font(.system(size: 11))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Button("システム設定を開く") {
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                    NSWorkspace.shared.open(url)
                }
            }
            .controlSize(.small)
            .buttonStyle(.borderedProminent)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.12))
    }

    private var appRowsStack: some View {
        VStack(spacing: 6) {
            ForEach(displayedApps) { app in
                AppVolumeRowView(
                    app: app,
                    onVolumeChange: { volume in
                        mixer.setVolume(volume, for: app.id)
                    },
                    onToggleMute: {
                        mixer.toggleMute(for: app.id)
                    },
                    onReset: {
                        mixer.resetApp(app.id)
                    }
                )
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 10)
    }

    private var appListSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("アプリケーションごとの音量")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.top, 9)

            if displayedApps.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "music.note.list")
                        .font(.system(size: 24))
                        .foregroundStyle(.tertiary)
                    Text(mixer.showAllApps ? "オーディオを使用しているアプリが見つかりません" : "現在再生中のアプリはありません")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                    if !mixer.showAllApps && !mixer.apps.isEmpty {
                        Button("すべてのアプリを表示 (\(mixer.apps.count))") {
                            mixer.showAllApps = true
                        }
                        .controlSize(.small)
                        .buttonStyle(.link)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
            } else if displayedApps.count <= 5 {
                // Direct VStack so MenuBarExtra(.window) sizes intrinsically without collapsing
                appRowsStack
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                // Explicit height so ScrollView inside MenuBarExtra(.window) never collapses to 0
                ScrollView(.vertical, showsIndicators: true) {
                    appRowsStack
                }
                .frame(height: 350)
            }
        }
    }

    private var footerSection: some View {
        HStack(spacing: 10) {
            Toggle("ログイン時に起動", isOn: $launchAtLogin)
                .toggleStyle(.checkbox)
                .controlSize(.small)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .onChange(of: launchAtLogin) { _, newValue in
                    do {
                        if newValue {
                            try SMAppService.mainApp.register()
                        } else {
                            try SMAppService.mainApp.unregister()
                        }
                    } catch {
                        launchAtLogin = SMAppService.mainApp.status == .enabled
                    }
                }

            Spacer()

            if hasAnyModifiedApp {
                Button("すべてリセット") {
                    mixer.resetAllApps()
                }
                .controlSize(.small)
                .buttonStyle(.bordered)
            }

            Button("終了") {
                mixer.teardownAll()
                NSApplication.shared.terminate(nil)
            }
            .controlSize(.small)
            .buttonStyle(.bordered)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }
}
