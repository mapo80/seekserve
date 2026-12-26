import Foundation

final class ScreenWake {
  private var activity: NSObjectProtocol?

  func set(_ enabled: Bool) {
    let process = ProcessInfo.processInfo
    if enabled {
      if activity == nil {
        activity = process.beginActivity(
          options: .idleDisplaySleepDisabled, reason: "Video playback")
      }
    } else if let token = activity {
      process.endActivity(token)
      activity = nil
    }
  }

  deinit { set(false) }
}
