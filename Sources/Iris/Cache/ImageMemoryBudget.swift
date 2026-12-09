//
//  ImageMemoryBudget.swift
//  Iris
//
//  Created by weixi on 2026/12/8.
//  Copyright © 2026 Iris. All rights reserved.
//

import Dispatch
import Foundation
import Synchronization

#if os(iOS) || os(tvOS) || os(visionOS)
import UIKit
#endif

/// Coordinates memory reclamation for one Pipeline's image cache and frame pool.
/// Create one budget at app assembly and pass it to the image cache. The
/// Pipeline attaches its frame pool when an animated renderer first needs it.
/// Iris observes system notifications for the lifetime of the budget.
public final class ImageMemoryBudget: Sendable {
    public enum AttachmentError: Error, Equatable, Sendable {
        case imageCacheAlreadyAttached
    }

    package enum Event: Sendable {
        case warning
        case didEnterBackground
        case willEnterForeground
    }

    public let configuration: ImageMemoryConfiguration

    private struct State {
        var generation: UInt64 = 0
        var isInBackground: Bool
        var isReclaiming = false
        var isBoundToPipeline = false
        weak var imageCache: (any ImageMemoryCacheParticipant)?
        weak var framePool: (any ImageMemoryCacheParticipant)?

        var writeGeneration: UInt64? {
            isInBackground || isReclaiming ? nil : generation
        }
    }

    private let state: Mutex<State>

    #if os(iOS) || os(tvOS) || os(visionOS)
    private let observation = Mutex<(NotificationCenter, [any NSObjectProtocol])?>(nil)
    #else
    private let observation = Mutex<(any DispatchSourceMemoryPressure)?>(nil)
    #endif

    @available(iOSApplicationExtension, unavailable)
    @MainActor
    public convenience init(configuration: ImageMemoryConfiguration) {
        #if os(iOS) || os(tvOS) || os(visionOS)
        self.init(configuration: configuration, isInBackground: UIApplication.shared.applicationState == .background)
        observeApplicationNotifications(on: .default)
        #else
        self.init(configuration: configuration, isInBackground: false)
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.handle(.warning) }
        }
        observation.withLock { $0 = source }
        source.activate()
        #endif
    }

    package init(configuration: ImageMemoryConfiguration, isInBackground: Bool) {
        self.configuration = configuration
        state = Mutex(State(isInBackground: isInBackground))
    }

    deinit {
        observation.withLock { observation in
            #if os(iOS) || os(tvOS) || os(visionOS)
            if let (center, tokens) = observation {
                for token in tokens { center.removeObserver(token) }
            }
            #else
            observation?.cancel()
            #endif
        }
    }

    package func attachImageCache(_ cache: any ImageMemoryCacheParticipant) throws(AttachmentError) {
        try state.withLock { state throws(AttachmentError) in
            guard state.imageCache == nil else { throw .imageCacheAlreadyAttached }
            state.imageCache = cache
        }
    }

    func attachFramePool(_ pool: ImageAnimationFramePool) {
        state.withLock { state in
            precondition(state.framePool == nil, "An ImageMemoryBudget owns one frame pool.")
            state.framePool = pool
        }
    }

    func bindToPipeline() {
        state.withLock { state in
            precondition(!state.isBoundToPipeline, "An ImageMemoryBudget belongs to one ImagePipeline.")
            state.isBoundToPipeline = true
        }
    }

    package var writeGeneration: UInt64? {
        state.withLock { $0.writeGeneration }
    }

    package func allowsWrite(_ generation: UInt64?) -> Bool {
        guard let generation else { return false }
        return state.withLock { $0.writeGeneration == generation }
    }

    @MainActor
    package func handle(_ event: Event) {
        let caches: [any ImageMemoryCacheParticipant]? = state.withLock { state in
            switch event {
            case .warning:
                break
            case .didEnterBackground:
                guard !state.isInBackground else { return nil }
                state.isInBackground = true
            case .willEnterForeground:
                state.isInBackground = false
                return nil
            }

            guard !state.isReclaiming else { return nil }
            state.isReclaiming = true
            state.generation &+= 1
            return [state.imageCache, state.framePool].compactMap { $0 }
        }
        guard let caches else { return }
        for cache in caches { cache.removeAllCachedImages() }
        state.withLock { $0.isReclaiming = false }
    }

    #if os(iOS) || os(tvOS) || os(visionOS)
    package func observeApplicationNotifications(on center: NotificationCenter) {
        let events: [(Notification.Name, Event)] = [
            (UIApplication.didReceiveMemoryWarningNotification, .warning),
            (UIApplication.didEnterBackgroundNotification, .didEnterBackground),
            (UIApplication.willEnterForegroundNotification, .willEnterForeground),
        ]
        observation.withLock { observation in
            guard observation == nil else {
                preconditionFailure("System observations are installed once per memory budget.")
            }
            let tokens = events.map { name, event in
                center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.handle(event) }
                }
            }
            observation = (center, tokens)
        }
    }
    #endif
}

package protocol ImageMemoryCacheParticipant: AnyObject, Sendable {
    @MainActor func removeAllCachedImages()
}
