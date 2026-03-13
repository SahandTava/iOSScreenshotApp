import Foundation

/// Cross-process notification center using Darwin notifications.
///
/// Darwin notifications are system-wide, zero-payload signals delivered via the kernel's
/// notify(3) mechanism. They are the lightest-weight IPC primitive available on iOS.
///
/// Usage:
///   - Register observers for specific notification names
///   - Post notifications to signal other processes
///   - Notifications carry NO payload — use shared UserDefaults or shared memory for data
///
/// Thread safety:
///   - Callbacks fire on the thread/queue that registered them (CFRunLoop-based)
///   - For main-thread callbacks, register on the main run loop
///   - For background callbacks, register on a background run loop or use CFNotificationCenterAddObserver
///     with the appropriate suspension behavior
final class DarwinNotificationCenter {

    static let shared = DarwinNotificationCenter()

    private let center: CFNotificationCenter

    /// Registered callback closures, keyed by notification name
    private var observers: [String: () -> Void] = [:]

    private init() {
        center = CFNotificationCenterGetDarwinNotifyCenter()
    }

    /// Post a Darwin notification (received by all processes listening for this name)
    func post(name: String) {
        CFNotificationCenterPostNotification(
            center,
            CFNotificationName(rawValue: name as CFString),
            nil,
            nil,
            true // deliver immediately
        )
    }

    /// Register an observer for a Darwin notification.
    ///
    /// The callback fires on the run loop of the thread that calls this method.
    /// For UI updates, call from the main thread.
    ///
    /// - Parameters:
    ///   - name: The Darwin notification name (e.g., "com.clipcapture.frame_ready")
    ///   - callback: Closure to execute when the notification fires. Must be thread-safe.
    func addObserver(name: String, callback: @escaping () -> Void) {
        observers[name] = callback

        CFNotificationCenterAddObserver(
            center,
            Unmanaged.passUnretained(self).toOpaque(),
            { (_, observer, notificationName, _, _) in
                guard let observer = observer,
                      let name = notificationName?.rawValue as String? else { return }

                let center = Unmanaged<DarwinNotificationCenter>
                    .fromOpaque(observer)
                    .takeUnretainedValue()

                center.observers[name]?()
            },
            name as CFString,
            nil,
            .deliverImmediately
        )
    }

    /// Remove an observer for a Darwin notification
    func removeObserver(name: String) {
        observers.removeValue(forKey: name)
        CFNotificationCenterRemoveObserver(
            center,
            Unmanaged.passUnretained(self).toOpaque(),
            CFNotificationName(rawValue: name as CFString),
            nil
        )
    }

    /// Remove all observers
    func removeAllObservers() {
        for name in observers.keys {
            CFNotificationCenterRemoveObserver(
                center,
                Unmanaged.passUnretained(self).toOpaque(),
                CFNotificationName(rawValue: name as CFString),
                nil
            )
        }
        observers.removeAll()
    }

    deinit {
        removeAllObservers()
    }
}
