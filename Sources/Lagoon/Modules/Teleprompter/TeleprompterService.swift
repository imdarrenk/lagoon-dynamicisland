import AppKit
import Combine
import SwiftUI

/// The Teleprompter tab: the script scrolls up just under the camera at a
/// chosen reading speed. While it's presenting, the island stays open
/// when the pointer leaves, so it can be read hands-free.
@MainActor
final class TeleprompterService: ObservableObject {
    /// Counting down or playing: the island stays open.
    @Published private(set) var presenting = false
    @Published private(set) var playing = false
    /// 3, 2, 1 before the script starts from the top.
    @Published private(set) var countdown: Int?
    /// The script is open for writing in the island.
    @Published private(set) var editing = false
    /// Bumped to put the cursor in the editor.
    @Published private(set) var focusToken = 0
    /// Set by the window manager: the island takes or gives back the keyboard.
    var takeKeyboard: (() -> Void)?
    var releaseKeyboard: (() -> Void)?

    /// Scrolled distance at `anchorDate` (while playing) or now (paused).
    /// Not published: the view reads it every frame through `offset(at:)`.
    private var anchorOffset: CGFloat = 0
    private var anchorDate: Date?
    /// Height of the set script (it changes with the text size).
    private var contentHeight: CGFloat = 0
    /// Words per minute in use; kept here so a change can re-anchor at the
    /// old speed before the new one applies.
    private var wordsPerMinute: Double
    private var countdownTask: Task<Void, Never>?
    private var endTimer: Timer?
    private var cancellables: Set<AnyCancellable> = []
    private let controller: IslandController
    private let prefs = Preferences.shared

    init(controller: IslandController) {
        self.controller = controller
        wordsPerMinute = prefs.teleprompterSpeed
        prefs.$teleprompterSpeed.dropFirst().removeDuplicates().sink { [weak self] new in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.reanchor()
                self.wordsPerMinute = new
                self.scheduleEnd()
            }
        }.store(in: &cancellables)
        // A new script starts again from the top.
        prefs.$teleprompterScript.dropFirst().removeDuplicates().sink { [weak self] _ in
            DispatchQueue.main.async { MainActor.assumeIsolated {
                self?.restart()
                self?.updateRoom()
            } }
        }.store(in: &cancellables)
        updateRoom()
        // Closed, or moved to another tab: stop presenting (on the next
        // turn, not inside the island's own state change).
        controller.$state.sink { [weak self] s in
            guard s != .expanded else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated {
                self?.finish()
                self?.endEditing()
            } }
        }.store(in: &cancellables)
        controller.$selectedTab.sink { [weak self] t in
            guard t != .prompter else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated {
                self?.finish()
                self?.endEditing()
            } }
        }.store(in: &cancellables)
    }

    var hasScript: Bool { !prefs.teleprompterScript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// Words only: Markdown marks (#, -, >, **) on their own don't count.
    static func wordCount(_ s: String) -> Int {
        s.split(whereSeparator: \.isWhitespace).filter { $0.contains { $0.isLetter || $0.isNumber } }.count
    }

    /// The scroll speed that reads the chosen words per minute, from how
    /// tall the script is set (so it holds at any text size or width).
    private var pointsPerSecond: CGFloat {
        let words = max(1, Self.wordCount(prefs.teleprompterScript))
        guard contentHeight > 0 else { return 0 }
        return CGFloat(wordsPerMinute / 60) * contentHeight / CGFloat(words)
    }

    /// Done when the last line reaches the top, under the camera.
    private var maxOffset: CGFloat {
        max(0, contentHeight - CGFloat(prefs.teleprompterTextSize) * 1.25)
    }

    /// How far through, 0–1.
    func progress(at date: Date) -> Double {
        maxOffset > 0 ? Double(offset(at: date) / maxOffset) : 0
    }

    var atEnd: Bool { anchorOffset >= maxOffset - 0.5 && contentHeight > 0 }
    var atStart: Bool { anchorOffset < 0.5 }

    func offset(at date: Date) -> CGFloat {
        guard let anchorDate else { return min(anchorOffset, maxOffset) }
        return min(maxOffset, anchorOffset + pointsPerSecond * CGFloat(date.timeIntervalSince(anchorDate)))
    }

    /// The text was measured again (a new size or script): keep the same
    /// place in it.
    func setContentHeight(_ h: CGFloat) {
        guard abs(h - contentHeight) > 0.5 else { return }
        let now = offset(at: Date())
        let fraction = contentHeight > 0 ? now / contentHeight : 0
        contentHeight = h
        anchorOffset = fraction * h
        if playing { anchorDate = Date() }
        scheduleEnd()
        objectWillChange.send()
    }

    // MARK: Controls

    func togglePlay() { playing || countdown != nil ? pause() : play() }

    func play() {
        guard hasScript else { return }
        if atEnd { anchorOffset = 0 }
        if !presenting {
            presenting = true
            controller.setPresenting(true)
        }
        Haptics.tap()
        guard prefs.teleprompterCountdown, atStart, !Motion.reduceMotion else { return run() }
        countdownTask?.cancel()
        countdownTask = Task { [weak self] in
            for n in [3, 2, 1] {
                guard let self, !Task.isCancelled else { return }
                withAnimation(Motion.small) { self.countdown = n }
                try? await Task.sleep(for: .seconds(0.8))
            }
            guard let self, !Task.isCancelled else { return }
            withAnimation(Motion.small) { self.countdown = nil }
            self.run()
        }
    }

    private func run() {
        anchorDate = Date()
        withAnimation(Motion.small) { playing = true }
        scheduleEnd()
    }

    func pause() {
        countdownTask?.cancel()
        countdownTask = nil
        if countdown != nil { withAnimation(Motion.small) { countdown = nil } }
        reanchor()
        anchorDate = nil
        endTimer?.invalidate()
        endTimer = nil
        if playing { withAnimation(Motion.small) { playing = false } }
        // Paused: the island closes again like any other tab.
        if presenting {
            presenting = false
            controller.setPresenting(false)
        }
        objectWillChange.send()
    }

    /// Back to the first line.
    func restart() {
        pause()
        anchorOffset = 0
        objectWillChange.send()
    }

    /// Closed, or moved to another tab.
    func finish() {
        guard presenting || playing || countdown != nil else { return }
        pause()
    }

    /// Dragging the text moves through the script.
    func nudge(by delta: CGFloat) {
        anchorOffset = min(maxOffset, max(0, offset(at: Date()) + delta))
        if anchorDate != nil { anchorDate = Date() }
        scheduleEnd()
        objectWillChange.send()
    }

    func changeSpeed(by step: Double) {
        let v = (prefs.teleprompterSpeed + step).rounded()
        prefs.teleprompterSpeed = min(Preferences.teleprompterSpeeds.upperBound,
                                      max(Preferences.teleprompterSpeeds.lowerBound, v))
    }

    /// Uses the text on the clipboard as the script.
    func paste() {
        guard let s = NSPasteboard.general.string(forType: .string)?
            .trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else {
            NSSound.beep()
            return
        }
        Haptics.tap()
        prefs.teleprompterScript = s
    }

    // MARK: Writing

    /// Empties the script; the tab goes back to its prompt.
    func clear() {
        finish()
        endEditing()
        prefs.teleprompterScript = ""
    }

    /// Opens the script for writing right in the island.
    func startEditing() {
        finish()
        if !editing {
            editing = true
            updateRoom()
        }
        takeKeyboard?()
        focusToken += 1
    }

    /// The editor was clicked while another app had the keyboard.
    func focusForTyping() { takeKeyboard?() }

    func endEditing() {
        guard editing else { return }
        editing = false
        releaseKeyboard?()
        updateRoom()
    }

    private func updateRoom() {
        controller.setPrompterRoom(editing ? .editing : hasScript ? .script : .empty)
    }

    // MARK: Timing

    private func reanchor() {
        guard anchorDate != nil else { return }
        anchorOffset = offset(at: Date())
        anchorDate = Date()
    }

    /// Stops at the last line.
    private func scheduleEnd() {
        endTimer?.invalidate()
        endTimer = nil
        guard playing, anchorDate != nil else { return }
        let pps = pointsPerSecond
        guard pps > 0 else { return }
        let left = Double(max(0, maxOffset - offset(at: Date())) / pps)
        let t = Timer(timeInterval: left + 0.05, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.pause() }
        }
        RunLoop.main.add(t, forMode: .common)
        endTimer = t
    }
}
