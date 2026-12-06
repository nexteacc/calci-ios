import UIKit
import WebKit

/// Captures microphone audio from inside a keyboard extension by running `getUserMedia`
/// in a hidden `WKWebView`. WebKit performs the capture in its own processes, which avoids
/// the keyboard-process audio restrictions that break `AVAudioEngine` / `AudioQueue`.
///
/// Emits mono Int16 PCM at the requested sample rate.
@MainActor
final class WebAudioCapture: NSObject {
    var onReady: (() -> Void)?
    var onStage: ((String, Int) -> Void)?
    var onAudio: ((Data, [UInt8]) -> Void)?
    var onEnded: ((String) -> Void)?

    private(set) var isReady = false
    private(set) var isCapturing = false
    private let webView: WKWebView
    private var heartbeat: Timer?
    private var captureID: String?

    override init() {
        let configuration = WKWebViewConfiguration()
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.websiteDataStore = .nonPersistent()
        webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 1, height: 1), configuration: configuration)
        super.init()
        configuration.userContentController.add(WeakMessageHandler(self), name: "capture")
        webView.uiDelegate = self
        webView.navigationDelegate = self
        webView.alpha = 0.01
        webView.isUserInteractionEnabled = false
        webView.accessibilityElementsHidden = true
    }

    /// The web view must live in the keyboard's view hierarchy for WebKit to capture.
    func attach(to view: UIView) {
        view.addSubview(webView)
        view.sendSubviewToBack(webView)
        // https base URL gives the page a secure context, which getUserMedia requires.
        webView.loadHTMLString(Self.page, baseURL: URL(string: "https://keyboard-dictation.invalid/"))
    }

    func start(rate: Int) {
        guard isReady, !isCapturing else { return }
        let id = UUID().uuidString
        captureID = id
        isCapturing = true
        heartbeat = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.webView.evaluateJavaScript("captureHeartbeat()") }
        }
        webView.evaluateJavaScript("startCapture(\(rate), '\(id)'); 0") { [weak self] _, error in
            if let error {
                Task { @MainActor in
                    guard let self, self.captureID == id else { return }
                    self.finish(reason: "start failed: \(error.localizedDescription)")
                }
            }
        }
    }

    func stop() {
        guard isCapturing else { return }
        webView.evaluateJavaScript("stopCapture(); 0")
        finish(reason: "stopped")
    }

    func tearDown() {
        stop()
        webView.stopLoading()
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "capture")
        webView.removeFromSuperview()
    }

    private func finish(reason: String) {
        heartbeat?.invalidate()
        heartbeat = nil
        guard isCapturing else { return }
        isCapturing = false
        captureID = nil
        onEnded?(reason)
    }

    fileprivate func handle(_ body: Any) {
        guard let message = body as? [String: Any], let type = message["type"] as? String else { return }
        guard type == "ready" || (isCapturing && message["id"] as? String == captureID) else { return }
        switch type {
        case "ready":
            isReady = true
            onReady?()
        case "stage":
            guard let stage = message["stage"] as? String,
                  let elapsed = message["elapsedMs"] as? Int else { return }
            onStage?(stage, elapsed)
        case "audio":
            guard isCapturing, let base64 = message["data"] as? String, let data = Data(base64Encoded: base64) else { return }
            onAudio?(data, message["bands"] as? [UInt8] ?? [])
        case "interrupted", "failed":
            finish(reason: "\(type): \(message["reason"] as? String ?? "unknown")")
        default:
            break
        }
    }

    private static let page = """
    <!doctype html><html><body><script>

    const post = message => window.webkit.messageHandlers.capture.postMessage(message);
    const encode = samples => {
      const bytes = new Uint8Array(samples.buffer, 0, samples.length * 2);
      let binary = '';
      for (let i = 0; i < bytes.length; i += 0x8000) binary += String.fromCharCode.apply(null, bytes.subarray(i, i + 0x8000));
      return btoa(binary);
    };
    let lastHeartbeat = performance.now();
    window.captureHeartbeat = () => { lastHeartbeat = performance.now(); };
    let stopCapture = () => {};
    window.stopCapture = () => stopCapture();
    window.startCapture = async (targetRate, id) => {
      const emit = message => post({ ...message, id });
      const startedAt = performance.now();
      const stage = name => emit({ type: 'stage', stage: name, elapsedMs: Math.round(performance.now() - startedAt) });
      let stopping = false, stream, context, source, processor, sink, watchdog;
      const audioSession = navigator.audioSession;
      const previousType = audioSession?.type ?? 'auto';
      const cleanup = () => {
        if (stopping) return;
        stopping = true;
        clearInterval(watchdog);
        if (processor) { processor.onaudioprocess = null; processor.disconnect(); }
        source?.disconnect();
        sink?.disconnect();
        stream?.getTracks().forEach(track => track.stop());
        if (audioSession) audioSession.onstatechange = null;
        context?.close().catch(() => {});
        try { if (audioSession) audioSession.type = previousType; } catch (_) {}
      };
      const interrupted = reason => { if (!stopping) { cleanup(); emit({ type: 'interrupted', reason }); } };
      stopCapture = cleanup;
      try {
        try { if (audioSession) audioSession.type = 'play-and-record'; } catch (_) {}
        stage('mic-request');
        stream = await navigator.mediaDevices.getUserMedia({
          audio: { echoCancellation: true, noiseSuppression: true, autoGainControl: true },
        });
        if (stopping) { stream.getTracks().forEach(track => track.stop()); return; }
        stage('mic-stream-ready');
        const track = stream.getAudioTracks()[0];
        track.onended = () => interrupted('track-ended');
        // Defer the AudioContext until capture: creating one can take audio focus.
        context = new AudioContext({ latencyHint: 'interactive' });
        await context.resume();
        if (stopping) return;
        stage('audio-context-running');
        processor = context.createScriptProcessor(1024, 1, 1);
        sink = context.createGain();
        sink.gain.value = 0;
        processor.connect(sink);
        sink.connect(context.destination);
        source = context.createMediaStreamSource(stream);
        const analyser = context.createAnalyser();
        analyser.fftSize = 256;
        analyser.smoothingTimeConstant = 0.8;
        const bins = new Uint8Array(analyser.frequencyBinCount);
        source.connect(analyser);
        analyser.connect(processor);
        context.onstatechange = () => { if (context.state !== 'running') interrupted('context-' + context.state); };
        if (audioSession) audioSession.onstatechange = () => { if (audioSession.state === 'interrupted') interrupted('audio-session-interrupted'); };
        lastHeartbeat = performance.now();
        watchdog = setInterval(() => { if (performance.now() - lastHeartbeat > 3000) interrupted('native-heartbeat-expired'); }, 500);
        const step = context.sampleRate / targetRate;
        let position = 0, sum = 0, count = 0, signalLogged = false;
        processor.onaudioprocess = event => {
          if (stopping || track.muted || track.readyState !== 'live') return;
          const input = event.inputBuffer.getChannelData(0);
          const output = new Int16Array(Math.ceil(input.length / step) + 1);
          let written = 0, energy = 0;
          for (const sample of input) {
            energy += sample * sample; sum += sample; count += 1; position += 1;
            if (position < step) continue;
            const pcm = Math.max(-1, Math.min(1, sum / count)) * 32767;
            do {
              output[written++] = pcm;
              position -= step;
            } while (position >= step);
            sum = 0; count = 0;
          }
          // A level marker for diagnostics, independent of speech recognition.
          if (!signalLogged && Math.sqrt(energy / input.length) >= 0.01) {
            signalLogged = true;
            stage('signal-above-minus-40-dBFS');
          }
          analyser.getByteFrequencyData(bins);
          if (written > 0) emit({ type: 'audio', data: encode(output.subarray(0, written)), bands: Array.from({length: 12}, (_, i) => bins[6 + Math.floor(i * 45 / 12)]) });
        };
        stage('audio-pipeline-ready');
      } catch (error) {
        if (stopping) return;
        cleanup();
        emit({ type: 'failed', reason: error.name + ': ' + error.message });
      }
    };
    post({ type: 'ready' });
    </script></body></html>
    """
}

extension WebAudioCapture: WKUIDelegate, WKNavigationDelegate {
    func webView(
        _ webView: WKWebView,
        requestMediaCapturePermissionFor origin: WKSecurityOrigin,
        initiatedByFrame frame: WKFrameInfo,
        type: WKMediaCaptureType,
        decisionHandler: @escaping (WKPermissionDecision) -> Void
    ) {
        decisionHandler(type == .microphone ? .grant : .deny)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        isReady = false
        finish(reason: "web content process terminated")
        webView.loadHTMLString(Self.page, baseURL: URL(string: "https://keyboard-dictation.invalid/"))
    }
}

/// Breaks the retain cycle between `WKUserContentController` and its handler.
private final class WeakMessageHandler: NSObject, WKScriptMessageHandler {
    weak var target: WebAudioCapture?
    init(_ target: WebAudioCapture) { self.target = target }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        MainActor.assumeIsolated { target?.handle(message.body) }
    }
}
