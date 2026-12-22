//
//  TextFadeAnimator.swift
//  Psyche
//

import UIKit

/// Drives word-by-word alpha fade-in for newly appended text in an NSTextStorage.
@MainActor
final class TextFadeAnimator {

    // MARK: - Tunables

    /// Hard cap on how many reveal units (words + inter-word gaps) a single schedule call will animate.
    private static let maxAnimatedWords = 160

    /// Bound each batch's stagger so a burst settles alongside subsequent appends.
    private static let staggerWindow: CFTimeInterval = 0.10

    // MARK: - State

    private struct ColorRun {
        let range: NSRange
        let originalColor: UIColor
    }

    private struct FadeWord {
        let range: NSRange
        let startTime: CFTimeInterval
        let colors: [ColorRun]
    }

    private let preset: PsycheMotion.StreamingPreset
    private let highlight: UIColor?

    /// The storage the implementation mutate.
    private weak var storage: NSTextStorage?
    /// Called after each frame's attribute mutation so the textView repaints.
    private let requestRedraw: () -> Void

    private var words: [FadeWord] = []
    private var displayLink: CADisplayLink?

    // MARK: - Init

    /// Parameter requestRedraw: invoked on the main thread after each frame's alpha mutation.
    init(preset: PsycheMotion.StreamingPreset = .enhanced, requestRedraw: @escaping () -> Void) {
        self.preset = preset
        self.requestRedraw = requestRedraw
        switch preset {
        case .enhanced, .snappy: highlight = PsycheUIColors.streamingHighlight
        case .neutral: highlight = PsycheUIColors.thinkingNeutral
        case .fallback: highlight = nil
        }
    }

    deinit {
        displayLink?.invalidate()
    }

    // MARK: - Scheduling

    /// Begin fading the words inside `range` of `targetStorage` from alpha 0 → 1.
    func scheduleAnimation(for range: NSRange, in targetStorage: NSTextStorage) {
        guard !UIAccessibility.isReduceMotionEnabled else {
            if !words.isEmpty { cancelAll() }
            return
        }
        guard range.length > 0 else { return }
        let storageLen = targetStorage.length
        guard range.location >= 0, range.location < storageLen else { return }
        let safeRange = NSRange(
            location: range.location,
            length: min(range.length, storageLen - range.location)
        )
        guard safeRange.length > 0 else { return }

        if storage !== targetStorage && !words.isEmpty { cancelAll() }
        storage = targetStorage

        let nsString = targetStorage.string as NSString
        let wordRanges = Self.revealUnits(in: nsString, within: safeRange, cap: Self.maxAnimatedWords)

        guard !wordRanges.isEmpty, wordRanges.count <= Self.maxAnimatedWords else { return }

        let baseStart = CACurrentMediaTime()
        let step = min(preset.stagger, Self.staggerWindow / CFTimeInterval(wordRanges.count))

        targetStorage.beginEditing()
        for (index, range) in wordRanges.enumerated() {
            var colors: [ColorRun] = []
            targetStorage.enumerateAttribute(.foregroundColor, in: range, options: []) { value, subrange, _ in
                colors.append(ColorRun(range: subrange, originalColor: value as? UIColor ?? .label))
            }
            words.append(FadeWord(range: range, startTime: baseStart + CFTimeInterval(index) * step, colors: colors))
            for run in colors {
                targetStorage.addAttribute(.foregroundColor, value: run.originalColor.withAlphaComponent(0), range: run.range)
            }
        }
        targetStorage.endEditing()

        requestRedraw()
        startDisplayLinkIfNeeded()
    }

    /// Cancel every in-flight fade and restore full opacity immediately.
    func cancelAll() {
        stopDisplayLink()
        if let storage, !words.isEmpty {
            let len = storage.length
            storage.beginEditing()
            for word in words where NSMaxRange(word.range) <= len {
                Self.restore(word, in: storage)
            }
            storage.endEditing()
            requestRedraw()
        }
        words.removeAll(keepingCapacity: true)
    }

    // MARK: - Frame loop

    private func startDisplayLinkIfNeeded() {
        guard displayLink == nil, !words.isEmpty else { return }
        let link = CADisplayLink(target: self, selector: #selector(tick))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 120, preferred: 60)
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    private func stopDisplayLink() {
        displayLink?.invalidate()
        displayLink = nil
    }

    @objc private func tick() {
        guard !UIAccessibility.isReduceMotionEnabled else {
            cancelAll()
            return
        }
        guard let storage else {
            stopDisplayLink()
            words.removeAll(keepingCapacity: true)
            return
        }
        let now = CACurrentMediaTime()
        let storageLen = storage.length

        let duration = preset.duration
        let delay = preset.colorDelay
        let highlight = self.highlight
        storage.beginEditing()
        words.removeAll { word in
            guard NSMaxRange(word.range) <= storageLen else { return true }
            let elapsed = now - word.startTime
            guard elapsed > 0 else { return false }
            if elapsed >= duration {
                Self.restore(word, in: storage)
                return true
            }

            let progress = elapsed / duration
            let opacity: CGFloat
            let tintAmount: CGFloat
            if let delay {
                if progress < 0.06 {
                    opacity = CGFloat((progress / 0.06) * 0.18)
                } else if progress < 0.12 {
                    let t = (progress - 0.06) / 0.06
                    opacity = CGFloat(0.18 + t * 0.54)
                } else if progress < 0.15 {
                    let t = (progress - 0.12) / 0.03
                    opacity = CGFloat(0.72 + t * 0.28)
                } else {
                    opacity = 1.0
                }
                let settling = max(0, (elapsed - delay) / max(0.001, duration - delay))
                tintAmount = 0.68 * CGFloat(1 - Self.easeOutCubic(settling))
            } else {
                opacity = CGFloat(Self.easeOutCubic(progress))
                tintAmount = 0
            }
            for run in word.colors {
                let color = Self.revealColor(for: run.originalColor, highlight: highlight, tintAmount: tintAmount, opacity: opacity)
                storage.addAttribute(.foregroundColor, value: color, range: run.range)
            }
            return false
        }
        storage.endEditing()

        requestRedraw()

        if words.isEmpty {
            stopDisplayLink()
        }
    }

    // MARK: - Helpers

    /// ease-out cubic: `1 - (1 - t)³`.
    private static func easeOutCubic(_ t: CFTimeInterval) -> CFTimeInterval {
        let inv = 1 - t
        return 1 - inv * inv * inv
    }

    /// Split `range` of `string` into contiguous reveal units that together cover every character - words
    /// PLUS the punctuation / whitespace / symbol / emoji gaps between and around them.
    private static func revealUnits(in string: NSString, within range: NSRange, cap: Int) -> [NSRange] {
        var units: [NSRange] = []
        var overflow = false
        let appendGap = { (start: Int, end: Int) in
            if end > start { units.append(NSRange(location: start, length: end - start)) }
        }
        string.enumerateSubstrings(in: range, options: [.byWords, .localized, .substringNotRequired]) { _, wordRange, _, stop in
            let gapStart = units.last.map { NSMaxRange($0) } ?? range.location
            appendGap(gapStart, wordRange.location)
            units.append(wordRange)
            if units.count > cap { overflow = true; stop.pointee = true }
        }
        if overflow { return [] }
        let tailStart = units.last.map { NSMaxRange($0) } ?? range.location
        appendGap(tailStart, NSMaxRange(range))
        if units.count > cap { return [] }
        return units
    }

    private static func restore(_ word: FadeWord, in storage: NSTextStorage) {
        for run in word.colors {
            storage.addAttribute(.foregroundColor, value: run.originalColor, range: run.range)
        }
    }

    private static func revealColor(for original: UIColor, highlight: UIColor?, tintAmount: CGFloat, opacity: CGFloat) -> UIColor {
        UIColor { traits in
            let base = original.resolvedColor(with: traits)
            let alpha = base.cgColor.alpha * opacity
            guard let highlight, tintAmount > 0 else { return base.withAlphaComponent(alpha) }

            let accent = highlight.resolvedColor(with: traits)
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0
            var ar: CGFloat = 0, ag: CGFloat = 0, ab: CGFloat = 0
            guard base.getRed(&r, green: &g, blue: &b, alpha: nil),
                  accent.getRed(&ar, green: &ag, blue: &ab, alpha: nil) else {
                return base.withAlphaComponent(alpha)
            }
            return UIColor(red: r + (ar - r) * tintAmount,
                           green: g + (ag - g) * tintAmount,
                           blue: b + (ab - b) * tintAmount,
                           alpha: alpha)
        }
    }
}
