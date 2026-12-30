//
//  ScrollStateObserver.swift
//  PhotomatorSort
//

import AppKit
import Foundation
import SwiftUI

@MainActor
final class ScrollStateObserver: ObservableObject {
    static let shared = ScrollStateObserver()
    
    @Published private(set) var isScrolling = false
    private var timer: Timer?

    private init() {
        NotificationCenter.default.addObserver(self, selector: #selector(handleScrollStart), name: NSScrollView.willStartLiveScrollNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(handleScrollEnd), name: NSScrollView.didEndLiveScrollNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(handleScrollMove), name: NSScrollView.didLiveScrollNotification, object: nil)
    }

    @objc private func handleScrollStart() {
        if !isScrolling { isScrolling = true }
        timer?.invalidate()
    }

    @objc private func handleScrollEnd() {
        scheduleScrollEnd()
    }

    @objc private func handleScrollMove() {
        notifyScrollActivity()
    }

    /// Called directly by SwiftUI `.onScrollGeometryChange` as well as AppKit
    /// live-scroll notifications so `isScrolling` is always exact on macOS.
    func notifyScrollActivity() {
        if !isScrolling { isScrolling = true }
        scheduleScrollEnd(delay: 0.12)
    }

    /// Called when stepping through photos with arrow keys so filmstrip/grid
    /// cells pause heavy Stage-2 Retina upgrades and disk-cache writes while
    /// scrubbing, then upgrade cleanly once navigation settles.
    func notifyKeyScrubActivity() {
        if !isScrolling { isScrolling = true }
        scheduleScrollEnd(delay: 0.35)
    }

    private func scheduleScrollEnd(delay: TimeInterval = 0.12) {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isScrolling else { return }
                self.isScrolling = false
            }
        }
    }
}
