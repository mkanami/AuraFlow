import AppKit
import AuraWallpaperCore
import Darwin
import Foundation
import notify

@MainActor
private final class NativeLockScreenBridgeServer: NSObject, NSApplicationDelegate {
    private let bridge = NativeLockScreenWallpaperBridge()
    private let transport = NativeBridgeTransport()
    private var observers: [NSObjectProtocol] = []
    private var shieldNotificationTokens: [Int32] = []
    private let shieldQueue = DispatchQueue(label: "com.andrijvergeles.auraflow.bridge-lock-shield", qos: .userInteractive)

    func applicationDidFinishLaunching(_ notification: Notification) {
        // The bridge has no visible window until the Lock Screen shows, so
        // macOS would nap it and start the saver after loginwindow chose.
        LockEdgeResponsiveness.beginForProcessLifetime(
            reason: "Start the Lock Screen saver before loginwindow chooses its background"
        )
        NSApp.setActivationPolicy(.accessory)
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification] {
            observers.append(workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in self?.bridge.recoverAfterSystemChange() }
            })
        }
        observers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.bridge.recoverAfterSystemChange() }
        })
        // loginwindow's Darwin signal reaches the bridge directly: relaying
        // it through the agent arrived after loginwindow chose its background.
        for name in ["com.apple.shieldWindowRaised", "com.apple.sessionagent.shieldWindowRaised"] {
            var token: Int32 = 0
            let status = name.withCString { name in
                notify_register_dispatch(name, &token, shieldQueue) { [weak self] _ in
                    Task { @MainActor [weak self] in self?.bridge.handleLockShieldRaised() }
                }
            }
            if status == NOTIFY_STATUS_OK { shieldNotificationTokens.append(token) }
        }
        Task { [weak self] in
            guard let self else { return }
            await self.transport.start(
                onRequest: { [weak self] request in
                    // Transport decoding happens off the Main Actor. Keep the
                    // actor hop explicit before touching the bridge or AppKit.
                    let server = self
                    Task {
                        await MainActor.run {
                            server?.handle(request)
                        }
                    }
                },
                onClosed: {
                    Task {
                        await MainActor.run {
                            NSApp.terminate(nil)
                        }
                    }
                }
            )
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        for observer in observers {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            NotificationCenter.default.removeObserver(observer)
        }
        observers.removeAll()
        for token in shieldNotificationTokens { notify_cancel(token) }
        shieldNotificationTokens.removeAll()
        bridge.shutdown()
        Task {
            await transport.stop()
        }
    }

    private func handle(_ request: NativeLockScreenBridgeRequest) {
        switch request.action {
        case .capabilities:
            let capabilities = NativeLockScreenWallpaperBridge
                .runtimeCapabilities()
            respond(
                to: request,
                succeeded: capabilities.isCompatible,
                errorDescription: capabilities.isCompatible
                    ? nil
                    : "Native bridge capability handshake failed.",
                capabilities: capabilities
            )
        case .prepare:
            bridge.prepare { [weak self] succeeded, errorDescription in
                self?.respond(
                    to: request,
                    succeeded: succeeded,
                    errorDescription: errorDescription
                )
            }
        case .show:
            bridge.showForLockTransition { [weak self] succeeded, errorDescription in
                self?.respond(
                    to: request,
                    succeeded: succeeded,
                    errorDescription: errorDescription,
                    cancelled: NativeLockScreenBridgeResponse.isExpectedPresentationCancellation(errorDescription)
                )
            }
        case .hide:
            bridge.hideAfterUnlock()
            respond(to: request, succeeded: true)
        case .pause:
            bridge.pause()
            respond(to: request, succeeded: true)
        case .resume:
            bridge.resumeAfterPause()
            respond(to: request, succeeded: true)
        case .setPlaybackSpeed:
            guard let playbackSpeed = request.playbackSpeed,
                  playbackSpeed.isFinite,
                  playbackSpeed > 0
            else {
                respond(
                    to: request,
                    succeeded: false,
                    errorDescription: "Native Lock Screen playback speed is invalid."
                )
                return
            }
            bridge.setPlaybackSpeed(playbackSpeed)
            respond(to: request, succeeded: true)
        case .shutdown:
            bridge.shutdown()
            respond(to: request, succeeded: true, terminateAfterWrite: true)
        }
    }

    private func respond(
        to request: NativeLockScreenBridgeRequest,
        succeeded: Bool,
        errorDescription: String? = nil,
        capabilities: NativeLockScreenBridgeRuntimeCapabilities? = nil,
        cancelled: Bool? = nil,
        terminateAfterWrite: Bool = false
    ) {
        let response = NativeLockScreenBridgeResponse(
            id: request.id,
            action: request.action,
            succeeded: succeeded,
            errorDescription: errorDescription,
            capabilities: capabilities,
            cancelled: cancelled
        )
        Task { [weak self] in
            guard let self else { return }
            await transport.send(response)
            guard terminateAfterWrite else { return }
            await MainActor.run {
                NSApp.terminate(nil)
            }
        }
    }
}

let bridgeExecutableURL = Bundle.main.executableURL
    ?? URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
let bridgeCapabilities = NativeLockScreenBridgeCapabilityChecker.check(
    executableURL: bridgeExecutableURL
)
guard bridgeCapabilities.isAvailable else {
    fputs(
        "AuraWallpaperNativeBridge unavailable: "
            + bridgeCapabilities.message
            + "\n",
        stderr
    )
    // EX_CONFIG: the process cannot provide this optional platform route.
    exit(78)
}

let application = NSApplication.shared
MainActor.assumeIsolated {
    let delegate = NativeLockScreenBridgeServer()
    application.delegate = delegate
    application.run()
}
