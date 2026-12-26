import BackgroundTasks
import Foundation
import VpCore

/// iOS's side of `EngineRefresh`: one BGAppRefreshTask.
@MainActor final class BackgroundRefresh {
  private var registered = false
  /// The request can wait on another process, so not on the main thread; one
  /// queue keeps a request and a cancel in order.
  private let queue = DispatchQueue(label: "vp_linphone.refresh", qos: .utility)

  /// Before the app has finished launching, and once per process: iOS ends an
  /// app that registers an identifier twice. False when Info.plist doesn't
  /// permit the identifier; then nothing is ever asked for.
  func register(
    run: @escaping @MainActor (@escaping (Bool) -> Void) -> Void, expired: @escaping @MainActor () -> Void
  ) -> Bool {
    if registered { return true }
    registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: EngineRefresh.identifier, using: .main) {
      task in
      MainActor.assumeIsolated {
        var completed = false
        let complete = { (ok: Bool) in
          if completed { return }
          completed = true
          task.setTaskCompleted(success: ok)
        }
        // From a thread of iOS's own.
        task.expirationHandler = {
          DispatchQueue.main.async {
            MainActor.assumeIsolated {
              expired()
              complete(false)
            }
          }
        }
        run(complete)
      }
    }
    return registered
  }

  func ask(notBefore: Date) {
    guard registered else { return }
    queue.async {
      let request = BGAppRefreshTaskRequest(identifier: EngineRefresh.identifier)
      request.earliestBeginDate = notBefore
      // Refused while Background App Refresh is off for the app. The next time
      // it goes to the background it asks again.
      try? BGTaskScheduler.shared.submit(request)
    }
  }

  func forget() {
    guard registered else { return }
    queue.async { BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: EngineRefresh.identifier) }
  }
}
