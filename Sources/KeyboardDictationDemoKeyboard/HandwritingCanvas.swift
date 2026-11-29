import UIKit
#if SWIFT_PACKAGE
import CalciCredentials
#endif
#if canImport(MLKitDigitalInkRecognition)
import MLKitCommon
import MLKitDigitalInkRecognition
#endif

struct HandwritingPoint {
    let location: CGPoint
    let milliseconds: Int
}

final class HandwritingTouchObserver: NSObject, UIGestureRecognizerDelegate {
    var onTouch: ((UITouch) -> Void)?

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        onTouch?(touch)
        return false
    }
}

final class HandwritingCanvas: UIView {
    private(set) var strokes: [[HandwritingPoint]] = []
    var acceptsStart: ((CGPoint) -> Bool)?
    var candidateAt: ((CGPoint) -> UIButton?)?
    var onBegin: ((CGPoint) -> Void)?
    var onFirstMovement: (() -> Void)?
    var onEnd: (() -> Void)?
    var onCancel: (() -> Void)?
    private var trackedTouch: UITouch?
    private var pendingButton: UIButton?
    private var pendingPoints: [HandwritingPoint] = []

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        super.point(inside: point, with: event) && acceptsStart?(point) == true
    }

    private func sample(_ touch: UITouch) -> HandwritingPoint {
        HandwritingPoint(location: touch.location(in: self), milliseconds: Int(touch.timestamp * 1000))
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard trackedTouch == nil, let touch = touches.first else { return }
        let first = sample(touch)
        guard acceptsStart?(first.location) == true else { return }
        trackedTouch = touch
        if let button = candidateAt?(first.location) {
            pendingButton = button
            pendingPoints = [first]
        } else {
            begin(first)
        }
    }

    private func begin(_ point: HandwritingPoint) {
        onBegin?(point.location)
        strokes.append([point])
        setNeedsDisplay()
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = trackedTouch, touches.contains(touch) else { return }
        for coalesced in event?.coalescedTouches(for: touch) ?? [touch] {
            move(sample(coalesced))
        }
    }

    private func move(_ point: HandwritingPoint) {
        if let first = pendingPoints.first {
            pendingPoints.append(point)
            guard hypot(point.location.x - first.location.x, point.location.y - first.location.y) > 6 else { return }
            pendingButton = nil
            begin(first)
            for buffered in pendingPoints.dropFirst() { extend(buffered) }
            pendingPoints.removeAll()
        } else {
            extend(point)
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = trackedTouch, touches.contains(touch) else { return }
        let last = sample(touch)
        move(last)
        trackedTouch = nil
        if let button = pendingButton {
            pendingButton = nil
            pendingPoints.removeAll()
            if candidateAt?(last.location) === button { button.sendActions(for: .touchUpInside) }
        } else {
            onEnd?()
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = trackedTouch, touches.contains(touch) else { return }
        trackedTouch = nil
        if pendingButton == nil { onCancel?() }
        pendingButton = nil
        pendingPoints.removeAll()
    }

    private func extend(_ point: HandwritingPoint) {
        guard let index = strokes.indices.last, let last = strokes[index].last?.location else { return }
        if hypot(last.x - point.location.x, last.y - point.location.y) < 1 { return }
        strokes[index].append(point)
        if strokes[index].count == 2 { onFirstMovement?() }
        setNeedsDisplay()
    }

    func clear() {
        trackedTouch = nil
        pendingButton = nil
        pendingPoints.removeAll()
        strokes.removeAll()
        setNeedsDisplay()
    }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        let color = UIColor.label.cgColor
        context.setStrokeColor(color)
        context.setFillColor(color)
        context.setLineWidth(3)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        for stroke in strokes {
            guard let first = stroke.first?.location else { continue }
            if stroke.count == 1 {
                context.fillEllipse(in: CGRect(x: first.x - 1.5, y: first.y - 1.5, width: 3, height: 3))
            } else {
                context.beginPath()
                context.addLines(between: stroke.map(\.location))
                context.strokePath()
            }
        }
    }
}

@MainActor
final class HandwritingRecognizer {
    struct Result {
        let candidates: [String]
        let status: String
        var message: String {
            switch status {
            case "models-unavailable": "请打开 Calci 准备手写模型"
            case "sdk-unavailable": "此构建缺少手写组件"
            default: "未识别"
            }
        }
    }

    #if canImport(MLKitDigitalInkRecognition)
    private struct Language {
        let model: DigitalInkRecognitionModel
        var engine: DigitalInkRecognizer?
    }

    private let languages = ["zh-Hani-CN", "en"]
    private lazy var models: [String: Language] = {
        var result: [String: Language] = [:]
        for tag in languages {
            if let id = DigitalInkRecognitionModelIdentifier(forLanguageTag: tag) {
                result[tag] = Language(model: DigitalInkRecognitionModel(modelIdentifier: id))
            }
        }
        return result
    }()

    private func engine(for tag: String) -> DigitalInkRecognizer? {
        guard var language = models[tag] else { return nil }
        if let engine = language.engine { return engine }
        guard ModelManager.modelManager().isModelDownloaded(language.model) else { return nil }
        let engine = DigitalInkRecognizer.digitalInkRecognizer(options: DigitalInkRecognizerOptions(model: language.model))
        language.engine = engine
        models[tag] = language
        return engine
    }

    private func installModel(_ tag: String, fullAccess: Bool, log: @escaping (String) -> Void,
                              update: (String, Double?) -> Void) async {
        guard let model = models[tag]?.model else { update("error:不支持该语言", nil); return }
        let manager = ModelManager.modelManager()
        if manager.isModelDownloaded(model) { update("ready", 1); return }
        guard fullAccess else { update("error:请在键盘设置开启完全访问", nil); return }
        var failure: NSError?
        let center = NotificationCenter.default
        let observer = center.addObserver(forName: .mlkitModelDownloadDidFail, object: nil, queue: .main) { note in
            guard let affected = note.userInfo?[ModelDownloadUserInfoKey.remoteModel] as? DigitalInkRecognitionModel,
                  affected.modelIdentifier.languageTag == model.modelIdentifier.languageTag else { return }
            MainActor.assumeIsolated {
                failure = (note.userInfo?[ModelDownloadUserInfoKey.error] as? NSError) ?? NSError(domain: "MLKit", code: -1)
            }
        }
        defer { center.removeObserver(observer) }
        update("connecting", 0)
        log("model=\(tag) setup-download-start")
        let progress = manager.download(model, conditions: ModelDownloadConditions(allowsCellularAccess: true, allowsBackgroundDownloading: false))
        var lastFraction: Double = 0
        var lastActivity = ProcessInfo.processInfo.systemUptime
        var lastPublished = lastActivity
        while !Task.isCancelled {
            if manager.isModelDownloaded(model) {
                update("ready", 1)
                log("model=\(tag) setup-ready")
                return
            }
            if let failure {
                let nested = failure.userInfo[NSUnderlyingErrorKey] as? NSError
                let error = nested ?? failure
                log("model=\(tag) setup-failed domain=\(error.domain) code=\(error.code)")
                let message = error.domain == NSURLErrorDomain ? "网络错误" : "下载失败"
                update("error:\(message)（\(error.code)）", lastFraction)
                return
            }
            let now = ProcessInfo.processInfo.systemUptime
            let fraction = progress.totalUnitCount > 0 && progress.completedUnitCount > 0
                ? min(progress.fractionCompleted, 0.99) : 0
            if fraction > lastFraction {
                lastFraction = fraction
                lastActivity = now
            }
            let idle = now - lastActivity
            if idle > 90 {
                progress.cancel()
                update("error:没有收到下载进度", lastFraction)
                log("model=\(tag) setup-timeout completed=\(progress.completedUnitCount) total=\(progress.totalUnitCount)")
                return
            }
            if now - lastPublished >= 1 {
                let phase = idle >= 15 ? "stalled" : "downloading"
                update(phase, lastFraction)
                lastPublished = now
            }
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
        }
    }
    #endif

    func prepareModels(session: String, fullAccess: Bool, log: @escaping (String) -> Void) async {
        var state = InkSetupStatus(session: session, chinese: "waiting", english: "waiting")
        #if canImport(MLKitDigitalInkRecognition)
        for tag in languages {
            guard !Task.isCancelled else { return }
            await installModel(tag, fullAccess: fullAccess, log: log) { phase, fraction in
                guard !Task.isCancelled else { return }
                if tag == "en" {
                    state.english = phase
                    state.englishProgress = fraction
                } else {
                    state.chinese = phase
                    state.chineseProgress = fraction
                }
                state.updated = Date().timeIntervalSince1970
                InkSetupLink.postStatus(state)
            }
        }
        #else
        state.chinese = "error:缺少手写组件"
        state.english = state.chinese
        InkSetupLink.postStatus(state)
        #endif
    }

    func recognize(_ strokes: [[HandwritingPoint]], log: @escaping (String) -> Void) async -> Result {
        #if canImport(MLKitDigitalInkRecognition)
        let ink = Ink(strokes: strokes.map { points in
            Stroke(points: points.map {
                StrokePoint(x: Float($0.location.x), y: Float($0.location.y), t: $0.milliseconds)
            })
        })
        var ranked: [[String]] = []
        var errors = 0
        for tag in languages {
            if Task.isCancelled { return Result(candidates: [], status: "cancelled") }
            guard let engine = engine(for: tag) else { continue }
            let candidates: [String]? = await withCheckedContinuation { continuation in
                engine.recognize(ink: ink) { result, error in
                    if let error = error as NSError? { log("model=\(tag) recognition-error=\(error.domain)/\(error.code)") }
                    continuation.resume(returning: result?.candidates.map(\.text))
                }
            }
            if let candidates {
                ranked.append(candidates.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })
            } else {
                errors += 1
            }
        }
        guard !ranked.isEmpty || errors > 0 else {
            return Result(candidates: [], status: "models-unavailable")
        }
        return Result(candidates: merge(ranked), status: errors > 0 ? "recognition-error" : "matched")
        #else
        return Result(candidates: [], status: "sdk-unavailable")
        #endif
    }

    private func merge(_ ranked: [[String]]) -> [String] {
        var choices: [String] = []
        for rank in 0..<(ranked.map(\.count).max() ?? 0) {
            for list in ranked where list.indices.contains(rank) && !choices.contains(list[rank]) {
                choices.append(list[rank])
                if choices.count == 4 { break }
            }
            if choices.count == 4 { break }
        }
        return choices
    }
}
