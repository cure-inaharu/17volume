import SwiftUI

struct AppVolumeRowView: View {
    let app: AppAudioEntry
    let onVolumeChange: (Float) -> Void
    let onToggleMute: () -> Void
    let onReset: () -> Void

    private var isModified: Bool {
        app.isMuted || app.volume < 0.999
    }

    private var sliderBinding: Binding<Double> {
        Binding(
            get: { Double(app.isMuted ? 0 : app.volume) },
            set: { newValue in
                onVolumeChange(Float(newValue))
            }
        )
    }

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 10) {
                ZStack(alignment: .bottomTrailing) {
                    Image(nsImage: app.icon)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 28, height: 28)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

                    if app.isPlaying {
                        Circle()
                            .fill(Color.green)
                            .frame(width: 8, height: 8)
                            .overlay(
                                Circle()
                                    .stroke(Color(nsColor: .windowBackgroundColor), lineWidth: 1.5)
                            )
                            .offset(x: 2, y: 2)
                    }
                }

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(app.name)
                            .font(.system(size: 13, weight: .medium))
                            .lineLimit(1)
                            .truncationMode(.tail)

                        if app.isPlaying {
                            Text("再生中")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(.green)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color.green.opacity(0.14), in: Capsule())
                        }
                    }

                    // Level meter bar (visible when tapped and audio is flowing)
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule()
                                .fill(Color.primary.opacity(0.08))
                            if app.peakLevel > 0.002 {
                                Capsule()
                                    .fill(
                                        LinearGradient(
                                            colors: [.green, .yellow, .orange],
                                            startPoint: .leading,
                                            endPoint: .trailing
                                        )
                                    )
                                    .frame(width: max(2, geo.size.width * CGFloat(min(1.0, app.peakLevel))))
                                    .animation(.linear(duration: 0.08), value: app.peakLevel)
                            }
                        }
                    }
                    .frame(height: 3)
                }

                Spacer(minLength: 4)

                if isModified {
                    Button(action: onReset) {
                        Image(systemName: "arrow.counterclockwise")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("100%にリセット")
                }

                Text(app.isMuted ? "ミュート" : "\(Int((app.volume * 100).rounded()))%")
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(app.isMuted ? .red : .secondary)
                    .frame(width: 48, alignment: .trailing)
            }

            HStack(spacing: 8) {
                Button(action: onToggleMute) {
                    Image(systemName: app.isMuted || app.volume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(app.isMuted ? .red : .secondary)
                        .frame(width: 20, height: 20)
                }
                .buttonStyle(.plain)
                .help(app.isMuted ? "ミュート解除" : "ミュート")

                Slider(value: sliderBinding, in: 0.0...1.0)
                    .controlSize(.small)
                    .tint(app.isMuted ? .gray : .accentColor)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(app.isPlaying ? 0.055 : 0.03))
        )
        .fixedSize(horizontal: false, vertical: true)
    }
}
