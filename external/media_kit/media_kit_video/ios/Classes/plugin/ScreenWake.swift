import UIKit

// The idle timer belongs to the whole app. Multiple Flutter engines must
// share ownership and leave a pre-existing host request untouched.
final class ScreenWake {
  private static var owners = 0
  private static var changedTimer = false
  private var holding = false

  func set(_ enabled: Bool) {
    guard enabled != holding else { return }
    holding = enabled
    // Deinitialization can also request a release. Keep all UIKit access
    // and updates of the shared count on the main queue.
    DispatchQueue.main.async {
      let app = UIApplication.shared
      if enabled {
        if Self.owners == 0 {
          Self.changedTimer = !app.isIdleTimerDisabled
          if Self.changedTimer { app.isIdleTimerDisabled = true }
        }
        Self.owners += 1
      } else {
        Self.owners -= 1
        if Self.owners == 0 && Self.changedTimer {
          app.isIdleTimerDisabled = false
        }
      }
    }
  }

  deinit { set(false) }
}
