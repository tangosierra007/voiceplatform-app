#if DEBUG
import CallKit
import Foundation
import UIKit
import VpCore
#if canImport(MetricKit)
import MetricKit
#endif

/// The push proof on a real iPhone: `PushProofRecorder` with iOS behind it. Not in
/// a release. Off unless tool/ios/push_proof.py has put a mode file in Documents.
/// It shows whether iOS counts a cancel push as reported.
@MainActor final class PushProof: NSObject {
  static let shared = switchedOn()

  private static let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
  private static let modeFile = documents.appendingPathComponent("push_proof_mode.txt")

  let mode: PushProofMode
  private let log: PushProofLog
  private let calls = CXCallObserver()
  private var recorder: PushProofRecorder?
  private var observer: NSObjectProtocol?

  private static func switchedOn() -> PushProof? {
    guard let text = try? String(contentsOf: modeFile, encoding: .utf8), let mode = PushProofMode.parse(text)
    else { return nil }
    // The Mac's copy can't be read before the first unlock after a restart.
    try? FileManager.default.setAttributes(PushProofLog.readableAlways, ofItemAtPath: modeFile.path)
    return PushProof(mode, text.trimmingCharacters(in: .whitespacesAndNewlines))
  }

  private init(_ mode: PushProofMode, _ word: String) {
    self.mode = mode
    log = PushProofLog(
      file: Self.documents.appendingPathComponent("push_proof.jsonl"), run: String(UUID().uuidString.suffix(6)))
    super.init()
    var values = state()
    values["mode"] = word
    values["ios"] = ProcessInfo.processInfo.operatingSystemVersionString
    values["build"] = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
    values["pid"] = Int(ProcessInfo.processInfo.processIdentifier)
    values["signedIn"] = LinphoneEngine.shared.hasStoredAccount
    values["debugger"] = Self.isTraced
    log.add("launch", values)
    observer = NotificationCenter.default.addObserver(
      forName: UIApplication.willTerminateNotification, object: nil, queue: .main
    ) { [log] _ in MainActor.assumeIsolated { log.add("terminating") } }
    #if canImport(MetricKit)
    MXMetricManager.shared.add(self)
    #endif
  }

  /// CallKit as the coordinator gets it, with the recorder in front.
  func watch(_ kit: CallKitPresenting, _ scheduler: VpScheduling) -> CallKitPresenting {
    let recorder = PushProofRecorder(
      kit: kit, log: log, scheduler: scheduler, mode: mode,
      controlUsed: {
        do {
          try Data("own".utf8).write(to: Self.modeFile)
          try FileManager.default.setAttributes(PushProofLog.readableAlways, ofItemAtPath: Self.modeFile.path)
          return true
        } catch {
          return false
        }
      },
      state: { [weak self] in self?.state() ?? [:] })
    self.recorder = recorder
    return recorder
  }

  func token(_ data: Data) { recorder?.token(data) }

  /// False when nothing records, and then the push still has to be handled.
  func push(_ payload: [AnyHashable: Any], to coordinator: CallCoordinator, done: @escaping () -> Void) -> Bool {
    guard let recorder else { return false }
    recorder.push(payload, handle: { coordinator.pushArrived($0, done: $1) }, done: done)
    return true
  }

  private func state() -> [String: Any] {
    let app = UIApplication.shared
    let live = calls.calls.filter { !$0.hasEnded }
    return [
      "app": app.applicationState == .active ? "front" : app.applicationState == .background ? "background" : "inactive",
      "unlocked": app.isProtectedDataAvailable,
      "calls": live.count,
      "answered": live.filter(\.hasConnected).count,
    ]
  }

  /// With a debugger iOS doesn't end the app for an unreported push.
  private static var isTraced: Bool {
    #if canImport(Darwin)
    var info = kinfo_proc()
    var size = MemoryLayout<kinfo_proc>.stride
    var name = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
    guard sysctl(&name, 4, &info, &size, nil, 0) == 0 else { return false }
    return info.kp_proc.p_flag & P_TRACED != 0
    #else
    return false
    #endif
  }
}

#if canImport(MetricKit)
/// iOS's own word on why the app ended. It comes when iOS likes, often at a later
/// start, so the crash logs that push_proof.py copies are the first evidence.
extension PushProof: MXMetricManagerSubscriber {
  nonisolated func didReceive(_ payloads: [MXDiagnosticPayload]) {
    for payload in payloads {
      let until = payload.timeStampEnd.timeIntervalSince1970
      for crash in payload.crashDiagnostics ?? [] {
        let why = String((crash.terminationReason ?? "").prefix(200))
        let signal = crash.signal?.intValue ?? 0
        let type = crash.exceptionType?.intValue ?? 0
        Task { @MainActor in
          self.log.add("crash", ["reason": why, "signal": signal, "exception": type, "until": Int(until)])
        }
      }
    }
  }

  nonisolated func didReceive(_ payloads: [MXMetricPayload]) {
    for payload in payloads {
      guard let exits = payload.applicationExitMetrics?.backgroundExitData else { continue }
      let counts = [
        "abnormal": exits.cumulativeAbnormalExitCount, "watchdog": exits.cumulativeAppWatchdogExitCount,
        "memory": exits.cumulativeMemoryPressureExitCount, "normal": exits.cumulativeNormalAppExitCount,
      ]
      Task { @MainActor in self.log.add("exits", counts) }
    }
  }
}
#endif
#endif
