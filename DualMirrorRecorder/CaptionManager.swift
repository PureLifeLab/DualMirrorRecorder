import Foundation
import AVFoundation
import Speech

/// 字幕片段：起止时间（秒）+ 文本
struct CaptionSegment {
    let start: Double
    let end: Double
    let text: String
}

/// 字幕语言偏好（映射到 SFSpeechRecognizer 的 locale）
enum CaptionLanguage: String, CaseIterable {
    case auto
    case zh
    case en

    /// 解析成实际用于识别的 locale identifier。auto 跟随系统首选语言。
    func resolvedLocaleIdentifier(systemPreferred: String) -> String {
        switch self {
        case .auto: return systemPreferred
        case .zh:   return "zh-CN"
        case .en:   return "en-US"
        }
    }

    var displayName: String {
        switch self {
        case .auto: return L10n.captionLangAuto
        case .zh:   return L10n.captionLangZh
        case .en:   return L10n.captionLangEn
        }
    }
}

enum CaptionError: Error, LocalizedError {
    case noRecordingPermission
    case recognizerUnavailable
    case onDeviceUnsupported
    case noSpeech
    case timedOut

    var errorDescription: String? {
        switch self {
        case .noRecordingPermission:   return L10n.captionsDenied
        case .recognizerUnavailable:   return L10n.captionsNotSupported
        case .onDeviceUnsupported:     return L10n.captionsNotSupported
        case .noSpeech:                return L10n.captionsEmpty
        case .timedOut:                return L10n.captionsTimedOut
        }
    }
}

/// 端侧语音转字幕。
///
/// 设计取舍：
/// - 录制阶段不接管麦克风（避免与 AVCaptureSession 抢音频），改为录制结束后对
///   已保存的视频文件音轨做一次性离线识别 —— 隐私承诺不变（requiresOnDeviceRecognition）。
/// - 时间轴采用「按标点切句 + 依据字符数在总时长内按比例分布」的稳定策略。
///   设备端可用 partial result 时间戳进一步校准（见 refineWithLiveTiming 备注）。
@MainActor
final class CaptionManager {

    static let shared = CaptionManager()
    private init() {}

    // MARK: - Authorization

    enum AuthState { case undetermined, authorized, denied }

    /// 请求语音识别授权（同步语义由调用方用 continuation 包装）
    func requestAuthorization(completion: @escaping (AuthState) -> Void) {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized:
            completion(.authorized)
        case .denied, .restricted:
            completion(.denied)
        case .notDetermined:
            SFSpeechRecognizer.requestAuthorization { status in
                DispatchQueue.main.async {
                    switch status {
                    case .authorized: completion(.authorized)
                    default:          completion(.denied)
                    }
                }
            }
        @unknown default:
            completion(.denied)
        }
    }

    // MARK: - Transcribe

    /// 对已录制的音视频文件做端侧离线转写，返回按时间排序的字幕片段。
    /// - Throws: CaptionError
    func transcribe(audioFileURL: URL, language: CaptionLanguage) async throws -> [CaptionSegment] {
        let systemPreferred = Locale.preferredLanguages.first ?? "en-US"
        let localeID = language.resolvedLocaleIdentifier(systemPreferred: systemPreferred)

        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: localeID)) else {
            throw CaptionError.recognizerUnavailable
        }
        guard recognizer.isAvailable else {
            throw CaptionError.recognizerUnavailable
        }
        // 严格端侧：设备不支持离线识别时直接失败，回退到联网会违反隐私承诺。
        guard recognizer.supportsOnDeviceRecognition else {
            throw CaptionError.onDeviceUnsupported
        }

        let status = SFSpeechRecognizer.authorizationStatus()
        if status != .authorized {
            if status == .notDetermined {
                // 等待授权结果
                let granted = await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
                    requestAuthorization { state in cont.resume(returning: state == .authorized) }
                }
                guard granted else { throw CaptionError.noRecordingPermission }
            } else {
                throw CaptionError.noRecordingPermission
            }
        }

        let request = SFSpeechURLRecognitionRequest(url: audioFileURL)
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.taskHint = .dictation

        let duration = try await assetDuration(audioFileURL)
        // 识别任务可能永远不回调（系统忙、音频异常等），用按视频时长伸缩的超时兜底，
        // 确保 pipeline 不会永久停在 isProcessing。
        let timeoutSeconds = max(30.0, min(duration * 2.0 + 30.0, 900.0))

        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<[CaptionSegment], Error>) in
            /// 识别回调与超时定时器可能在不同线程并发触发，用锁保护一次性完成与最新转录文本。
            final class RecognitionState: @unchecked Sendable {
                private let lock = NSLock()
                private var finished = false
                private var transcript = ""
                private var task: SFSpeechRecognitionTask?

                /// 记录任务句柄；若结果已确定（超时或已完成）返回 false，调用方应立即 cancel。
                func attach(_ task: SFSpeechRecognitionTask) -> Bool {
                    lock.lock()
                    defer { lock.unlock() }
                    self.task = task
                    return !finished
                }

                func updateTranscript(_ text: String) {
                    guard !text.isEmpty else { return }
                    lock.lock()
                    transcript = text
                    lock.unlock()
                }

                func currentTranscript() -> String {
                    lock.lock()
                    defer { lock.unlock() }
                    return transcript
                }

                /// 只有第一次调用会返回 claimed = true，并返回需要 cancel 的任务句柄。
                func claimFinish(cancelTask: Bool) -> (claimed: Bool, taskToCancel: SFSpeechRecognitionTask?) {
                    lock.lock()
                    defer { lock.unlock() }
                    guard !finished else { return (false, nil) }
                    finished = true
                    guard cancelTask else { return (true, nil) }
                    let t = task
                    task = nil
                    return (true, t)
                }
            }

            let state = RecognitionState()

            func finish(_ outcome: Result<[CaptionSegment], Error>, cancelTask: Bool = false) {
                let (claimed, taskToCancel) = state.claimFinish(cancelTask: cancelTask)
                guard claimed else { return }
                taskToCancel?.cancel()
                switch outcome {
                case .success(let segs): cont.resume(returning: segs)
                case .failure(let err):   cont.resume(throwing: err)
                }
            }

            let recognitionTask = recognizer.recognitionTask(with: request) { (speechResult: SFSpeechRecognitionResult?, error: Error?) in
                if error != nil {
                    // 已收到内容则用已有转录兜底，否则报错
                    let partial = state.currentTranscript()
                    if !partial.isEmpty {
                        finish(.success(Self.buildSegments(from: partial, duration: duration)), cancelTask: true)
                    } else {
                        finish(.failure(CaptionError.noSpeech), cancelTask: true)
                    }
                    return
                }
                guard let speechResult = speechResult else { return }
                state.updateTranscript(speechResult.bestTranscription.formattedString)
                if speechResult.isFinal {
                    let text = state.currentTranscript().trimmingCharacters(in: .whitespacesAndNewlines)
                    if text.isEmpty {
                        finish(.failure(CaptionError.noSpeech), cancelTask: true)
                    } else {
                        finish(.success(Self.buildSegments(from: text, duration: duration)), cancelTask: true)
                    }
                }
            }
            // 识别任务可能同步回调，晚于回调再赋值时需立即取消，避免泄漏。
            if !state.attach(recognitionTask) {
                recognitionTask.cancel()
            }

            DispatchQueue.main.asyncAfter(deadline: .now() + timeoutSeconds) {
                finish(.failure(CaptionError.timedOut), cancelTask: true)
            }
        }
    }

    // MARK: - Segment builder

    /// 把整段转录切成适合展示的字幕条，按字符数比例分配到 [0, duration]。
    private static func buildSegments(from transcript: String, duration: Double) -> [CaptionSegment] {
        // 1. 先按句末标点粗切
        var rawPieces: [String] = []
        var current = ""
        let sentenceDelimiters: Set<Character> = ["。", "！", "？", "；", ".", "!", "?", ";", "\n"]
        for ch in transcript {
            current.append(ch)
            if sentenceDelimiters.contains(ch) {
                let piece = current.trimmingCharacters(in: .whitespacesAndNewlines)
                if !piece.isEmpty { rawPieces.append(piece) }
                current = ""
            }
        }
        let tail = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !tail.isEmpty { rawPieces.append(tail) }

        // 2. 太长的句子按逗号/空格再拆，保证单条字幕不过长（适合烧录宽度）
        let maxChars = 18
        var pieces: [String] = []
        for piece in rawPieces {
            if piece.count <= maxChars {
                pieces.append(piece)
            } else {
                pieces.append(contentsOf: splitLong(piece, maxChars: maxChars))
            }
        }
        if pieces.isEmpty {
            let text = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return [] }
            pieces = [text]
        }

        // 3. 按字符数比例分配时间轴
        let totalChars = max(1, pieces.reduce(0) { $0 + $1.count })
        let total = max(duration, Double(pieces.count) * 1.2) // 至少每条 1.2s，避免极短时长抖动
        var cursor = 0.0
        var segments: [CaptionSegment] = []
        for (idx, piece) in pieces.enumerated() {
            let share = Double(piece.count) / Double(totalChars)
            var len = total * share
            if idx == pieces.count - 1 {
                len = max(total - cursor, 0.8)
            }
            len = max(len, 0.8)
            let start = cursor
            let end = min(cursor + len, total)
            segments.append(CaptionSegment(start: start, end: end, text: piece))
            cursor = end
        }
        return segments
    }

    /// 按次级标点与空格把长句拆成不超过 maxChars 的片段
    private static func splitLong(_ s: String, maxChars: Int) -> [String] {
        var words: [String] = []
        // 中文按逗号/空格拆，英文按空格拆
        let secondaryDelimiters: Set<Character> = ["，", ",", "、", " ", "：", ":"]
        var token = ""
        for ch in s {
            token.append(ch)
            if secondaryDelimiters.contains(ch) {
                let t = token.trimmingCharacters(in: .whitespaces)
                if !t.isEmpty { words.append(t) }
                token = ""
            }
        }
        let t = token.trimmingCharacters(in: .whitespaces)
        if !t.isEmpty { words.append(t) }

        // 合并 token 到不超过 maxChars 的组
        var result: [String] = []
        var buf = ""
        for w in words {
            let candidate = buf.isEmpty ? w : buf + " " + w
            if candidate.count <= maxChars {
                buf = candidate
            } else {
                if !buf.isEmpty { result.append(buf.trimmingCharacters(in: .whitespaces)) }
                // 单个词仍超长则硬切
                if w.count > maxChars {
                    var chunk = ""
                    for ch in w {
                        chunk.append(ch)
                        if chunk.count >= maxChars {
                            result.append(chunk)
                            chunk = ""
                        }
                    }
                    buf = chunk
                } else {
                    buf = w
                }
            }
        }
        let last = buf.trimmingCharacters(in: .whitespaces)
        if !last.isEmpty { result.append(last) }
        return result
    }

    private func assetDuration(_ url: URL) async throws -> Double {
        let asset = AVURLAsset(url: url)
        let seconds = try await asset.load(.duration).seconds
        return seconds.isFinite && seconds > 0 ? seconds : 0
    }
}

// MARK: - 录制期实时字幕（流式端侧识别）

/// 录制期流式端侧识别：把采集会话的音频帧实时喂给 SFSpeechRecognizer，
/// partial 文本回调到主线程用于取景页实时字幕。
///
/// 与离线 `CaptionManager.transcribe` 的分工：离线路径仍负责录制结束后把字幕烧入成片；
/// 这里只负责录制过程中的屏幕实时显示。单次流式任务有时长上限/异常结束，仍在录制时自动续开新任务。
final class LiveCaptionStream: @unchecked Sendable {
    static let shared = LiveCaptionStream()

    private let lock = NSRecursiveLock()
    private var recognizer: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var active = false
    private var onText: ((String) -> Void)?
    private var restartTimestamps: [Date] = []

    static var hasSpeechAuthorization: Bool {
        SFSpeechRecognizer.authorizationStatus() == .authorized
    }

    static var isSpeechAuthorizationUndetermined: Bool {
        SFSpeechRecognizer.authorizationStatus() == .notDetermined
    }

    /// 启动流式端侧识别。授权不足 / 设备不支持端侧识别时返回 false。
    /// - Parameter onText: partial 文本回调（已切主线程）
    @discardableResult
    func start(language: CaptionLanguage, onText: @escaping (String) -> Void) -> Bool {
        let systemPreferred = Locale.preferredLanguages.first ?? "en-US"
        let localeID = language.resolvedLocaleIdentifier(systemPreferred: systemPreferred)
        guard Self.hasSpeechAuthorization,
              let recognizer = SFSpeechRecognizer(locale: Locale(identifier: localeID)),
              recognizer.isAvailable,
              recognizer.supportsOnDeviceRecognition else {
            return false
        }
        lock.lock()
        defer { lock.unlock() }
        stopLocked()
        self.recognizer = recognizer
        self.onText = onText
        restartTimestamps.removeAll()
        active = true
        return beginLocked()
    }

    /// 喂入音频采样缓冲（AVCaptureAudioDataOutput 的 delegate 队列调用，非主线程）。
    func append(_ sampleBuffer: CMSampleBuffer) {
        lock.lock()
        let req = active ? request : nil
        lock.unlock()
        req?.appendAudioSampleBuffer(sampleBuffer)
    }

    /// 停止识别并释放状态。
    func stop() {
        lock.lock()
        defer { lock.unlock() }
        stopLocked()
    }

    private func stopLocked() {
        active = false
        request?.endAudio()
        task?.cancel()
        request = nil
        task = nil
        recognizer = nil
        onText = nil
    }

    @discardableResult
    private func beginLocked() -> Bool {
        guard active, let recognizer = recognizer else { return false }
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.requiresOnDeviceRecognition = true
        req.shouldReportPartialResults = true
        req.taskHint = .dictation
        request = req
        task = recognizer.recognitionTask(with: req) { [weak self] result, error in
            self?.handle(result: result, error: error)
        }
        return true
    }

    private func handle(result: SFSpeechRecognitionResult?, error: Error?) {
        var text: String?
        var callback: ((String) -> Void)?
        var finished = false
        var giveUp = false

        lock.lock()
        if active {
            callback = onText
            if let result = result {
                text = result.bestTranscription.formattedString
                if result.isFinal { finished = true }
            } else if error != nil {
                finished = true
            }
            if finished {
                task?.cancel()
                task = nil
                request = nil
                if exceededRestartBudgetLocked() { giveUp = true }
            }
        }
        lock.unlock()

        if let text = text, !text.isEmpty, let callback = callback {
            DispatchQueue.main.async { callback(text) }
        }
        guard finished else { return }
        if giveUp {
            // 短时间内连续异常：放弃本次实时字幕，避免死循环；成片仍走离线转写。
            lock.lock()
            if active { stopLocked() }
            lock.unlock()
            return
        }
        // 单次流式任务有时长上限（约 1 分钟），结束后立刻续开新任务，长录制字幕不断。
        lock.lock()
        if active, task == nil { _ = beginLocked() }
        lock.unlock()
    }

    private func exceededRestartBudgetLocked() -> Bool {
        let now = Date()
        restartTimestamps = restartTimestamps.filter { now.timeIntervalSince($0) < 15 }
        restartTimestamps.append(now)
        return restartTimestamps.count > 4
    }
}

/// 采集会话的音频采样缓冲 → 流式字幕。独立 delegate 对象，避免与视频帧 delegate 混用。
final class CaptionAudioTap: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    static let shared = CaptionAudioTap(stream: .shared)
    let queue = DispatchQueue(label: "com.miduo.DualMirrorRecorder.captionAudio")
    private let stream: LiveCaptionStream
    init(stream: LiveCaptionStream) { self.stream = stream }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        stream.append(sampleBuffer)
    }
}
