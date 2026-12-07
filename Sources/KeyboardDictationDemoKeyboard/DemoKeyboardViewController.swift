import AVFoundation
import OSLog
import ObjectiveC
import Network
#if SWIFT_PACKAGE
import CalciCredentials
#endif
import UIKit

private let log = Logger(subsystem: "net.stupidtech.keyboard-dictation-demo.keyboard", category: "dictation")

private final class DiagnosticLog: @unchecked Sendable {
    static let shared = DiagnosticLog()
    private let queue = DispatchQueue(label: "calci.diagnostics", qos: .utility)
    private let directory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("calci-diagnostics", isDirectory: true)
    private var day: String?
    private var file: FileHandle?

    func append(_ message: String) {
        let now = Date()
        let uptimeMs = Int(ProcessInfo.processInfo.systemUptime * 1000)
        queue.async {
            let timestamp = now.formatted(.iso8601.time(includingFractionalSeconds: true))
            let line = Data("\(timestamp) uptimeMs=\(uptimeMs) \(message)\n".utf8)
            do {
                let date = now.formatted(.iso8601.year().month().day().dateSeparator(.dash))
                if self.day != date || self.file == nil {
                    try self.file?.close()
                    self.file = nil
                    try FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
                    let url = self.directory.appendingPathComponent(date + ".log")
                    if !FileManager.default.fileExists(atPath: url.path) {
                        guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
                            throw CocoaError(.fileWriteUnknown)
                        }
                    }
                    let file = try FileHandle(forWritingTo: url)
                    try file.seekToEnd()
                    self.file = file
                    self.day = date
                    let expires = now.addingTimeInterval(-7 * 86_400)
                        .formatted(.iso8601.year().month().day().dateSeparator(.dash))
                    if let files = try? FileManager.default.contentsOfDirectory(at: self.directory, includingPropertiesForKeys: nil) {
                        for old in files where old.pathExtension == "log" && old.deletingPathExtension().lastPathComponent < expires {
                            try? FileManager.default.removeItem(at: old)
                        }
                    }
                }
                try self.file?.write(contentsOf: line)
            } catch {
                try? self.file?.close()
                self.file = nil
                log.error("Diagnostic log write failed")
            }
        }
    }
}

@MainActor
private func trace(_ message: String) {
    DiagnosticLog.shared.append(message)
    log.info("\(message, privacy: .public)")
}

private final class DictationButton: UIButton {
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        super.point(inside: point, with: event)
            && hypot(point.x - bounds.midX, point.y - bounds.midY) <= min(bounds.width, bounds.height) / 2
    }
}

private final class KeyboardInputView: UIInputView, UIInputViewAudioFeedback {
    var enableInputClicksWhenVisible: Bool { true }
}

@objc(DemoKeyboardViewController)
final class DemoKeyboardViewController: UIInputViewController {
    // Dimensions of the compact panel, excluding the iOS strip below it.
    private enum Panel {
        static let height: CGFloat = 176
        static let englishHeight: CGFloat = 216
        static let compactEnglishHeight: CGFloat = 192
        static let sideInset: CGFloat = 12
        static let voiceDiameter: CGFloat = 82
        static let meterSize = CGSize(width: 76, height: 24)
        static let actionHeight: CGFloat = 44
        static let actionWidth: CGFloat = 96
        static let deleteWidth: CGFloat = 48
        static let keyCornerRadius: CGFloat = 8
        static let background = UIColor { traits in
            UIColor(white: traits.userInterfaceStyle == .dark ? 0.2 : 0.87, alpha: 0.04)
        }
        static let voiceColor = UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(white: 0.25, alpha: 1)
                : UIColor(red: 0.97, green: 0.97, blue: 0.98, alpha: 1)
        }
        static let sendColor = UIColor(red: 0.18, green: 0.41, blue: 0.98, alpha: 1)
    }

    private let capture = WebAudioCapture()
    private let dictationPanel = UIView()
    private let englishPanel = EnglishKeyboardView(frame: .zero)
    private let modeButton = UIButton(type: .system)
    private var showsEnglish = false
    private lazy var panelHeight = view.heightAnchor.constraint(equalToConstant: Panel.height)
    private let dictateButton = DictationButton(frame: .zero)
    private let meter = UIView()
    private let handwriting = HandwritingCanvas()
    private let handwritingTouchObserver = HandwritingTouchObserver()
    private let handwritingChoices = UIStackView()
    private var handwritingContext: InputContext?
    private var handwritingTask: Task<Void, Never>?
    private let inkRecognizer = HandwritingRecognizer()
    private var setupSession: String?
    private var setupTask: Task<Void, Never>?
    private let setupNotification = "com.sheng.calci.ink-setup" as CFString
    private var lastHandwritingLayout: String?
    private var handwritingTouchNumber = 0
    private let gestureHint = UILabel()
    private var isDictationTouchDown = false
    private var holdOrigin = CGPoint.zero
    private var deletingFromHold = false
    private let wave = CAShapeLayer()
    private let waveFade = CAGradientLayer()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let failureFeedback = UINotificationFeedbackGenerator()
    private var deleteHint: String?
    private var isDictationHoldActive = false
    private var failureClear: Task<Void, Never>?
    private var failureMessage: String?
    private let keyTapFeedback = UISelectionFeedbackGenerator()
    private let pressFeedback = UIImpactFeedbackGenerator(style: .medium)
    private let releaseFeedback = UIImpactFeedbackGenerator(style: .light)
    private let nextKeyboardButton = UIButton(type: .system)
    private let returnButton = UIButton(type: .system)
    private let deleteButton = UIButton(type: .system)
    private var keyboardHand: KeyboardHand?
    private var handConstraints: [NSLayoutConstraint] = []
    private var clearTextTask: Task<Void, Never>?
    private var cursorDocument: UUID?

    private enum EndReason: String {
        case finalized, releasedTooShort, swipeCancelled, gestureCancelled
        case keyboardDisappeared, documentChanged, inputChanged, manualEdit
        case microphoneInterrupted, uploadBackpressure, serviceError, connectionError, timedOut, receiveEnded
    }

    private final class Turn {
        let id = UUID().uuidString.prefix(8)
        var capturedBytes = 0
        var released = false
        var firstTextLogged = false
        let audio: AsyncStream<Data>.Continuation
        var task: Task<Void, Never>?
        var timeout: Task<Void, Never>?
        var connection: PreparedConnection?
        var text = ""
        var done = false
        func complete() {
            done = true
            connection?.close()
            connection = nil
            task?.cancel()
            task = nil
            timeout?.cancel()
            timeout = nil
            audio.finish()
        }
        init(_ audio: AsyncStream<Data>.Continuation) { self.audio = audio }
    }
    private var turns: [Turn] = []
    private var pendingSendDocument: UUID?
    private var recording: Turn?
    /// Text currently inserted for the in-flight partial result, replaced as results refine.
    private var insertedPartial = ""
    private struct InputContext: Equatable {
        let document: UUID
        let before: String?
        let after: String?
        let selection: String?
    }

    private var currentContext: InputContext {
        let proxy = textDocumentProxy
        return InputContext(document: proxy.documentIdentifier,
                            before: proxy.documentContextBeforeInput,
                            after: proxy.documentContextAfterInput,
                            selection: proxy.selectedText)
    }

    private var expectedContext: InputContext?

    private let networkMonitor = NWPathMonitor()
    private var networkType = "unknown"
    private var touchStartedAt: TimeInterval?

    override func loadView() {
        inputView = KeyboardInputView(frame: .zero, inputViewStyle: .default)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        hasDictationKey = true
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown"
        trace("keyboard loaded build=\(version) diagnosticsSchema=11")
        networkMonitor.pathUpdateHandler = { [weak self] path in
            let type: String
            if path.status == .unsatisfied { type = "unavailable" }
            else if path.status == .requiresConnection { type = "requires-connection" }
            else if path.usesInterfaceType(.wifi) { type = "wifi" }
            else if path.usesInterfaceType(.cellular) { type = "cellular" }
            else if path.usesInterfaceType(.wiredEthernet) { type = "wired" }
            else { type = "other" }
            Task { @MainActor [weak self] in self?.networkChanged(to: type) }
        }
        networkMonitor.start(queue: DispatchQueue(label: "calci.network-path"))
        ModelDownloadSession.install()
        configureView()
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), Unmanaged.passUnretained(self).toOpaque(),
                                        { _, observer, _, _, _ in
            guard let observer else { return }
            let controller = Unmanaged<DemoKeyboardViewController>.fromOpaque(observer).takeUnretainedValue()
            Task { @MainActor [weak controller] in controller?.checkModelSetupRequest() }
        }, setupNotification, nil, .deliverImmediately)
        capture.onReady = { [weak self] in trace("web capture ready"); self?.render() }
        capture.onStage = { [weak self] stage, elapsed in
            guard let turn = self?.recording else { return }
            trace("turn=\(turn.id) capture stage=\(stage) webElapsedMs=\(elapsed)")
        }
        capture.onAudio = { [weak self] data, bands in
            guard let self, let turn = self.recording else { return }
            let firstFrame = turn.capturedBytes == 0
            turn.capturedBytes += data.count
            if case .dropped = turn.audio.yield(data) {
                self.showFailure("音频上传滞后")
                self.finish(turn, reason: .uploadBackpressure)
                return
            }
            if firstFrame {
                trace("turn=\(turn.id) first captured frame bytes=\(data.count)")
                self.pressFeedback.impactOccurred()
                self.releaseFeedback.prepare()
            }
            self.updateMeter(bands)
            if firstFrame { self.updateFeedback() }
        }
        capture.onEnded = { [weak self] reason in
            trace("capture ended: \(reason)")
            guard reason != "stopped" else { return }
            log.error("Microphone capture interrupted")
            if let self, let turn = self.recording { self.showFailure("麦克风中断"); self.finish(turn, reason: .microphoneInterrupted) }
        }
        capture.attach(to: view)
        render()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        englishPanel.endInteraction()
        setupTask?.cancel()
        setupTask = nil
        setupSession = nil
        clearHandwriting(reason: "keyboard-hidden")
        isDictationTouchDown = false
        isDictationHoldActive = false
        clearFailure()
        stopRepeatingDelete()
        discardStandby()
        standbyState = "keyboard-hidden"
        finishRecognition(reason: .keyboardDisappeared)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        keyTapFeedback.prepare()
        applyKeyboardHand()
        syncKeyboardAppearance()
        render()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        checkModelSetupRequest()
        prepareStandby()
    }

    private func checkModelSetupRequest() {
        guard isViewLoaded, view.window != nil else { return }
        let session = InkSetupLink.activeRequest()
        guard session != setupSession else { return }
        setupTask?.cancel()
        setupSession = session
        guard let session else { return }
        setupTask = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            trace("handwriting settings setup started")
            await self.inkRecognizer.prepareModels(session: session, fullAccess: self.hasFullAccess) {
                trace("handwriting " + $0)
            }
        }
    }

    override func textDidChange(_ textInput: UITextInput?) {
        super.textDidChange(textInput)
        if let cursorDocument, cursorDocument != textDocumentProxy.documentIdentifier {
            englishPanel.endInteraction()
        }
        if let handwritingContext, handwritingContext != currentContext {
            clearHandwriting(reason: "input-changed")
        }
        syncKeyboardAppearance()
        updateReturnButton()
    }

    deinit {
        MainActor.assumeIsolated {
            CFNotificationCenterRemoveObserver(CFNotificationCenterGetDarwinNotifyCenter(), Unmanaged.passUnretained(self).toOpaque(),
                                               CFNotificationName(setupNotification), nil)
            networkMonitor.cancel()
            turns.forEach { $0.complete() }
            discardStandby()
            setupTask?.cancel()
            stopRepeatingDelete()
            capture.tearDown()
        }
    }

    // MARK: - Dictation

    @objc private func beginDictationTouch() {
        guard !showsEnglish, recording == nil, !isDictationTouchDown else { return }
        clearHandwriting(reason: "dictation-touch")
        touchStartedAt = ProcessInfo.processInfo.systemUptime
        isDictationTouchDown = true
        pressFeedback.prepare()
    }

    @objc private func endDictationTouch() {
        isDictationTouchDown = false
    }

    @objc private func holdToDictate(_ gesture: UILongPressGestureRecognizer) {
        guard !showsEnglish else { return }
        switch gesture.state {
        case .began:
            isDictationTouchDown = false
            isDictationHoldActive = true
            clearFailure()
            stopRepeatingDelete()
            holdOrigin = gesture.location(in: view)
            trace("hold began ready=\(capture.isReady) capturing=\(capture.isCapturing) pending=\(turns.count)")
            guard recording == nil, !capture.isCapturing else { return }
            startDictation()
        case .changed:
            guard recording != nil else { return }
            // Sideways movement and small shifts are normal while holding.
            let distance = holdOrigin.y - gesture.location(in: view).y
            if distance >= 64 {
                cancelDictation(reason: .swipeCancelled)
                releaseFeedback.impactOccurred()
            }
        case .ended:
            finishHoldFeedback()
            guard capture.isCapturing else { return }
            stopDictation()
            releaseFeedback.impactOccurred()
            pressFeedback.prepare()
        case .cancelled, .failed:
            finishHoldFeedback()
            endDictationTouch()
            cancelDictation(reason: .gestureCancelled)
        default:
            break
        }
    }

    private func cancelDictation(reason: EndReason) {
        guard let turn = recording else { return }
        pendingSendDocument = nil
        // Only the first turn can have inserted a partial result. Never delete
        // text after the user moved the cursor or switched to another document.
        if turns.first === turn {
            guard currentContext == expectedContext else {
                finishRecognition(reason: currentContext.document == expectedContext?.document ? .inputChanged : .documentChanged)
                return
            }
            replacePartial(with: "")
        }
        turn.text = ""
        finish(turn, reason: reason)
        prepareStandby()
        UIAccessibility.post(notification: .announcement, argument: "已取消")
    }

    private var standbyState = "none"
    private var standbySince = ProcessInfo.processInfo.systemUptime
    private var standby: PreparedConnection?
    private var idleTimeout: Task<Void, Never>?

    private func discardStandby() {
        idleTimeout?.cancel()
        standby?.close()
        standby = nil
    }

    private func networkChanged(to type: String) {
        networkType = type
        guard type == "unavailable" else { return }
        discardStandby()
        guard !turns.isEmpty else { return }
        finishRecognition(reason: .connectionError)
        showFailure("网络中断，请重试")
    }

    private func prepareStandby() {
        guard !showsEnglish, networkType != "unavailable" else { return }
        let provider = APIKeyStore.read("Calci.Provider") ?? "OpenAI"
        guard provider == "OpenAI", standby == nil, hasFullAccess, AVAudioApplication.shared.recordPermission == .granted,
              let key = APIKeyStore.read(), !key.isEmpty else { return }
        let candidate = PreparedConnection(key: key)
        standbyState = "connecting"
        standbySince = ProcessInfo.processInfo.systemUptime
        standby = candidate
        idleTimeout = Task { [weak self] in
            do {
                try await candidate.ready.value
                guard self?.standby === candidate else { return }
                self?.standbyState = "ready"
                trace("preconnected")
                try await Task.sleep(for: .seconds(25))
                guard self?.standby === candidate else { return }
                self?.standbyState = "expired"
            } catch {
                guard self?.standby === candidate else { return }
                self?.standbyState = "failed"
                trace("connection=\(candidate.id) standby failed code=\((error as NSError).code)")
            }
            guard self?.standby === candidate else { return }
            self?.discardStandby()
        }
    }

    private func startDictation() {
        pendingSendDocument = nil
        trace("permissions fullAccess=\(hasFullAccess) microphone=\(AVAudioApplication.shared.recordPermission.rawValue)")
        guard hasFullAccess else { showFailure("请开启键盘完全访问"); return }
        guard AVAudioApplication.shared.recordPermission == .granted else {
            showFailure("请开启麦克风权限")
            return
        }
        guard networkType != "unavailable" else {
            trace("hold rejected reason=offline")
            showFailure("无网络，联网后再试")
            return
        }
        guard capture.isReady else { showFailure("麦克风未就绪，请重试"); return }
        let provider = APIKeyStore.read("Calci.Provider") ?? "OpenAI"
        let doubao = provider == "Doubao"
        if doubao { discardStandby() }
        guard let key = APIKeyStore.read("Calci." + provider), !key.isEmpty else {
            showFailure("请先保存服务密钥")
            return
        }
        let preflight = standbyState
        let age = Int((ProcessInfo.processInfo.systemUptime - standbySince) * 1000)
        standbyState = "consumed"
        let connection = standby ?? PreparedConnection(key: key, doubao: doubao)
        standby = nil
        idleTimeout?.cancel()
        let (frames, continuation) = AsyncStream<Data>.makeStream(bufferingPolicy: .bufferingOldest(4096))
        let turn = Turn(continuation)
        if turns.isEmpty { expectedContext = currentContext }
        turn.connection = connection
        let touchLeadMs = touchStartedAt.map { Int((ProcessInfo.processInfo.systemUptime - $0) * 1000) }
        touchStartedAt = nil
        trace("turn=\(turn.id) connection=\(connection.id) hold accepted provider=\(provider) standby=\(preflight) msSinceStandbyStart=\(age) touchLeadMs=\(touchLeadMs.map(String.init) ?? "na") network=\(networkType)")
        recording = turn
        updateFeedback()
        turns.append(turn)
        let document = textDocumentProxy.documentIdentifier
        trace("turn=\(turn.id) capture requested sampleRate=\(doubao ? 16000 : 24000)")
        capture.start(rate: doubao ? 16000 : 24000)
        turn.task = Task { [weak self] in
            defer { turn.connection?.close() }
            var outcome: EndReason = .receiveEnded
            var sender: Task<Void, Error>?
            defer { sender?.cancel() }
            do {
                do {
                    try await connection.ready.value
                } catch {
                    try Task.checkCancellation()
                    let e = error as NSError
                    let retryable = [NSURLErrorSecureConnectionFailed, NSURLErrorTimedOut, NSURLErrorNetworkConnectionLost, NSURLErrorCannotConnectToHost]
                    guard e.domain == NSURLErrorDomain, retryable.contains(e.code) else { throw error }
                    connection.close()
                    try await Task.sleep(for: .milliseconds(200))
                    let retry = PreparedConnection(key: key, doubao: doubao)
                    turn.connection = retry
                    trace("turn=\(turn.id) retry connection=\(retry.id)")
                    try await retry.ready.value
                }
                guard let socket = turn.connection?.socket else { throw CancellationError() }
                try Task.checkCancellation()
                trace("turn=\(turn.id) sender ready")
                sender = Task { try await Self.sendAudio(frames, over: socket, turnID: String(turn.id), doubao: doubao) }
                receive: while !Task.isCancelled {
                    let message = try await socket.receive()
                    let event: TranscriptionEvent
                    if doubao {
                        guard case let .data(frame) = message else { throw URLError(.cannotParseResponse) }
                        event = try DoubaoWire.decode(frame)
                    } else {
                        guard case let .string(payload) = message else { continue }
                        event = try JSONDecoder().decode(TranscriptionEvent.self, from: Data(payload.utf8))
                    }
                    guard let self, !Task.isCancelled, !turn.done else { break }
                    guard self.textDocumentProxy.documentIdentifier == document else { self.finishRecognition(reason: .documentChanged); break }
                    guard self.currentContext == self.expectedContext else {
                        trace("input position changed")
                        self.finishRecognition(reason: .inputChanged)
                        break
                    }
                    switch event.type {
                    case "snapshot":
                        if let text = event.transcript {
                            if turn.text.isEmpty && !text.isEmpty { trace("turn=\(turn.id) first delta") }
                            turn.text = text
                            self.flushTurns()
                        }
                    case "conversation.item.input_audio_transcription.delta":
                        if let delta = event.delta, !delta.isEmpty {
                            if turn.text.isEmpty { trace("turn=\(turn.id) first delta") }
                            turn.text += delta
                            if self.turns.first === turn {
                                self.replacePartial(with: turn.text, for: turn, appending: delta)
                            }
                        }
                    case "conversation.item.input_audio_transcription.completed":
                        outcome = .finalized
                        trace("turn=\(turn.id) final received")
                        if let final = event.transcript { turn.text = final; self.flushTurns() }
                        break receive
                    case "error", "conversation.item.input_audio_transcription.failed":
                        self.showFailure("转写失败")
                        outcome = .serviceError
                        trace("turn=\(turn.id) service error provider=\(provider) code=\(event.error?.code ?? "unknown")")
                        break receive
                    default: continue
                    }
                }
            } catch {
                if !Task.isCancelled {
                    let failure = error as NSError
                    outcome = failure.domain == "DoubaoASR" ? .serviceError : .connectionError
                    let message: String
                    if failure.domain == NSURLErrorDomain && failure.code == NSURLErrorNotConnectedToInternet {
                        message = turn.capturedBytes == 0 ? "无网络，联网后再试" : "网络中断，请重试"
                    } else if failure.domain == NSURLErrorDomain && failure.code == NSURLErrorNetworkConnectionLost {
                        message = "网络中断，请重试"
                    } else {
                        message = outcome == .serviceError ? "转写失败，请重试" : "服务连接失败，请重试"
                    }
                    self?.showFailure(message)
                    trace("turn=\(turn.id) connection error domain=\(failure.domain) code=\(failure.code) description=\(failure.localizedDescription)")
                }
            }
            if !Task.isCancelled { self?.finish(turn, reason: outcome) }
        }
    }

    nonisolated private static func sendAudio(_ frames: AsyncStream<Data>, over socket: URLSessionWebSocketTask, turnID: String, doubao: Bool) async throws {
        do {
            var sentFirst = false
            var buffered = Data()
            for await frame in frames {
                try Task.checkCancellation()
                let payloadBytes: Int
                if doubao {
                    buffered.append(frame)
                    guard buffered.count >= 6400 else { continue }
                    payloadBytes = buffered.count
                    try await socket.send(.data(DoubaoWire.frame(0x20, buffered)))
                    buffered.removeAll(keepingCapacity: true)
                } else {
                    payloadBytes = frame.count
                    try await socket.send(.string(#"{"type":"input_audio_buffer.append","audio":""# + frame.base64EncodedString() + #""}"#))
                }
                if !sentFirst {
                    sentFirst = true
                    await MainActor.run { trace("turn=\(turnID) first audio sent payloadBytes=\(payloadBytes)") }
                }
            }
            try Task.checkCancellation()
            if doubao {
                try await socket.send(.data(DoubaoWire.frame(0x22, buffered)))
                if !sentFirst, !buffered.isEmpty {
                    let size = buffered.count
                    await MainActor.run { trace("turn=\(turnID) first audio sent payloadBytes=\(size) finalPacket=true") }
                }
            } else {
                try await socket.send(.string(#"{"type":"input_audio_buffer.commit"}"#))
            }
            await MainActor.run { trace("turn=\(turnID) commit sent") }
        } catch {
            socket.cancel(with: .goingAway, reason: nil)
            throw error
        }
    }

    private func stopDictation() {
        guard let turn = recording else { return }
        turn.released = true
        trace("turn=\(turn.id) hold released capturedBytes=\(turn.capturedBytes)")
        recording = nil
        capture.stop()
        guard turn.capturedBytes >= (turn.connection?.doubao == true ? 3200 : 4800) else {
            trace("capture shorter than 100ms")
            finish(turn, reason: .releasedTooShort)
            return
        }
        turn.audio.finish()
        updateFeedback()
        prepareStandby()
        turn.timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(20))
            guard !Task.isCancelled else { return }
            self?.showFailure("转写超时")
            self?.finish(turn, reason: .timedOut)
        }
    }

    private func replacePartial(with text: String, for turn: Turn? = nil, appending delta: String? = nil) {
        guard delta != nil || text != insertedPartial else { return }
        let edit = transcriptEdit(from: insertedPartial, to: text, appending: delta)
        for _ in 0..<edit.deletions { textDocumentProxy.deleteBackward() }
        if !edit.suffix.isEmpty {
            textDocumentProxy.insertText(String(edit.suffix))
            if let turn, !turn.firstTextLogged {
                turn.firstTextLogged = true
                trace("turn=\(turn.id) first text inserted")
            }
        }
        expectedContext = currentContext
        insertedPartial = text
    }

    private func logEnd(_ turn: Turn, reason: EndReason) {
        let provider = turn.connection?.doubao == true ? "Doubao" : "OpenAI"
        trace("turn=\(turn.id) ended reason=\(reason.rawValue) provider=\(provider) network=\(networkType) released=\(turn.released) capturedBytes=\(turn.capturedBytes)")
    }

    private func finish(_ turn: Turn, reason: EndReason) {
        guard !turn.done else { return }
        logEnd(turn, reason: reason)
        if reason != .finalized { pendingSendDocument = nil }
        turn.complete()
        if recording === turn {
            recording = nil
            capture.stop()
        }
        flushTurns()
        if turns.isEmpty, let document = pendingSendDocument {
            pendingSendDocument = nil
            if document == textDocumentProxy.documentIdentifier,
               textDocumentProxy.returnKeyType == .send, textDocumentProxy.hasText {
                textDocumentProxy.insertText("\n")
            }
        }
        updateFeedback()
    }

    private func flushTurns() {
        guard currentContext == expectedContext else {
            finishRecognition(reason: currentContext.document == expectedContext?.document ? .inputChanged : .documentChanged)
            return
        }
        while let first = turns.first {
            replacePartial(with: first.text, for: first)
            guard first.done else { return }
            turns.removeFirst()
            insertedPartial = ""
        }
    }

    private func finishRecognition(reason: EndReason) {
        pendingSendDocument = nil
        recording = nil
        for turn in turns {
            if !turn.done { logEnd(turn, reason: reason) }
            turn.complete()
        }
        turns.removeAll()
        capture.stop()
        insertedPartial = ""
        updateFeedback()
    }

    // MARK: - UI

    private func playKeyFeedback() {
        guard view.window != nil else { return }
        UIDevice.current.playInputClick()
        keyTapFeedback.selectionChanged()
        keyTapFeedback.prepare()
    }

    @objc private func switchPanel() {
        stopRepeatingDelete()
        englishPanel.endInteraction()
        deletingFromHold = false
        isDictationTouchDown = false
        isDictationHoldActive = false
        clearFailure()
        touchStartedAt = nil
        clearHandwriting(reason: "panel-switched")
        showsEnglish.toggle()
        if showsEnglish {
            pendingSendDocument = nil
            stopDictation()
            discardStandby()
            standbyState = "english-panel"
            englishPanel.reset()
        } else {
            prepareStandby()
        }
        dictationPanel.isHidden = showsEnglish
        englishPanel.isHidden = !showsEnglish
        updatePanelHeight()
        render()
        UIAccessibility.post(notification: .layoutChanged, argument: showsEnglish ? englishPanel.panelButton : modeButton)
    }

    private func updatePanelHeight() {
        let englishHeight = traitCollection.verticalSizeClass == .compact ? Panel.compactEnglishHeight : Panel.englishHeight
        panelHeight.constant = showsEnglish ? englishHeight : Panel.height
    }

    private func prepareForManualEdit() {
        if showsEnglish, !turns.isEmpty {
            finishRecognition(reason: .manualEdit)
        }
    }

    private func beginCursorDrag() -> Bool {
        guard showsEnglish else { return false }
        stopRepeatingDelete()
        prepareForManualEdit()
        cursorDocument = textDocumentProxy.documentIdentifier
        keyTapFeedback.selectionChanged()
        keyTapFeedback.prepare()
        return true
    }

    private func moveCursor(by offset: Int) {
        let proxy = textDocumentProxy
        guard showsEnglish, cursorDocument == proxy.documentIdentifier else {
            englishPanel.endInteraction()
            return
        }
        proxy.adjustTextPosition(byCharacterOffset: offset)
    }

    private var activeDeleteButton: UIButton {
        showsEnglish ? englishPanel.currentDeleteButton : deleteButton
    }

    @objc private func beginDeleteTouch(_ sender: UIButton) {
        guard sender === activeDeleteButton else { return }
        stopRepeatingDelete()
        deletingFromHold = false
    }

    @objc private func pressDelete(_ sender: UIButton) {
        guard sender === activeDeleteButton, !deletingFromHold else { return }
        prepareForManualEdit()
        guard !capture.isCapturing, turns.isEmpty else { return }
        stopRepeatingDelete()
        textDocumentProxy.deleteBackward()
    }

    @objc private func holdDelete(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.view === activeDeleteButton else { return }
        switch gesture.state {
        case .began:
            prepareForManualEdit()
            guard !capture.isCapturing, turns.isEmpty else { return }
            stopRepeatingDelete()
            deletingFromHold = true
            let document = textDocumentProxy.documentIdentifier
            clearTextTask = Task { @MainActor [weak self] in
                let started = ProcessInfo.processInfo.systemUptime
                var clearing = false
                var emptyPasses = 0
                // Bound the operation even when a host does not expose its text.
                for _ in 0..<3000 {
                    guard let self, !Task.isCancelled,
                          self.textDocumentProxy.documentIdentifier == document,
                          !self.capture.isCapturing, self.turns.isEmpty else { return }
                    let proxy = self.textDocumentProxy
                    if !clearing && ProcessInfo.processInfo.systemUptime - started >= 0.8 {
                        clearing = true
                        self.setDeleteHint("正在清空")
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    }
                    if clearing, let suffix = proxy.documentContextAfterInput, !suffix.isEmpty {
                        // Context may contain only one paragraph. Re-read after
                        // each move so text beyond that paragraph is included.
                        proxy.adjustTextPosition(byCharacterOffset: suffix.utf16.count)
                        try? await Task.sleep(for: .milliseconds(40))
                        continue
                    }
                    let empty = !proxy.hasText && (proxy.documentContextBeforeInput ?? "").isEmpty
                    emptyPasses = empty ? emptyPasses + 1 : 0
                    if emptyPasses >= 12 { break }
                    // Do not stop on a single empty context: hosts can briefly
                    // expose no text at a paragraph boundary or during refresh.
                    let batch = clearing ? min(24, max(1, proxy.documentContextBeforeInput?.count ?? 0)) : 1
                    for _ in 0..<batch { proxy.deleteBackward() }
                    try? await Task.sleep(for: .milliseconds(clearing ? 40 : 80))
                }
                self?.setDeleteHint(nil)
            }
            setDeleteHint("继续按住清空")
        case .ended, .cancelled, .failed:
            stopRepeatingDelete()
            // Keep suppressing touchUpInside for this release. The next
            // touchDown resets the flag before a new tap or hold.
        default: break
        }
    }

    private func stopRepeatingDelete() {
        clearTextTask?.cancel()
        clearTextTask = nil
        setDeleteHint(nil)
    }

    private func setDeleteHint(_ text: String?) {
        deleteHint = text
        updateHint()
    }

    private func updateHint() {
        let text = deleteHint ?? failureMessage
        gestureHint.text = text
        gestureHint.isHidden = text == nil
        meter.isHidden = text != nil
        gestureHint.backgroundColor = showsEnglish ? .systemBackground : .clear
    }

    @objc private func pressReturn(_ sender: UIButton) {
        guard sender === (showsEnglish ? englishPanel.returnButton : returnButton), recording == nil else { return }
        if !turns.isEmpty, textDocumentProxy.returnKeyType == .send {
            pendingSendDocument = textDocumentProxy.documentIdentifier
            return
        }
        prepareForManualEdit()
        if turns.isEmpty { textDocumentProxy.insertText("\n") }
    }

    private func updateReturnButton() {
        let title: String
        switch textDocumentProxy.returnKeyType {
        case .send: title = "发送"
        case .search, .google, .yahoo: title = "搜索"
        case .go: title = "前往"
        case .done: title = "完成"
        case .next: title = "下一项"
        case .join: title = "加入"
        case .continue: title = "继续"
        case .route: title = "路线"
        case .emergencyCall: title = "紧急呼叫"
        default: title = "换行"
        }
        let isSubmission = title != "换行"
        let hasInput = textDocumentProxy.enablesReturnKeyAutomatically != true || textDocumentProxy.hasText
        let canQueueSend = recording == nil && !turns.isEmpty && textDocumentProxy.returnKeyType == .send
        let enabled = hasInput || canQueueSend
        let ink: UIColor = isSubmission ? .white : .label
        for button in [returnButton, englishPanel.returnButton] {
            button.setTitle(isSubmission ? title : nil, for: .normal)
            button.setImage(isSubmission ? nil : UIImage(systemName: "return"), for: .normal)
            button.accessibilityLabel = title
            button.tintColor = ink
            button.setTitleColor(ink, for: .normal)
            button.isEnabled = enabled
            button.alpha = enabled ? 1 : 0.5
        }
        returnButton.backgroundColor = isSubmission ? Panel.sendColor : KeyboardColors.action
        englishPanel.returnButton.setTitleColor(ink, for: .highlighted)
        englishPanel.returnButton.setFace(isSubmission ? KeyboardColors.submit : KeyboardColors.action,
                                         pressed: isSubmission ? KeyboardColors.pressedSubmit : KeyboardColors.pressedAction)
    }

    private func configureView() {
        gestureHint.font = .preferredFont(forTextStyle: .caption1)
        gestureHint.textAlignment = .center
        gestureHint.textColor = .secondaryLabel
        gestureHint.isUserInteractionEnabled = false
        gestureHint.layer.cornerRadius = 6
        gestureHint.clipsToBounds = true
        gestureHint.isHidden = true
        wave.frame = CGRect(origin: .zero, size: Panel.meterSize)
        wave.fillColor = nil
        wave.lineWidth = 2
        wave.lineCap = .round
        meter.isUserInteractionEnabled = false
        meter.accessibilityElementsHidden = true
        meter.clipsToBounds = true
        meter.layer.addSublayer(wave)
        waveFade.colors = [UIColor.clear.cgColor, UIColor.black.cgColor,
                           UIColor.black.cgColor, UIColor.clear.cgColor]
        waveFade.locations = [0, 0.15, 0.85, 1]
        waveFade.startPoint = CGPoint(x: 0, y: 0.5)
        waveFade.endPoint = CGPoint(x: 1, y: 0.5)
        meter.layer.mask = waveFade
        refreshTheme()
        spinner.isUserInteractionEnabled = false
        spinner.translatesAutoresizingMaskIntoConstraints = false
        dictateButton.addSubview(spinner)
        NSLayoutConstraint.activate([spinner.centerXAnchor.constraint(equalTo: dictateButton.centerXAnchor),
                                     spinner.centerYAnchor.constraint(equalTo: dictateButton.centerYAnchor)])
        updateFeedback()
        dictateButton.layer.cornerRadius = Panel.voiceDiameter / 2
        dictateButton.layer.shadowColor = UIColor.black.cgColor
        dictateButton.layer.shadowOpacity = 0.14
        dictateButton.layer.shadowRadius = 4
        dictateButton.layer.shadowOffset = CGSize(width: 0, height: 2)
        dictateButton.accessibilityLabel = "按住说话"
        dictateButton.addTarget(self, action: #selector(beginDictationTouch), for: .touchDown)
        dictateButton.addTarget(self, action: #selector(endDictationTouch), for: [.touchUpInside, .touchUpOutside, .touchCancel])
        pressFeedback.prepare()
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(holdToDictate(_:)))
        hold.minimumPressDuration = 0.12
        hold.allowableMovement = .greatestFiniteMagnitude
        dictateButton.addGestureRecognizer(hold)

        returnButton.layer.cornerRadius = Panel.keyCornerRadius
        deleteButton.layer.cornerRadius = Panel.keyCornerRadius
        deleteButton.backgroundColor = KeyboardColors.action
        returnButton.contentEdgeInsets = UIEdgeInsets(top: 0, left: 12, bottom: 0, right: 12)
        returnButton.titleLabel?.font = .preferredFont(forTextStyle: .subheadline)
        for button in [returnButton, englishPanel.returnButton] {
            button.addTarget(self, action: #selector(pressReturn(_:)), for: .touchUpInside)
        }
        for button in [deleteButton, englishPanel.deleteButton, englishPanel.emojiPicker.deleteButton] {
            button.setImage(UIImage(systemName: "delete.left"), for: .normal)
            button.accessibilityLabel = "删除"
            button.accessibilityHint = "轻点删除一个字，按住连续删除，继续按住清空输入框"
            if button === deleteButton { button.tintColor = .label }
            button.addTarget(self, action: #selector(beginDeleteTouch(_:)), for: .touchDown)
            button.addTarget(self, action: #selector(pressDelete(_:)), for: .touchUpInside)
            let deleteHold = UILongPressGestureRecognizer(target: self, action: #selector(holdDelete(_:)))
            deleteHold.minimumPressDuration = 0.4
            button.addGestureRecognizer(deleteHold)
        }
        for button in [nextKeyboardButton, englishPanel.globeButton] {
            button.accessibilityLabel = "切换键盘"
            button.setImage(UIImage(systemName: "globe"), for: .normal)
            if button === nextKeyboardButton { button.tintColor = .label }
            button.addTarget(self, action: #selector(handleInputModeList(from:with:)), for: .allTouchEvents)
        }
        modeButton.setTitle("ABC", for: .normal)
        modeButton.setTitleColor(.label, for: .normal)
        modeButton.titleLabel?.font = .systemFont(ofSize: 14, weight: .medium)
        modeButton.backgroundColor = KeyboardColors.action
        modeButton.layer.cornerRadius = Panel.keyCornerRadius
        modeButton.accessibilityLabel = "切到英文输入"
        for button in [modeButton, deleteButton, returnButton] {
            button.addAction(UIAction { [weak self] _ in self?.playKeyFeedback() }, for: .touchDown)
        }
        modeButton.addTarget(self, action: #selector(switchPanel), for: .touchUpInside)
        englishPanel.panelButton.addTarget(self, action: #selector(switchPanel), for: .touchUpInside)
        englishPanel.onKeyDown = { [weak self] in self?.playKeyFeedback() }
        englishPanel.onCursorStart = { [weak self] in self?.beginCursorDrag() ?? false }
        englishPanel.onCursorStep = { [weak self] offset in self?.moveCursor(by: offset) }
        englishPanel.onCursorEnd = { [weak self] in self?.cursorDocument = nil }
        englishPanel.insertText = { [weak self] text in
            guard let self, self.showsEnglish else { return }
            self.stopRepeatingDelete()
            self.prepareForManualEdit()
            self.textDocumentProxy.insertText(text)
            self.updateReturnButton()
        }

        setupHandwriting()
        englishPanel.isHidden = true
        for subview in [dictationPanel, englishPanel, gestureHint] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(subview)
        }
        for subview in [dictateButton, meter, nextKeyboardButton, returnButton, deleteButton, modeButton] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            dictationPanel.addSubview(subview)
        }
        let safeArea = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            panelHeight,
            dictationPanel.topAnchor.constraint(equalTo: view.topAnchor),
            dictationPanel.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            dictationPanel.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            dictationPanel.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            englishPanel.topAnchor.constraint(equalTo: view.topAnchor),
            englishPanel.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            englishPanel.leadingAnchor.constraint(equalTo: safeArea.leadingAnchor),
            englishPanel.trailingAnchor.constraint(equalTo: safeArea.trailingAnchor),
            gestureHint.centerXAnchor.constraint(equalTo: meter.centerXAnchor),
            gestureHint.centerYAnchor.constraint(equalTo: meter.centerYAnchor),
            gestureHint.widthAnchor.constraint(equalToConstant: 160),
            gestureHint.heightAnchor.constraint(equalToConstant: 24),
            meter.centerXAnchor.constraint(equalTo: dictateButton.centerXAnchor),
            meter.topAnchor.constraint(equalTo: view.topAnchor, constant: 14),
            meter.widthAnchor.constraint(equalToConstant: Panel.meterSize.width),
            meter.heightAnchor.constraint(equalToConstant: Panel.meterSize.height),

            dictateButton.topAnchor.constraint(equalTo: meter.bottomAnchor, constant: 12),
            dictateButton.centerXAnchor.constraint(equalTo: safeArea.centerXAnchor),
            dictateButton.widthAnchor.constraint(equalToConstant: Panel.voiceDiameter),
            dictateButton.heightAnchor.constraint(equalTo: dictateButton.widthAnchor),

            returnButton.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -12),
            returnButton.widthAnchor.constraint(greaterThanOrEqualToConstant: Panel.actionWidth),
            returnButton.heightAnchor.constraint(equalToConstant: Panel.actionHeight),

            deleteButton.heightAnchor.constraint(equalToConstant: Panel.actionHeight),

            nextKeyboardButton.widthAnchor.constraint(equalToConstant: 44),
            nextKeyboardButton.heightAnchor.constraint(equalToConstant: Panel.actionHeight),
            modeButton.widthAnchor.constraint(equalToConstant: 44),
            modeButton.heightAnchor.constraint(equalToConstant: Panel.actionHeight),
            modeButton.bottomAnchor.constraint(equalTo: returnButton.topAnchor, constant: -4),
        ])
        dictationPanel.addSubview(handwritingChoices)
        dictationPanel.addSubview(handwriting)
        NSLayoutConstraint.activate([
            handwriting.topAnchor.constraint(equalTo: view.topAnchor),
            handwriting.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            handwriting.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            handwriting.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            handwritingChoices.centerXAnchor.constraint(equalTo: dictateButton.centerXAnchor),
            handwritingChoices.topAnchor.constraint(equalTo: view.topAnchor, constant: 5),
            handwritingChoices.widthAnchor.constraint(equalToConstant: 200),
            handwritingChoices.heightAnchor.constraint(equalToConstant: 44),
        ])
        applyKeyboardHand()
    }

    private func setupHandwriting() {
        handwriting.translatesAutoresizingMaskIntoConstraints = false
        handwriting.backgroundColor = .clear
        handwriting.isOpaque = false
        handwriting.clipsToBounds = true
        handwriting.isAccessibilityElement = false
        handwritingChoices.translatesAutoresizingMaskIntoConstraints = false
        handwritingChoices.distribution = .fillEqually
        handwritingChoices.backgroundColor = .secondarySystemBackground
        handwritingChoices.layer.cornerRadius = 8
        handwritingChoices.clipsToBounds = true
        handwritingChoices.isHidden = true
        handwriting.acceptsStart = { [weak self] point in
            guard let self else { return false }
            return self.handwritingRejection(at: point) == nil
        }
        handwriting.candidateAt = { [weak self] point in
            guard let self, !self.handwritingChoices.isHidden else { return nil }
            let local = self.handwritingChoices.convert(point, from: self.handwriting)
            return self.handwritingChoices.hitTest(local, with: nil) as? UIButton
        }
        handwriting.onBegin = { [weak self] _ in
            guard let self else { return }
            self.handwritingTask?.cancel()
            self.handwritingChoices.isHidden = true
            if self.handwritingContext == nil { self.handwritingContext = self.currentContext }
            trace("handwriting stroke began touch=\(self.handwritingTouchNumber) stroke=\(self.handwriting.strokes.count + 1)")
        }
        handwriting.onFirstMovement = { [weak self] in
            guard let self else { return }
            trace("handwriting stroke moved touch=\(self.handwritingTouchNumber)")
        }
        handwriting.onEnd = { [weak self] in
            guard let self else { return }
            let points = self.handwriting.strokes.last?.count ?? 0
            trace("handwriting stroke ended touch=\(self.handwritingTouchNumber) points=\(points)")
            self.scheduleHandwritingRecognition(touch: self.handwritingTouchNumber)
        }
        handwriting.onCancel = { [weak self] in
            guard let self else { return }
            trace("handwriting stroke cancelled touch=\(self.handwritingTouchNumber)")
            self.clearHandwriting(reason: "stroke-cancelled")
        }

        let observer = UITapGestureRecognizer(target: nil, action: nil)
        handwritingTouchObserver.onTouch = { [weak self] touch in self?.logHandwritingTouch(touch) }
        observer.delegate = handwritingTouchObserver
        observer.delaysTouchesBegan = false
        observer.delaysTouchesEnded = false
        observer.cancelsTouchesInView = false
        dictationPanel.addGestureRecognizer(observer)
    }

    private func logHandwritingTouch(_ touch: UITouch) {
        handwritingTouchNumber += 1
        let point = touch.location(in: handwriting)
        let target = touch.view.map { String(describing: type(of: $0)) } ?? "none"
        let route = handwritingRejection(at: point) ?? "handwriting"
        let side = writingOnLeft(at: point) ? "left" : "right"
        let x = Int(point.x.rounded())
        let y = Int(point.y.rounded())
        trace("handwriting touch down touch=\(handwritingTouchNumber) layout=\(keyboardHand?.rawValue ?? "unknown") side=\(side) x=\(x) y=\(y) target=\(target) route=\(route)")
    }

    private func writingOnLeft(at point: CGPoint) -> Bool {
        point.x < handwriting.convert(dictateButton.center, from: view).x
    }

    private func handwritingRejection(at point: CGPoint) -> String? {
        guard handwriting.bounds.contains(point) else { return "outside-panel" }
        let reserved = [("record-key", dictateButton as UIView), ("delete-key", deleteButton as UIView),
                        ("return-key", returnButton as UIView), ("switch-key", nextKeyboardButton as UIView),
                        ("mode-key", modeButton as UIView)]
        for (name, control) in reserved where !control.isHidden {
            let localPoint = control.convert(point, from: handwriting)
            if control.point(inside: localPoint, with: nil) { return name }
        }
        guard !isDictationTouchDown, recording == nil, turns.isEmpty else { return "dictation-busy" }
        return nil
    }

    private func scheduleHandwritingRecognition(touch: Int) {
        handwritingTask?.cancel()
        handwritingTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard let self, !Task.isCancelled else { return }
            let strokes = self.handwriting.strokes
            trace("handwriting recognition started touch=\(touch) strokes=\(strokes.count)")
            let started = ProcessInfo.processInfo.systemUptime
            let result = await self.inkRecognizer.recognize(strokes) { trace("handwriting " + $0) }
            let elapsed = Int((ProcessInfo.processInfo.systemUptime - started) * 1000)
            guard !Task.isCancelled, self.handwritingContext == self.currentContext else {
                trace("handwriting recognition discarded touch=\(touch) reason=\(Task.isCancelled ? "cancelled" : "input-changed") elapsedMs=\(elapsed)")
                return
            }
            trace("handwriting recognized touch=\(touch) status=\(result.status) candidates=\(result.candidates.count) elapsedMs=\(elapsed)")
            self.showHandwritingChoices(result.candidates, message: result.message)
        }
    }

    private func showHandwritingChoices(_ candidates: [String], message: String) {
        handwritingChoices.arrangedSubviews.forEach { $0.removeFromSuperview() }
        if candidates.isEmpty {
            let label = UILabel()
            label.text = message
            label.font = .preferredFont(forTextStyle: .caption1)
            label.textColor = .secondaryLabel
            label.textAlignment = .center
            handwritingChoices.addArrangedSubview(label)
        }
        for candidate in candidates {
            let button = UIButton(type: .system)
            button.setTitle(candidate, for: .normal)
            button.tintColor = .label
            button.titleLabel?.font = .preferredFont(forTextStyle: .title3)
            button.titleLabel?.adjustsFontSizeToFitWidth = true
            button.titleLabel?.minimumScaleFactor = 0.55
            button.accessibilityLabel = candidate
            button.addAction(UIAction { [weak self] _ in
                guard let self, self.recording == nil, self.turns.isEmpty,
                      self.handwritingContext == self.currentContext else {
                    self?.clearHandwriting(reason: "candidate-context-changed")
                    return
                }
                self.playKeyFeedback()
                self.clearHandwriting()
                self.textDocumentProxy.insertText(candidate)
                trace("handwriting candidate inserted")
            }, for: .touchUpInside)
            handwritingChoices.addArrangedSubview(button)
        }
        let clear = UIButton(type: .system)
        clear.setImage(UIImage(systemName: "xmark"), for: .normal)
        clear.tintColor = .secondaryLabel
        clear.accessibilityLabel = "清除手写笔迹"
        clear.addAction(UIAction { [weak self] _ in
            self?.playKeyFeedback()
            self?.clearHandwriting(reason: "clear-key")
        }, for: .touchUpInside)
        handwritingChoices.addArrangedSubview(clear)
        handwritingChoices.isHidden = false
    }

    private func clearHandwriting(reason: String? = nil) {
        if let reason, handwritingContext != nil { trace("handwriting cleared reason=\(reason)") }
        handwritingTask?.cancel()
        handwritingTask = nil
        handwriting.clear()
        handwritingContext = nil
        handwritingChoices.isHidden = true
    }

    private func applyKeyboardHand() {
        let hand = KeyboardHand.read()
        guard hand != keyboardHand else { return }
        clearHandwriting(reason: "layout-changed")
        keyboardHand = hand
        let safeArea = view.safeAreaLayoutGuide
        NSLayoutConstraint.deactivate(handConstraints)
        switch hand {
        case .left:
            handConstraints = [
                deleteButton.widthAnchor.constraint(equalToConstant: Panel.deleteWidth),
                deleteButton.topAnchor.constraint(equalTo: meter.topAnchor),
                nextKeyboardButton.centerYAnchor.constraint(equalTo: returnButton.centerYAnchor),
                deleteButton.leftAnchor.constraint(equalTo: returnButton.leftAnchor),
                modeButton.leftAnchor.constraint(equalTo: returnButton.leftAnchor),
                returnButton.leftAnchor.constraint(equalTo: safeArea.leftAnchor, constant: Panel.sideInset),
                returnButton.rightAnchor.constraint(lessThanOrEqualTo: dictateButton.leftAnchor, constant: -8),
                nextKeyboardButton.rightAnchor.constraint(equalTo: safeArea.rightAnchor, constant: -Panel.sideInset),
            ]
        case .right:
            handConstraints = [
                deleteButton.widthAnchor.constraint(equalToConstant: Panel.deleteWidth),
                deleteButton.topAnchor.constraint(equalTo: meter.topAnchor),
                nextKeyboardButton.centerYAnchor.constraint(equalTo: returnButton.centerYAnchor),
                deleteButton.rightAnchor.constraint(equalTo: returnButton.rightAnchor),
                modeButton.rightAnchor.constraint(equalTo: returnButton.rightAnchor),
                returnButton.rightAnchor.constraint(equalTo: safeArea.rightAnchor, constant: -Panel.sideInset),
                returnButton.leftAnchor.constraint(greaterThanOrEqualTo: dictateButton.rightAnchor, constant: 8),
                nextKeyboardButton.leftAnchor.constraint(equalTo: safeArea.leftAnchor, constant: Panel.sideInset),
            ]
        case .bottom:
            handConstraints = [
                deleteButton.widthAnchor.constraint(equalTo: returnButton.widthAnchor, multiplier: 0.618),
                deleteButton.leftAnchor.constraint(equalTo: safeArea.leftAnchor, constant: Panel.sideInset),
                deleteButton.centerYAnchor.constraint(equalTo: returnButton.centerYAnchor),
                modeButton.leftAnchor.constraint(equalTo: deleteButton.leftAnchor),
                returnButton.rightAnchor.constraint(equalTo: safeArea.rightAnchor, constant: -Panel.sideInset),
                returnButton.leftAnchor.constraint(greaterThanOrEqualTo: dictateButton.rightAnchor, constant: 8),
                nextKeyboardButton.leftAnchor.constraint(equalTo: safeArea.leftAnchor, constant: Panel.sideInset),
                nextKeyboardButton.topAnchor.constraint(equalTo: meter.topAnchor),
            ]
        }
        NSLayoutConstraint.activate(handConstraints)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        waveFade.frame = meter.bounds
        let frame = handwriting.bounds
        let layout = "\(keyboardHand?.rawValue ?? "unknown") \(Int(frame.width))x\(Int(frame.height))"
        if !showsEnglish, !frame.isEmpty, layout != lastHandwritingLayout {
            lastHandwritingLayout = layout
            trace("handwriting canvas ready layout=\(layout)")
        }
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if isViewLoaded, traitCollection.verticalSizeClass != previousTraitCollection?.verticalSizeClass {
            updatePanelHeight()
        }
        if traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) {
            refreshTheme()
        }
    }

    private func syncKeyboardAppearance() {
        switch textDocumentProxy.keyboardAppearance {
        case .dark?: overrideUserInterfaceStyle = .dark
        case .light?: overrideUserInterfaceStyle = .light
        default: overrideUserInterfaceStyle = .unspecified
        }
    }

    private func refreshTheme() {
        nextKeyboardButton.tintColor = .label
        deleteButton.tintColor = .label
        handwriting.setNeedsDisplay()
        wave.strokeColor = UIColor.secondaryLabel.resolvedColor(with: traitCollection).cgColor
        updateFeedback()
        updatePanelAppearance()
    }

    private func updateMeter(_ bands: [UInt8]) {
        guard recording != nil, bands.count == 12 else { return }
        drawMeter(bands)
    }

    private func drawMeter(_ bands: [UInt8]) {
        let path = UIBezierPath()
        let spacing = Panel.meterSize.width / 24
        let centerY = Panel.meterSize.height / 2
        for i in 0..<24 {
            let band = i < 12 ? 11 - i : i - 12
            let level = min(1, CGFloat(bands[band]) / 255 * 1.5)
            let x = (CGFloat(i) + 0.5) * spacing
            let halfHeight = max(0.2, level * (centerY - 2))
            path.move(to: CGPoint(x: x, y: centerY - halfHeight))
            path.addLine(to: CGPoint(x: x, y: centerY + halfHeight))
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        wave.path = path.cgPath
        wave.isHidden = false
        CATransaction.commit()
    }

    private func showFailure(_ message: String) {
        pendingSendDocument = nil
        guard failureMessage != message else { return }
        let shouldVibrate = !isDictationHoldActive || failureMessage == nil
        failureClear?.cancel()
        failureMessage = message
        if shouldVibrate { failureFeedback.notificationOccurred(.error) }
        UIAccessibility.post(notification: .announcement, argument: message)
        updateFeedback()
        if !isDictationHoldActive { scheduleFailureClear(after: .seconds(2)) }
    }

    private func finishHoldFeedback() {
        isDictationHoldActive = false
        if failureMessage != nil { scheduleFailureClear(after: .seconds(1)) }
    }

    private func scheduleFailureClear(after delay: Duration) {
        failureClear?.cancel()
        failureClear = Task { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            self?.clearFailure()
        }
    }

    private func clearFailure() {
        failureClear?.cancel()
        failureClear = nil
        failureMessage = nil
        updateFeedback()
    }

    private func updateMeterVisibility() {
        wave.isHidden = (recording?.capturedBytes ?? 0) == 0
    }

    private func updateFeedback() {
        updateReturnButton()
        updateMeterVisibility()
        let waiting = recording == nil && turns.contains { !$0.done }
        dictateButton.backgroundColor = waiting ? .systemRed : Panel.voiceColor
        spinner.color = .white
        if waiting { spinner.startAnimating() } else { spinner.stopAnimating() }
        updateHint()
        if let recording {
            dictateButton.accessibilityValue = recording.capturedBytes > 0 ? "录音中，上滑取消" : "麦克风启动中"
        } else {
            dictateButton.accessibilityValue = waiting ? "正在转写" : failureMessage
        }
    }

    private func render() {
        updateReturnButton()
        nextKeyboardButton.isHidden = !needsInputModeSwitchKey
        englishPanel.globeButton.isHidden = !needsInputModeSwitchKey
        updatePanelAppearance()
    }

    private func updatePanelAppearance() {
        view.backgroundColor = Panel.background
        englishPanel.refreshAppearance(for: traitCollection)
    }
}

private final class ConnectionObserver: NSObject, URLSessionWebSocketDelegate, @unchecked Sendable {
    let id: String
    init(_ id: String) { self.id = id }
    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
        Task { @MainActor [id] in trace("connection=\(id) websocket opened") }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        func elapsed(_ start: Date?, _ end: Date?) -> String {
            guard let start, let end else { return "na" }
            return String(Int(end.timeIntervalSince(start) * 1000))
        }
        for metric in metrics.transactionMetrics {
            let dns = elapsed(metric.domainLookupStartDate, metric.domainLookupEndDate)
            let connect = elapsed(metric.connectStartDate, metric.connectEndDate)
            let tls = elapsed(metric.secureConnectionStartDate, metric.secureConnectionEndDate)
            let detail = "connection=\(id) network dnsMs=\(dns) connectIncludingTLSMs=\(connect) tlsMs=\(tls)"
            Task { @MainActor in trace(detail) }
        }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let e = error as NSError? else { return }
        let underlying = e.userInfo[NSUnderlyingErrorKey] as? NSError
        let detail = "connection=\(id) completed error=\(e.domain)/\(e.code) underlying=\(underlying?.domain ?? "-")/\(underlying?.code ?? 0)"
        Task { @MainActor in trace(detail) }
    }
}

private final class PreparedConnection {
    let id = UUID().uuidString
    let socket: URLSessionWebSocketTask
    let ready: Task<Void, Error>
    private let session: URLSession

    let doubao: Bool
    init(key: String, doubao: Bool = false) {
        self.doubao = doubao
        var request = URLRequest(url: URL(string: doubao ? "wss://openspeech.bytedance.com/api/v3/sauc/bigmodel_async" : "wss://api.openai.com/v1/realtime?intent=transcription")!, timeoutInterval: 15)
        if doubao {
            request.setValue(key, forHTTPHeaderField: "X-Api-Key")
            request.setValue("volc.seedasr.sauc.duration", forHTTPHeaderField: "X-Api-Resource-Id")
            request.setValue(id, forHTTPHeaderField: "X-Api-Request-Id")
        } else {
            request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        }
        session = URLSession(configuration: .ephemeral, delegate: ConnectionObserver(id), delegateQueue: nil)
        socket = session.webSocketTask(with: request)
        socket.resume()
        ready = Task { [socket, id] in
            await MainActor.run { trace("connection=\(id) setup started") }
            if doubao {
                let config = #"{"user":{"uid":"calci"},"audio":{"format":"pcm","codec":"raw","rate":16000,"bits":16,"channel":1},"request":{"model_name":"bigmodel","result_type":"full","enable_nonstream":true,"enable_punc":true,"enable_itn":true}}"#
                try await socket.send(.data(DoubaoWire.frame(0x10, Data(config.utf8))))
                return
            }
            let update = #"{"type":"session.update","session":{"type":"transcription","audio":{"input":{"format":{"type":"audio/pcm","rate":24000},"turn_detection":null,"transcription":{"model":"gpt-live-transcribe","delay":"minimal","languages":["zh-cn","en"],"prompt":"日常口述，主要使用中文，可能在同一句话中夹杂英文单词、短语或完整英文句子。"}}}}}"#
            try await socket.send(.string(update))
            await MainActor.run { trace("connection=\(id) configuration sent model=gpt-live-transcribe delay=minimal languages=zh-cn,en context=mixed-language-v1") }
            while !Task.isCancelled {
                let message = try await socket.receive()
                guard case let .string(payload) = message else { continue }
                let event = try JSONDecoder().decode(TranscriptionEvent.self, from: Data(payload.utf8))
                if event.type == "session.updated" {
                    await MainActor.run { trace("connection=\(id) session ready") }
                    return
                }
                if event.type == "error" {
                    throw NSError(domain: "OpenAI", code: 1, userInfo: [NSLocalizedDescriptionKey: event.error?.code ?? "session rejected"])
                }
            }
            throw CancellationError()
        }
    }

    func close() {
        ready.cancel()
        socket.cancel(with: .goingAway, reason: nil)
        session.invalidateAndCancel()
    }

    deinit { close() }
}

private enum ModelDownloadSession {
    static let installOnce: Void = {
        guard let factory = class_getClassMethod(URLSessionConfiguration.self, #selector(URLSessionConfiguration.background(withIdentifier:))),
              let replacement = class_getClassMethod(URLSessionConfiguration.self, #selector(URLSessionConfiguration.calciModelSession(identifier:))) else { return }
        method_exchangeImplementations(factory, replacement)
    }()

    static func install() { _ = installOnce }
}

extension URLSessionConfiguration {
    @objc(calci_modelSessionWithIdentifier:)
    fileprivate dynamic class func calciModelSession(identifier: String) -> URLSessionConfiguration {
        if let bundle = Bundle.main.bundleIdentifier,
           identifier.hasPrefix(bundle + ".com.google.mlkit.mdd."),
           identifier.contains(".com.google.mlkit.vision.digitalinkrecognition.") {
            DiagnosticLog.shared.append("handwriting model session foreground")
            return .ephemeral
        }
        return calciModelSession(identifier: identifier)
    }
}
