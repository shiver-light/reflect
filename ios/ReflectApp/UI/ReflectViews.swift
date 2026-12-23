import CoreImage.CIFilterBuiltins
import ReplayKit
import SwiftUI
import WebRTC

struct ReflectRootView: View {
    @ObservedObject var manager: SessionManager

    var body: some View {
        ZStack {
            Color(red: 0.04, green: 0.04, blue: 0.04).ignoresSafeArea()

            switch manager.screen {
            case .home:
                HomeView(manager: manager)
            case .shareWaiting:
                ShareWaitingView(manager: manager)
            case .joinCode:
                JoinCodeView(manager: manager)
            case .connecting:
                ConnectingView(manager: manager)
            case .sharing:
                SharingView(manager: manager)
            case .viewer:
                ViewerView(manager: manager)
            case .settings:
                SettingsView(manager: manager)
            }
        }
        .preferredColorScheme(.dark)
    }
}

private struct HomeView: View {
    @ObservedObject var manager: SessionManager

    var body: some View {
        VStack {
            HStack {
                Text("Reflect · 映")
                    .font(.headline)
                Spacer()
                Button("Settings") {
                    manager.screen = .settings
                }
                .foregroundColor(.gray)
            }
            Spacer()
            VStack(spacing: 14) {
                Button {
                    manager.startHostSession()
                } label: {
                    Text("Share Screen")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(Color.white)
                        .foregroundColor(.black)
                        .cornerRadius(10)
                }

                Button {
                    manager.screen = .joinCode
                } label: {
                    Text("Watch Screen")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.gray.opacity(0.4)))
                        .foregroundColor(.white)
                }
            }
            Spacer()
            Text("1-to-1 P2P · STUN-only · No Relay")
                .font(.caption)
                .foregroundColor(.gray)
        }
        .padding(24)
    }
}

private struct ShareWaitingView: View {
    @ObservedObject var manager: SessionManager

    var body: some View {
        VStack {
            Text("Share Screen").font(.headline)
            Spacer()
            VStack(spacing: 16) {
                Text(manager.code.isEmpty ? "------" : manager.code)
                    .font(.system(size: 36, weight: .bold, design: .monospaced))
                    .tracking(6)

                if let qr = generateQR(from: manager.shareLink) {
                    Image(uiImage: qr)
                        .interpolation(.none)
                        .resizable()
                        .frame(width: 180, height: 180)
                        .padding(8)
                        .background(Color.white)
                }

                Text(manager.statusText).font(.subheadline).foregroundColor(.gray)

                if !manager.errorText.isEmpty {
                    Text(manager.errorText)
                        .font(.caption)
                        .foregroundColor(.red)
                        .multilineTextAlignment(.center)
                }

                if !manager.shareLink.isEmpty {
                    Button("Copy Share Link") {
                        UIPasteboard.general.string = manager.shareLink
                    }
                    .buttonStyle(.bordered)
                }

                if let req = manager.pendingJoin {
                    VStack(spacing: 12) {
                        Text("Viewer Request")
                            .font(.headline)
                        Text("\(req.viewerLabel) wants to view your screen directly over P2P.")
                            .font(.subheadline)
                            .foregroundColor(.gray)
                            .multilineTextAlignment(.center)
                        HStack(spacing: 12) {
                            Button("Decline") {
                                manager.respondToJoinRequest(accepted: false)
                            }
                            .buttonStyle(.bordered)
                            Button("Accept & Share") {
                                manager.respondToJoinRequest(accepted: true)
                            }
                            .buttonStyle(.borderedProminent)
                        }
                    }
                    .padding(16)
                    .background(Color.white.opacity(0.08))
                    .cornerRadius(12)
                }
            }
            Spacer()
            Button("Cancel") {
                manager.endSession(reason: "user_cancelled")
            }
            .buttonStyle(.bordered)
        }
        .padding(24)
    }

    private func generateQR(from string: String) -> UIImage? {
        guard !string.isEmpty else { return nil }
        let context = CIContext()
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(string.utf8)
        guard let output = filter.outputImage,
              let cgImage = context.createCGImage(output, from: output.extent) else {
            return nil
        }
        return UIImage(cgImage: cgImage)
    }
}

private struct JoinCodeView: View {
    @ObservedObject var manager: SessionManager
    @State private var code = ""

    var body: some View {
        VStack(spacing: 16) {
            Text("Enter 6-Digit Code").font(.headline)
            TextField("000000", text: $code)
                .keyboardType(.numberPad)
                .multilineTextAlignment(.center)
                .font(.system(size: 28, design: .monospaced))
                .padding()
                .background(Color.white.opacity(0.06))
                .cornerRadius(8)
                .onChange(of: code) { val in
                    code = String(val.filter(\.isNumber).prefix(6))
                }

            if !manager.errorText.isEmpty {
                Text(manager.errorText).font(.caption).foregroundColor(.red)
            }

            HStack(spacing: 12) {
                Button("Back") {
                    manager.screen = .home
                }
                .buttonStyle(.bordered)

                Button("Connect") {
                    manager.startViewerSession(codeOrToken: code)
                }
                .buttonStyle(.borderedProminent)
                .disabled(code.count != 6)
            }
        }
        .padding(24)
    }
}

private struct ConnectingView: View {
    @ObservedObject var manager: SessionManager

    var body: some View {
        VStack(spacing: 16) {
            if manager.errorText.isEmpty {
                ProgressView()
                Text(manager.statusText).font(.subheadline)
            } else {
                Text("Connection Failed").font(.headline)
                Text(manager.errorText).font(.subheadline).foregroundColor(.red)
            }
            Button(manager.errorText.isEmpty ? "Cancel" : "Back") {
                manager.endSession(reason: "user_cancelled")
            }
            .buttonStyle(.bordered)
        }
        .padding(24)
    }
}

private struct SharingView: View {
    @ObservedObject var manager: SessionManager

    var body: some View {
        VStack {
            Text("Sharing Screen (P2P)").font(.headline)
            Spacer()
            VStack(spacing: 12) {
                BroadcastPickerRepresentable(bundleIdentifier: (Bundle.main.bundleIdentifier ?? "") + ".broadcast")
                    .frame(width: 64, height: 64)
                    .background(Color.white)
                    .clipShape(Circle())
                Text(manager.capturedFrames > 0 ? "Broadcasting P2P" : "Tap icon above -> Start Broadcast")
                    .font(.caption)
                    .foregroundColor(manager.capturedFrames > 0 ? .green : .yellow)
                Text(manager.statusText).font(.subheadline).foregroundColor(.green)
                Text("\(manager.stats.width)x\(manager.stats.height) · \(manager.stats.fps)fps · \(manager.stats.bitrateKbps)kbps · \(manager.stats.rttMs)ms")
                    .font(.system(.caption, design: .monospaced))
                    .foregroundColor(.gray)
                Text("ICE: \(manager.stats.candidateType)")
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundColor(.gray)
            }
            Spacer()
            Button("Stop Sharing") {
                manager.endSession(reason: "user_ended")
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
        }
        .padding(24)
    }
}

private struct ViewerView: View {
    @ObservedObject var manager: SessionManager

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.ignoresSafeArea()
            if let track = manager.remoteVideoTrack {
                RTCVideoViewRepresentable(videoTrack: track)
                    .ignoresSafeArea()
            }
            HStack {
                Text(
                    manager.showStats
                    ? "\(manager.stats.width)x\(manager.stats.height) · \(manager.stats.fps)fps · \(manager.stats.bitrateKbps)kbps · \(manager.stats.rttMs)ms"
                    : "P2P Live"
                )
                .font(.system(.caption, design: .monospaced))
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.black.opacity(0.75))
                .cornerRadius(8)

                Spacer()

                Button("Stats") {
                    manager.showStats.toggle()
                }
                .buttonStyle(.bordered)

                Button("Disconnect") {
                    manager.endSession(reason: "user_ended")
                }
                .buttonStyle(.bordered)
                .tint(.red)
            }
            .padding(14)
        }
    }
}

private struct SettingsView: View {
    @ObservedObject var manager: SessionManager
    @State private var ws = ""
    @State private var stun = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Settings").font(.headline)
            Text("Signaling WebSocket URL").font(.caption).foregroundColor(.gray)
            TextField("ws://...", text: $ws)
                .textFieldStyle(.roundedBorder)
            Text("STUN Server URL (STUN-only)").font(.caption).foregroundColor(.gray)
            TextField("stun:...", text: $stun)
                .textFieldStyle(.roundedBorder)

            if !manager.errorText.isEmpty {
                Text(manager.errorText).font(.caption).foregroundColor(.red)
            }

            HStack {
                Button("Back") { manager.screen = .home }.buttonStyle(.bordered)
                Button("Save") { manager.updateSettings(ws: ws, stun: stun) }.buttonStyle(.borderedProminent)
            }
            Spacer()
        }
        .padding(24)
        .onAppear {
            ws = manager.wsUrl
            stun = manager.stunUrl
        }
    }
}

private struct BroadcastPickerRepresentable: UIViewRepresentable {
    let bundleIdentifier: String

    func makeUIView(context: Context) -> RPSystemBroadcastPickerView {
        let picker = RPSystemBroadcastPickerView(frame: CGRect(x: 0, y: 0, width: 64, height: 64))
        picker.preferredExtension = bundleIdentifier
        picker.showsMicrophoneButton = false
        return picker
    }

    func updateUIView(_ uiView: RPSystemBroadcastPickerView, context: Context) {}
}

private struct RTCVideoViewRepresentable: UIViewRepresentable {
    let videoTrack: RTCVideoTrack

    func makeUIView(context: Context) -> RTCMTLVideoView {
        let view = RTCMTLVideoView(frame: .zero)
        view.videoContentMode = .scaleAspectFit
        videoTrack.add(view)
        return view
    }

    func updateUIView(_ uiView: RTCMTLVideoView, context: Context) {}
}
