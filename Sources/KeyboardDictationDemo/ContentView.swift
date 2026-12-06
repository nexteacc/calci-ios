import AVFoundation
#if SWIFT_PACKAGE
import CalciCredentials
#endif
import SwiftUI

struct ContentView: View {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var inkModels = HandwritingModelSetup()
    @FocusState private var trialFocused: Bool
    @State private var focusedForSetup = false
    @State private var microphone = AVAudioApplication.shared.recordPermission
    @State private var text = ""
    @State private var key = ""
    @State private var saved = APIKeyStore.read() != nil
    @State private var keyError = false
    @State private var keyboardHand = KeyboardHand.read()
    @State private var layoutError = false

    @State private var provider = APIKeyStore.read("Calci.Provider") ?? "OpenAI"

    var body: some View {
        Form {
            Section {
                statusRow("麦克风", value: Text(microphoneStatus),
                          completed: microphone == .granted ? "已允许" : nil)
                if microphone == .undetermined {
                    Button("允许使用麦克风", action: requestMicrophone)
                } else if microphone == .denied {
                    Button("在设置中允许麦克风", action: openSettings)
                }
            } header: {
                stepTitle("1. 权限")
            }

            Section {
                Button("打开设置", action: openSettings)
            } header: {
                stepTitle("2. 添加键盘")
            }

            Section {
                modelStatusRow("中文", progress: inkModels.chineseProgress, isReady: inkModels.isChineseReady)
                modelStatusRow("英文", progress: inkModels.englishProgress, isReady: inkModels.isEnglishReady)
                if let hint = inkModels.connectionHint {
                    if trialFocused {
                        Text(hint).font(.footnote).foregroundStyle(.secondary)
                    } else {
                        Button("打开键盘", action: focusForSetup)
                    }
                }
                if inkModels.needsRetry {
                    Button("重试") {
                        inkModels.retry()
                        focusForSetup()
                    }
                    .disabled(!inkModels.canRetry)
                }
            } header: {
                stepTitle("手写模型")
            }

            Section {
                TextField("听写结果会出现在这里", text: $text, axis: .vertical)
                    .lineLimit(2...5)
                    .focused($trialFocused)
                    .simultaneousGesture(TapGesture().onEnded { focusedForSetup = false })
            } header: {
                stepTitle("3. 试一句")
            } footer: {
                Text("切到 Calci，按住圆键说话，松手结束。")
            }

            Section {
                Toggle("左手", isOn: layoutSelection(.left)).toggleStyle(.switch).tint(.green)
                Toggle("右手", isOn: layoutSelection(.right)).toggleStyle(.switch).tint(.green)
                Toggle("底部布局", isOn: layoutSelection(.bottom)).toggleStyle(.switch).tint(.green)
                if layoutError { Text("布局未保存，请重试。") }
            } header: {
                stepTitle("键盘布局")
            }

            Section {
                Picker("服务", selection: $provider) {
                    Text("OpenAI").tag("OpenAI")
                    Text("豆包").tag("Doubao")
                }.pickerStyle(.menu)
                .onChange(of: provider, initial: true) {
                    key = ""
                    keyError = !APIKeyStore.save(provider, "Calci.Provider")
                    saved = APIKeyStore.read("Calci." + provider) != nil
                }
                SecureField(saved ? "输入新密钥" : "输入 API 密钥", text: $key)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                if !key.isEmpty {
                    Button("保存密钥") {
                        let value = key.trimmingCharacters(in: .whitespacesAndNewlines)
                        keyError = value.isEmpty || !APIKeyStore.save(value, "Calci." + provider)
                        if !keyError { saved = true; key = "" }
                    }
                } else if saved {
                    Button("移除已保存的密钥", role: .destructive) {
                        keyError = !APIKeyStore.remove("Calci." + provider)
                        if !keyError { saved = false }
                    }
                }
                if keyError { Text("密钥未更新，请重试。") }
            } header: { stepTitle("转写") }
        }
        .navigationTitle("Calci")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: scenePhase, initial: true) {
            guard scenePhase == .active else {
                inkModels.stop()
                return
            }
            microphone = AVAudioApplication.shared.recordPermission
            inkModels.prepare()
            if !inkModels.isReady { focusForSetup() }
        }
        .onChange(of: text) { focusedForSetup = false }
        .onChange(of: trialFocused) {
            if trialFocused && scenePhase == .active { inkModels.prepare() }
            if !trialFocused { focusedForSetup = false }
        }
        .onChange(of: inkModels.isReady) {
            if inkModels.isReady && focusedForSetup {
                focusedForSetup = false
                trialFocused = false
            }
        }
        .onDisappear { inkModels.stop() }
    }

    private func focusForSetup() {
        guard !trialFocused else { return }
        focusedForSetup = true
        trialFocused = true
    }

    private func layoutSelection(_ hand: KeyboardHand) -> Binding<Bool> {
        Binding(
            get: { keyboardHand == hand },
            set: { enabled in
                guard enabled, hand != keyboardHand else { return }
                layoutError = !hand.save()
                if !layoutError { keyboardHand = hand }
            }
        )
    }

    private func stepTitle(_ title: String) -> some View {
        Text(title)
            .font(.headline)
            .foregroundStyle(.primary)
            .textCase(nil)
    }

    private func statusRow(_ title: LocalizedStringKey, value: Text, completed: LocalizedStringKey?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            Text(title)
                .foregroundStyle(.primary)
            Spacer(minLength: 12)
            if let completed {
                Image(systemName: "checkmark")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.green)
                    .accessibilityLabel(Text(completed))
            } else {
                value
                    .font(.subheadline)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.trailing)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func modelStatusRow(_ title: LocalizedStringKey, progress: Double, isReady: Bool) -> some View {
        statusRow(title, value: Text(min(progress, 0.99), format: .percent.precision(.fractionLength(0))),
                  completed: isReady ? "已下载" : nil)
    }

    private var microphoneStatus: String {
        switch microphone {
        case .granted: "已允许"
        case .denied: "未允许"
        default: "未请求"
        }
    }

    private func requestMicrophone() {
        Task { @MainActor in
            _ = await AVAudioApplication.requestRecordPermission()
            microphone = AVAudioApplication.shared.recordPermission
        }
    }

    private func openSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
    }

}

@MainActor
final class HandwritingModelSetup: ObservableObject {
    @Published private var status: InkSetupStatus?
    @Published private(set) var connectionHint: String?

    private var session: String?
    private var heartbeat: Task<Void, Never>?
    private var started: Double = 0

    var isChineseReady: Bool { status?.chinese == "ready" }
    var isEnglishReady: Bool { status?.english == "ready" }
    var chineseProgress: Double { isChineseReady ? 1 : (status?.chineseProgress ?? 0) }
    var englishProgress: Double { isEnglishReady ? 1 : (status?.englishProgress ?? 0) }
    var isReady: Bool { isChineseReady && isEnglishReady }
    var needsRetry: Bool { !isReady }
    var canRetry: Bool {
        session == nil || connectionHint != nil || [status?.chinese, status?.english].contains {
            $0 == "stalled" || $0?.hasPrefix("error:") == true
        }
    }

    func prepare() {
        guard session == nil else { return }
        let id = UUID().uuidString
        let cached = InkSetupLink.readStatus()
        session = id
        started = Date().timeIntervalSince1970
        status = InkSetupStatus(session: id, chinese: cached?.chinese == "ready" ? "ready" : "waiting",
                                english: cached?.english == "ready" ? "ready" : "waiting")
        connectionHint = nil
        InkSetupLink.postRequest(id, active: true)
        heartbeat = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard let self, self.session == id else { return }
                self.tick(id)
            }
        }
    }

    func retry() {
        stop()
        prepare()
    }

    func stop() {
        heartbeat?.cancel()
        heartbeat = nil
        if let session { InkSetupLink.postRequest(session, active: false) }
        session = nil
    }

    private func tick(_ id: String) {
        let now = Date().timeIntervalSince1970
        if let received = InkSetupLink.readStatus(), received.session == id {
            status = received
            let terminal = [received.chinese, received.english].allSatisfy { $0 == "ready" || $0.hasPrefix("error") }
            if terminal {
                connectionHint = nil
                stop()
                return
            }
            connectionHint = now - received.updated > 6 ? "用地球键切到 Calci" : nil
        } else if now - started > 3 {
            if isReady {
                stop()
                return
            }
            connectionHint = "用地球键切到 Calci"
        }
        InkSetupLink.postRequest(id, active: true)
    }

}
