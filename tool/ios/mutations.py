"""The faults mutate.py puts into VpCore, chosen by hand: each is a slip someone
could really make in a safety rule. `old` must be in the file exactly once.

`harmless` is set on a fault no test can or need notice, with the reason.
"""
from typing import NamedTuple


class Fault(NamedTuple):
    name: str
    file: str
    why: str
    old: str
    new: str
    harmless: str = ""


# For each area (the part of a name before the dash): the tests to run first. When
# none of them notices the fault, all the others run too.
AREAS = {
    "emergency": "Emergency",
    "gate": "Rules|EmergencyGate",
    "media": "MediaSecurity|Engine(Calls|Rules)",
    "end": "Mapping",
    "engine": "Engine",
    "dial": "EngineDialOnly",
    "reg": "Engine(Rules|WaitingCall|Refresh)",
    "link": "EngineLink",
    "hold": "EngineHold|DiallerHold",
    "push": "CallCoordinator(Push|Cancel|Strength)|PushCall",
    "token": "PushCall",
    "call": "CallCoordinator|DiallerHold",
    "system": "CallCoordinator",
    "scrub": "LogScrubber",
    "log": "CallLog",
    "account": "AccountPlan",
}

MUTATIONS = []


def file(name):
    return lambda *args, **kw: MUTATIONS.append(Fault(args[0], name, *args[1:], **kw))


# ---- the emergency rule

f = file("EmergencyNumbers.swift")
f("emergency-one-prefix", "one step of the shared rule is changed",
  "while let prefix = callerIdPrefixes", "if let prefix = callerIdPrefixes")
f("emergency-no-1832", "one step of the shared rule is changed",
  '"*31#", "1831", "1832"]', '"*31#", "1831"]')
f("emergency-star-dropped", "one step of the shared rule is changed",
  '$0 == "+" || $0 == "*" || $0 == "#" }', '$0 == "+" || $0 == "#" }')
f("emergency-no-0011", "one step of the shared rule is changed",
  'for idd in ["0011", "00"]', 'for idd in ["00"]')
f("emergency-idd-not-international", "one step of the shared rule is changed",
  "digits.removeFirst(idd.count)\n      international = true", "digits.removeFirst(idd.count)")
f("emergency-bare-6100", "one step of the shared rule is changed",
  'if international && digits == "00"', 'if digits == "00"')
f("emergency-trunk-any-length", "one step of the shared rule is changed",
  'if digits.count == 4 && digits.hasPrefix("0")', 'if digits.hasPrefix("0")')
f("emergency-no-trunk", "one step of the shared rule is changed",
  'if digits.count == 4 && digits.hasPrefix("0") { digits.removeFirst() }', "")
f("emergency-no-106", "one step of the shared rule is changed",
  '["000", "112", "106"]', '["000", "112"]')
f("emergency-any-script", "one step of the shared rule is changed",
  '("0"..."9").contains(scalar)', "scalar.properties.numericType == .decimal")
f("emergency-plus-lost", "one step of the shared rule is changed",
  'var international = rest.hasPrefix("+")', "var international = false")

# ---- the call gate and dial strings

f = file("Rules.swift")
f("gate-account-first", "the account is checked before the emergency rule",
  "    if emergencyNumber(number)", "    if !hasAccount { return .notRegistered }\n    if emergencyNumber(number)")
f("gate-microphone-first", "the microphone is checked before the emergency rule",
  "    if emergencyNumber(number)", "    if !microphone { return .microphoneDenied }\n    if emergencyNumber(number)")
f("gate-no-emergency", "the emergency rule is gone",
  "      return .emergencyUseDialler\n", "")
f("gate-unregistered", "a call is placed without a registration",
  "if !hasAccount || !registered {", "if !hasAccount {")
f("gate-no-account", "a call is placed without an account",
  "if !hasAccount || !registered {", "if !registered {")
f("gate-no-microphone", "a call is placed without the microphone",
  "    if !microphone { return .microphoneDenied }\n", "")
f("gate-plus-anywhere", "a plus inside the number is dialled",
  '(c == "+" && i == 0)', 'c == "+"')
f("gate-lone-plus", "a plus alone can be dialled",
  "<= 32 && !rest.isEmpty && ", "<= 32 && ")
f("gate-empty-dtmf", "empty DTMF is valid", "(1...64).contains(s.count)", "(0...64).contains(s.count)")

# ---- media security (APP13)

f = file("MediaSecurity.swift")
f("media-not-none", "any encryption will do",
  "encryption == .srtp ? .fine : .end", "encryption != .none ? .fine : .end")
f("media-dtls-allowed", "DTLS passes as well",
  "encryption == .srtp ? .fine : .end", "encryption == .srtp || encryption == .dtls ? .fine : .end")
f("media-hold-not-checked", "a remote hold isn't checked",
  "encryption == .srtp ? .fine : .end", "encryption == .srtp || state == .pausedByRemote ? .fine : .end")
f("media-core-or", "a Core that only prefers SRTP passes",
  "encryption == .srtp && mandatory", "encryption == .srtp || mandatory")
f("media-early-in-callback", "early media is judged before the streams start",
  "{ self == .outgoingEarlyMedia }", "{ false }")
f("media-all-later", "running media is judged late",
  "{ self == .outgoingEarlyMedia }", "{ true }")
f("media-early-not-judged", "early media is never judged",
  "        _ = self.judge(now)\n", "        _ = now\n")
f("media-early-delayed", "early media plays for a second first",
  "scheduler.after(0)", "scheduler.after(retryAfter)")
f("media-posted-ended", "a call that has ended is ended again",
  "guard let call = self.call, !call.hasEnded, let now", "guard let call = self.call, let now")
f("media-not-marked", "the end reason isn't set",
  "      call.markInsecure()\n", "")
f("media-marked-late", "the end reason is set after the call has ended",
  "      call.markInsecure()\n      end(call)\n", "      end(call)\n      call.markInsecure()\n")
f("media-not-ended", "the call is marked but goes on",
  "      call.markInsecure()\n      end(call)\n", "      call.markInsecure()\n")
f("media-shown", "an insecure state is still shown",
  "      end(call)\n      return true\n", "      end(call)\n      return false\n")
f("media-refusal-ignored", "a refused terminate is taken as done",
  "if call.terminate() { return .terminated }",
  "_ = call.terminate(); if !call.hasEnded { return .terminated }")
f("media-ended-escalates", "every call is ended for one that is over",
  "      if call.hasEnded { return .alreadyEnded }\n", "")
f("media-others-not-marked", "the other calls end without their reason",
  "      call.markAllInsecure()\n", "")
f("media-no-retry", "nothing is tried again",
  "let first = scheduleRetry()", "let first = true")
f("media-accepted-trusted", "a call still up after its end was accepted is left up",
  "if ending != .alreadyEnded && !call.hasEnded {", "if ending == .failed && !call.hasEnded {")
f("media-paused-not-checked", "our own hold, with its music, isn't checked",
  "      case .paused: self = .paused\n", "")
f("media-many-retries", "every state adds a retry",
  "      if retryPending { return false }\n", "")
f("media-slow-retry", "the retry comes after 10 s",
  "retryAfter: TimeInterval = 1", "retryAfter: TimeInterval = 10")
f("media-one-retry", "only one retry is ever made",
  "        self.retryPending = false\n", "")
f("media-retry-after-end", "the retry ends every call after this one is over",
  "guard let call = self.call, !call.hasEnded else", "guard let call = self.call else")

# ---- the log scrubber

f = file("LogScrubber.swift")
f("scrub-secret-length", "a short secret isn't registered",
  "minSecretLength = 4", "minSecretLength = 8")
f("scrub-secret-order", "a secret inside another splits it",
  "$0.value.utf16.count > $1.value.utf16.count", "$0.value.utf16.count < $1.value.utf16.count")
f("scrub-secret-spelling", "another spelling of a secret isn't registered",
  "$0.value.utf8.elementsEqual(value.utf8)", "$0.value == value")
f("scrub-secrets-last", "the rules can split an exact secret first",
  "    var out = text\n    for regex in lock.withLock({ secrets.flatMap(\\.regexes) }) {\n"
  "      out = Self.replace(regex, in: out, with: Self.redacted)\n    }\n",
  "    var out = LogScrubberDigits.scrub(LogScrubberValues.scrub(text))\n"
  "    for regex in lock.withLock({ secrets.flatMap(\\.regexes) }) {\n"
  "      out = Self.replace(regex, in: out, with: Self.redacted)\n    }\n")
f("scrub-not-forgotten", "the last user's secrets stay registered",
  "lock.withLock { secrets.removeAll() }", "")
f("scrub-secret-percent", "a percent-encoded secret gets through",
  "var ways = [literal, percent(scalar)]", "var ways = [literal]")
f("scrub-secret-unicode", "a secret with \\u0041 in it gets through",
  "    ways.append(units.joined())\n", "    _ = units\n")
f("scrub-secret-base64", "a secret in base64 after a user name gets through",
  "(0..<3).compactMap { base64Pattern", "(0..<1).compactMap { base64Pattern")
f("scrub-secret-base64-url", "a secret in URL-safe base64 gets through",
  '(?:[+-]|%2[Bb])', '(?:[+]|%2[Bb])')
f("scrub-auth-case", "a lower-case authorization header gets through",
  "(?i:((?:Proxy-)?Authorization", "(?:((?:Proxy-)?Authorization")
f("scrub-auth-first-part", "only the header's first part is removed",
  ':))[^\\\\r\\\\n]*"', ':))[^,\\\\r\\\\n]*"')
f("scrub-bearer-case", "a lower-case bearer token gets through", "(?i:Bearer)", "(?:Bearer)")
f("scrub-bearer-chars", "a bearer token is cut at its first slash",
  "[A-Za-z0-9._~+/=-]+", "[A-Za-z0-9._~-]+")
f("scrub-no-sdes", "SRTP keys get through", "(?i:inline):", "(?i:inlined):")
f("scrub-hex-longer", "a token of exactly 64 gets through",
  "[0-9A-Fa-f]{64}[0-9A-Fa-f]*", "[0-9A-Fa-f]{65}[0-9A-Fa-f]*")
f("scrub-hex-groups", "a token printed in groups gets through", "){7,63}", "){8,63}")
f("scrub-email", "email addresses get through",
  "[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+", "[A-Za-z0-9_]+@[A-Za-z0-9]+")

f = file("LogScrubberValues.swift")
f("scrub-key-case", "PASSWORD= gets through", "as: UTF8.self).lowercased()]", "as: UTF8.self)]")
f("scrub-no-response", "the digest response gets through", '["response", "rspauth"', '["rspauth"')
f("scrub-no-nc", "the nonce count gets through", '"opaque", "nc"]', '"opaque"]')
f("scrub-no-pass", "pass= gets through", '["pass": .word]', "[:]")
f("scrub-no-pwd", "pwd= gets through", '"passwd", "pwd",', '"passwd",')
f("scrub-no-ha1", "ha1= gets through", '"ha1", "secret"', '"secret"')
f("scrub-no-secret-key", "secret= gets through", '"ha1", "secret"', '"ha1"')
f("scrub-no-refresh", "a refresh token gets through", '"access_token", "refresh_token"', '"access_token"')
f("scrub-no-prid", "a push token gets through", '"secret", "prid"', '"secret"')
f("scrub-password-colon", "password: gets through",
  '(bytes[i] == UInt8(ascii: ":") && key != .digest)', "false")
f("scrub-json-key", 'a JSON "password": gets through',
  "if quote < bytes.count, bytes[quote] == B.quote { i = quote + 1 }", "_ = quote")
f("scrub-bracket", "liblinphone's prid [token] gets through",
  'if bytes[i] == UInt8(ascii: "["), key == .secret || key == .pushContact {', 'if bytes[i] == UInt8(ascii: "["), key == .digest {')
f("scrub-two-tokens", "the second push token in a contact gets through",
  "return key != .digest && key != .pushContact", "return key != .digest")
f("scrub-password-quoted", "a quoted password is cut at its first space",
  "    if quote < bytes.count, bytes[quote] == B.quote {\n      found", "    if quote < start {\n      found")
f("scrub-quote-escaped", "a password is cut at an escaped quote",
  "/ (depth + 1) % 2 == 0", "/ (depth + 1) % 2 >= 0")
f("scrub-quote-open", "a password whose quote never closes gets through",
  "    return Found(range: start..<B.lineEnd(quote, bytes), next: quote + 1)",
  "    return Found(range: start..<quote + 1, next: quote + 1)")
f("scrub-nested-key", "a key inside a quoted value puts back what follows it",
  "from = max(from, value.range.upperBound)", "from = value.range.upperBound")

f = file("LogScrubberDigits.swift")
f("scrub-digits-seven", "a six-digit number gets through", "if digits >= 6 {", "if digits > 6 {")
f("scrub-two-separators", "a number with three spaces gets through", "for _ in 0..<3 {", "for _ in 0..<2 {")
f("scrub-no-comma", "0491,570,156 gets through", "0x29, 0x2C, 0x2D", "0x29, 0x2D")
f("scrub-digits-percent", "0491%20570%20156 gets through",
  'guard bytes[i] == UInt8(ascii: "%") else { return (bytes[i], i + 1) }', "if bytes[i] != 0 { return (bytes[i], i + 1) }")
f("scrub-digits-nbsp", "a number with no-break spaces gets through",
  "return second == 0xA0 || second == 0xAD ? b : nil", "return second == 0xAD ? b : nil")
f("scrub-any-dots", "a number with three dots passes as an address",
  "value <= 255, digits < 3 || value >= 100 else", "value <= 999 else")
f("scrub-address-start", "a number that starts like an address gets through",
  "return nearDigit(i, bytes) == nil ? i : nil", "return i")
f("scrub-no-address", "addresses are lost to support", "if !plus, let end = address", "if plus, let end = address")

# ---- the call log

f = file("CallLogFile.swift")
f("log-not-scrubbed", "lines reach the disk unscrubbed",
  "\\(level) \\(scrubber.scrub(message))", "\\(level) \\(message)")
f("log-append-unsealed", "the sign-out's lines reach the next lead-in",
  "      if sealed || generation != stamp.generation { return }\n",
  "      _ = stamp.generation\n")
f("log-line-in-flight", "a line in flight over a sign-out reaches the next user",
  "if sealed || generation != stamp.generation { return }",
  "if sealed { return }")
f("log-line-while-sealed", "a line handed in while signed out reaches the next user",
  "stampLock.withLock { openGeneration = nil }",
  "stampLock.withLock { openGeneration = generation }")
f("log-generation", "a sign-out isn't counted", "      generation += 1\n", "")
f("log-start-unsealed", "a call after sign-out makes a file",
  "      if sealed { return }\n      // A new call", "      // A new call")
f("log-not-sealed", "clearing doesn't seal", "      sealed = true\n", "")
f("log-clear-keeps-open", "clearing leaves the live call's file open",
  "      stampLock.withLock { openGeneration = nil }\n      closeCall()\n",
  "      stampLock.withLock { openGeneration = nil }\n")
f("log-clear-keeps-ring", "clearing leaves the lead-in",
  "      closeCall()\n      ring.removeAll()\n", "      closeCall()\n")
f("log-clear-keeps-files", "clearing leaves the files",
  "      _ = deleteAll()\n", "")
f("log-clear-live-only", "clearing leaves everything when no call is up",
  "      sealed = true\n", "      sealed = true\n      if current == nil { return }\n")
f("log-never-opens", "nothing is logged after the next sign-in", 
  "      if sealed { sealed = !deleteAll() }\n", "")
f("log-opens-anyway", "logs that can't be deleted reach the next user",
  "      if sealed { sealed = !deleteAll() }\n", "      _ = deleteAll()\n      sealed = false\n")
f("log-claims-deleted", "logs that are still there count as deleted",
  "      if files.fileExists(atPath: callsDir.path) { return false }\n", "")
f("log-restart-opens", "a restart of the app opens the last user's logs",
  "sealed = FileManager.default.fileExists(atPath: clearing.path)", "sealed = false")
f("log-no-note", "nothing is left to say a sign-out wasn't finished",
  "      _ = files.createFile(atPath: clearing.path, contents: nil)\n", "")
f("log-note-stays", "every later run of the app starts shut",
  "    try? files.removeItem(at: clearing)\n", "")
f("log-export-sealed", "logs that couldn't be deleted can be sent",
  "      if sealed { return ([], false) }\n", "")
f("log-two-tails", "each end starts a tail",
  "guard current != nil, tailRunning == nil else", "guard current != nil else")
f("log-any-tail", "an old timer closes the log",
  "guard tailRunning == which else", "guard tailRunning != nil else")
f("log-tail-goes-on", "the last call's tail cuts off the next call",
  "      tailRunning = nil\n      if current != nil { return }", "      if current != nil { return }")
f("log-tail-after-clear", "the last user's tail closes the next user's log",
  "    tailRunning = nil\n    try? current?.file.close()", "    try? current?.file.close()",
  harmless="callStarted() forgets the old tail as well, and nothing is open before that")
f("log-long-tail", "the tail is 30 s", "tail: TimeInterval = 3", "tail: TimeInterval = 30")
f("log-export-not-scrubbed", "the export isn't scrubbed again",
  "\\(scrubber.scrub(String(decoding: line, as: UTF8.self)))", "\\(String(decoding: line, as: UTF8.self))")
f("log-export-all", "the export has every call",
  "all.filter { $0.call == call }", "all.filter { $0.call <= call }")
f("log-ring-grows", "the lead-in has no limit",
  "        if ring.count > leadInLines { ring.removeFirst(ring.count - leadInLines) }\n", "")
f("log-ring-repeats", "the lead-in is written again for the next call",
  "      for line in ring { write(line) }\n      ring.removeAll()\n", "      for line in ring { write(line) }\n")
f("log-one-call-more", "one call too many is kept", "calls.dropLast(maxCalls)", "calls.dropLast(maxCalls + 1)")
f("log-no-total", "the total size has no limit", "if total <= maxTotalBytes { break }", "if total > 0 { break }")
f("log-same-number", "a new call writes over the last one's file", "Self.padded(last + 1, to: 13)", "Self.padded(max(last, 1), to: 13)")
f("log-deletes-live", "the segment being written is deleted",
  "      if file.call == current?.call && file.index == current?.index { continue }\n", "",
  harmless="it is the newest, so it is only reached when one segment is over the total limit: 1 MB against 10 MB")
f("log-big-first-line", "a line larger than a segment leaves an empty one before it",
  "if segment.size > 0 && segment.size", "if segment.size",
  harmless="only an empty file more; the line itself is kept")

# ---- CallKit: pushes

f = file("CallCoordinator.swift")
f("push-signed-out-shown", "a push rings after sign-out",
  "case .incomingCall(let pushId, let sentAt) where isSignedIn():",
  "case .incomingCall(let pushId, let sentAt) where isSignedIn() || true:")
f("push-not-reported", "a push that isn't a call is dropped without a report",
  "case .incomingCall, .notACall: reportAgain(nil, .failed, done)",
  "case .incomingCall, .notACall: done()")
f("push-repeat-not-reported", "a repeated push is dropped without a report",
  "      reportAgain(shown.call, shown.reason, done)\n",
  "      _ = shown\n      done()\n")
f("push-done-early", "the push is completed before iOS took the report",
  "      report(call, then: done)\n      onCallComing", "      report(call)\n      done()\n      onCallComing")
f("push-wake-first", "the engine is woken before the report",
  "    let age = clock.age(sentAt: sentAt)\n",
  "    control?.wakeForPush(pushId: pushId)\n    let age = clock.age(sentAt: sentAt)\n")
f("push-no-wake", "the engine isn't woken",
  "    stayAwake(for: Self.inviteTimeout)\n    control?.wakeForPush(pushId: pushId)\n", "    stayAwake(for: Self.inviteTimeout)\n")
f("push-no-timeout", "a push with no INVITE rings for ever",
  "      begin(call)\n      startTimeout(call)\n", "      begin(call)\n")
f("push-long-timeout", "a caller who has gone rings for 30 s",
  "inviteTimeout: TimeInterval = 10", "inviteTimeout: TimeInterval = 30")
f("push-timeout-not-restarted", "a second push doesn't restart the wait",
  "      startTimeout(waiting)\n", "      _ = waiting\n")
f("push-old-timeout-runs", "the first wait still ends a call that has been answered",
  "    call.cancelTimeout?()\n    call.cancelTimeout = scheduler.after(max",
  "    call.cancelTimeout = scheduler.after(max")
f("push-invite-timeout-runs", "a ringing call ends when the push's wait is over",
  "    cancelTimers(waiting)\n    waiting.callId = callId\n",
  "    waiting.callId = callId\n")
f("push-declined-stays", "an old decline takes a later call",
  "    if call.intent == .decline { return remove(call) }\n    lapse(call)\n",
  "    if call.intent == .decline { return }\n    lapse(call)\n")
f("push-timeout-reasons", "an answered wait ends as unanswered",
  "call.intent == .answer ? .failed : .unanswered", "call.intent == .answer ? .unanswered : .failed")
f("push-repeat-rings", "a repeated push rings again",
  "      if seenPushes.contains(pushId) { return (calls.first { $0.has(pushId: pushId) }, .answeredElsewhere) }\n",
  "")
f("push-forgets", "only the last push is remembered", "rememberedPushes = 64", "rememberedPushes = 1")
f("push-forgets-newest", "a full list drops the newest push",
  "if list.count > rememberedPushes { list.removeFirst() }",
  "if list.count > rememberedPushes { list.removeLast() }")
f("push-after-invite", "a push after its INVITE rings a second time",
  "pushless.firstIndex(where: { $0.pushId == nil || $0.pushId == pushId })",
  "pushless.firstIndex(where: { _ in false })")
f("push-invite-forever", "an old INVITE swallows a later push",
  "self?.pushless.removeAll { $0 === invite }", "_ = invite")
f("push-second-while-ringing", "a second push for the ringing call rings too",
  "      $0.inviteIsRecent && !$0.answered && !$0.connected && $0.invitePushId == nil\n",
  "      _ = $0\n      return false\n")
f("push-recent-answered", "a push just after an answer is swallowed",
  "$0.inviteIsRecent && !$0.answered && !$0.connected && ",
  "$0.inviteIsRecent && ")
f("push-always-recent", "a push during a long ring is swallowed",
  "in call?.inviteIsRecent = false }", "in _ = call }")
f("push-brief-stays", "a brief report is never ended",
  "      if refusal == nil { self?.kit.reportEnded(uuid, reason) }\n      done()\n",
  "      _ = self\n      done()\n")
f("push-stays-awake", "iOS is never told we are done", "      self?.kit.keepAwake(false)\n", "")
f("push-awake-cut-short", "the first push's time ends the second's",
  "if let cancelAwake { cancelAwake() } else { kit.keepAwake(true) }", "if cancelAwake == nil { kit.keepAwake(true) }")
f("push-refused-goes-on", "a call iOS refused goes on ringing in the engine",
  "    } else if refusal == .blocked {\n      remove(call, endInEngine: true)\n",
  "    } else if refusal == .blocked {\n      remove(call)\n")
f("push-refused-forgotten", "a refusal before the INVITE is forgotten",
  "      // The INVITE brings the number, and is reported as a new call.\n      lapse(call)\n",
  "      // The INVITE brings the number, and is reported as a new call.\n")
f("push-late-end-lost", "a call that ended before the report stays on screen",
  "      kit.reportEnded(call.uuid, reason)\n      return\n", "      _ = reason\n      return\n")
f("push-late-end-not-kept", "an end before the report is accepted is lost",
  "    } else {\n      call.endReason = reason\n    }\n", "    }\n")
f("push-decline-forgotten", "a call declined before its INVITE rings",
  "      return remove(waiting, endInEngine: true)\n    }\n", "    }\n")
f("push-decline-not-sent", "a call declined before its INVITE keeps ringing for the caller",
  "return remove(waiting, endInEngine: true)\n", "return remove(waiting)\n")
f("push-answer-forgotten", "an answer before the INVITE is lost",
  "      answerInEngine(waiting, answer)\n", "      _ = answer\n")

# ---- CallKit: calls

f("call-outgoing-emergency", "an emergency number becomes a CallKit call",
  "    guard emergencyNumber(number) == nil else {\n      try? control?.hangUp(callId: callId)\n      return\n    }\n", "")
f("call-outgoing-emergency-up", "an emergency call the engine placed is left up",
  "      try? control?.hangUp(callId: callId)\n", "")
f("call-start-emergency", "CallKit may start a call to an emergency number",
  "guard emergencyNumber(handle) == nil, let call", "guard let call")
f("call-start-incoming", "CallKit may start an incoming call",
  "let call = find(uuid), call.outgoing else { return done(false) }", "let call = find(uuid) else { return done(false) }")
f("call-start-refused", "a call iOS refused goes on in the engine",
  "self.has(call) else { return }\n      // iOS won't have it (a mobile call it can't hold, for example), and\n"
  "      // without CallKit it would have no audio.\n      self.remove(call, endInEngine: true)",
  "self.has(call) else { return }\n      self.remove(call)")
f("call-answer-outgoing", "an outgoing call can be answered",
  "!call.outgoing, call.intent != .decline else", "call.intent != .decline else")
f("call-answer-declined", "a declined call can be answered",
  "!call.outgoing, call.intent != .decline else", "!call.outgoing else")
f("call-answer-dropped", "a second answer leaves the first never completed",
  "      call.heldAnswer?(false)\n", "")
f("call-answer-fails-open", "a refused answer leaves the call on screen",
  "      done(false)\n      finish(call, .failed, endInEngine: true)\n      return\n", "      done(false)\n      return\n")
f("call-answer-claims", "a refused answer is reported as answered",
  "      call.answered = false\n      done(false)\n", "      call.answered = false\n      done(true)\n")
f("call-answer-gone", "an answer to a call that ended meanwhile is reported as good",
  "ended meanwhile\")\n      return done(false)\n", "ended meanwhile\")\n      return done(true)\n")
f("call-end-not-sent", "ending in CallKit leaves the call up",
  "      call.awaitsStart = false\n      remove(call, endInEngine: true)\n",
  "      call.awaitsStart = false\n      remove(call)\n")
f("call-end-held-answer", "ending leaves an answer never completed",
  "    failHeldAnswer(call)\n    if call.callId == nil", "    if call.callId == nil")
f("call-decline-hangs-up", "a declined call isn't declined with 486",
  "if ringing, tell({ try $0.decline(callId: callId) }) { return }", "_ = ringing")
f("call-mute-not-sent", "muting in CallKit doesn't mute",
  "    if echo == nil || engineMuted != muted { setEngineMuted(muted) }\n",
  "")
f("call-mute-only-changes", "an unmute is skipped when we think it is so already",
  "    if echo == nil || engineMuted != muted { setEngineMuted(muted) }\n",
  "    if engineMuted != muted { setEngineMuted(muted) }\n")
f("call-mute-early", "the muted caller is heard before the call has ended",
  "    if end { endInEngine(call) }\n    // Like the phone's own calls, the next one starts unmuted. Only once this\n    // one has ended, so a muted caller is never heard for a moment.\n    unmuteWhenIdle()\n",
  "    unmuteWhenIdle()\n    if end { endInEngine(call) }\n")
f("call-mute-sticks", "the next call starts muted",
  "    if engineMuted, !hasCalls, control?.hasLiveCall != true { setEngineMuted(false) }\n",
  "")
f("call-mute-refused", "a mute CallKit refused is taken as shown",
  "      call.kitMuted = !muted\n", "")
f("call-hold-refused", "a hold the engine refused is taken as done",
  "    if !ok { (call.engineHeld, call.kitHeld, call.leftHeld) = before }\n", "    _ = before\n")
f("call-hold-kit-refused", "a hold CallKit refused is taken as shown",
  "      call.kitHeld = !held\n", "")
f("call-merge-refused", "a merge that failed is taken as done",
  "      (mergedCalls, mergeIsShown) = before\n",
  "      _ = before\n")
f("call-audio-early", "the engine gets audio before CallKit gives it",
  "    call.connected = true\n    if call.silent",
  "    call.connected = true\n    audioActivated()\n    if call.silent")
f("call-audio-restart", "a restarted engine takes audio it wasn't given",
  "    if audioActive { control?.audioSessionActivated() }", "    control?.audioSessionActivated()")
f("call-reset-audio", "a reset leaves the engine with the audio",
  "    audioDeactivated()\n    // CallKit never",
  "    // CallKit never")
f("call-reset-late-report", "a report answered after a reset stays on screen",
  "      call.endReason = .failed\n      remove", "      remove")
f("call-stop-waits", "a push waits for an engine that is gone",
  "where call.callId != nil || !restarting {", "where call.callId != nil {")
f("call-stop-drops", "a restart ends a push still waiting for its INVITE",
  "where call.callId != nil || !restarting {", "where true {")
f("call-app-answer-refused", "a call goes on without audio when CallKit won't answer it",
  "guard let self, !accepted, !call.answered, self.has(call) else { return }", "guard let self, !accepted, call.answered, self.has(call) else { return }")
f("call-in-recents", "customers' numbers go to the phone's Recents and iCloud",
  "includesCallsInRecents = false", "includesCallsInRecents = true")

# ---- calls from Recents, Siri and cars

f("system-emergency-skipped", "the emergency rule isn't asked",
  "        return done(.useDialler(emergencyNumber: emergency))\n",
  "        _ = emergency\n")
f("system-emergency-last", "the emergency rule comes after the number check",
  "    let raw = CallCoordinatorHandle(handle ?? \"\")\n",
  "    let raw = CallCoordinatorHandle(handle ?? \"\")\n    if raw.number == nil { return done(.notANumber) }\n")
f("system-engine-refusal", "the engine's own emergency refusal is an error",
  "      outcome = .useDialler(emergencyNumber: call.number)\n", "      outcome = .failed(.emergencyUseDialler)\n")
f("system-waits-long", "a call is placed a minute after it was asked for",
  "systemCallTimeout: TimeInterval = 10", "systemCallTimeout: TimeInterval = 60")
f("system-old-call-placed", "a replaced call is placed as well",
  "    systemCall = nil\n    earlier.cancel?()\n",
  "    systemCall = nil\n")

f = file("CallCoordinatorHandle.swift")
f("system-raw-not-checked", "one reading of the text is left out",
  "forms = [Self.asciiDigits(raw), decoded, address]", "forms = [decoded, address]",
  harmless="decoding never hides a digit, so the decoded text shows whatever this does")
f("system-decoded-not-checked", "one reading of the text is left out",
  "forms = [Self.asciiDigits(raw), decoded, address]", "forms = [Self.asciiDigits(raw), address]")
f("system-address-not-checked", "one reading of the text is left out",
  "forms = [Self.asciiDigits(raw), decoded, address]", "forms = [Self.asciiDigits(raw), decoded]")
f("system-not-decoded", "one reading of the text is left out",
  "raw.removingPercentEncoding ?? raw", "raw")
f("system-other-script", "one reading of the text is left out",
  "let decoded = Self.asciiDigits(raw.removingPercentEncoding ?? raw)", "let decoded = raw.removingPercentEncoding ?? raw")

f = file("CallCoordinatorTypes.swift")
f("call-caller-emergency", "CallKit offers to ring back an emergency number",
  "    if isEmergency(number) {", "    if false {")
f("call-caller-hidden", "a restricted caller isn't private",
  '"private", "withheld", "restricted",', '"private", "withheld",')
f("call-caller-unavailable", "an unavailable caller isn't private",
  '"unknown", "unavailable", "private"', '"unknown", "private"')

f = file("PushCallPayload.swift")
f("push-any-type", "any push is a call",
  "    default: return .notACall\n",
  "    default: return .incomingCall(pushId: pushId, sentAt: nil)\n")

f = file("PushCallToken.swift")
f("token-withdrawn", "a withdrawn token is kept", "public func invalidate() { set(nil) }", "public func invalidate() {}")

# ---- the SIP account

f = file("AccountPlan.swift")
f("account-user-semicolon", "a user name can add parameters", '"._~!$&\'()*+,=-"', '"._~!$&\'()*+,=-;"')
f("account-user-at", "a user name can change the domain", '"._~!$&\'()*+,=-"', '"._~!$&\'()*+,=-@"')
f("account-user-percent", "a user name can hide a line break", '"._~!$&\'()*+,=-"', '"._~!$&\'()*+,=-%"')
f("account-host-semicolon", "a domain can add parameters", '(alphanumerics + ".-")', '(alphanumerics + ".-;")')
f("account-host-colon", "a domain can add a port", '(alphanumerics + ".-")', '(alphanumerics + ".-:")')
f("account-push-semicolon", "a push token can add parameters", '"-_.~:+/&"', '"-_.~:+/&;"')
f("account-push-equals", "a push token can add a value", '"-_.~:+/&"', '"-_.~:+/&="')
f("account-push-bracket", "a push token can close the address", '"-_.~:+/&"', '"-_.~:+/&>"')
f("account-one-good", "one good character is enough",
  "s.unicodeScalars.allSatisfy(allowed.contains)", "s.unicodeScalars.contains(where: allowed.contains)")
f("account-first-good", "only the first character is checked",
  "s.unicodeScalars.allSatisfy(allowed.contains)", "allowed.contains(s.unicodeScalars.first!)")
f("account-empty", "an empty field is allowed", "    !s.isEmpty && s.unicode", "    s.unicode")
f("account-domain-unchecked", "the domain isn't checked",
  "guard Self.isMade(of: Self.hostScalars, sipDomain) else", "guard !sipDomain.isEmpty else")
f("account-push-unchecked", "push values aren't checked",
  "guard isMade(of: pushScalars, value) else", "guard !value.isEmpty else")
f("account-proxy-line-break", "a line break in the proxy is allowed",
  '    guard trimmed.unicodeScalars.allSatisfy({ (" "..."~") ~= $0 }) else { return nil }\n', "")
f("account-proxy-part", "a proxy with something after it is allowed",
  "trimmed.wholeMatch(of: pattern)", "trimmed.prefixMatch(of: pattern)")
f("account-port-range", "port 0 or 70000 is allowed", "(1...65535).contains(port)", "(0...99999).contains(port)")
f("account-plain-tcp", "the account registers without TLS", ';transport=tls"\n    tlsHost', ';transport=tcp"\n    tlsHost')
f("account-to-domain", "REGISTER goes to the tenant's domain",
  'server = "sip:\\(proxy.host)', 'server = "sip:\\(sipDomain)')
f("account-no-route", "calls don't go through the edge",
  "params.setOutboundProxyEnabled(true)", "params.setOutboundProxyEnabled(false)")
f("account-tls-brackets", "the certificate is checked against [address]",
  'proxy.host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))', "proxy.host")
f("account-name-control", "a line break stays in the display name",
  "case .control, .lineSeparator, .paragraphSeparator:", "case .lineSeparator, .paragraphSeparator:")
f("account-name-separators", "Unicode line separators stay in the display name",
  "case .control, .lineSeparator, .paragraphSeparator:", "case .control:")
f("account-error-value", "the error repeats the value",
  '"Bad push parameter: \\(key)"', '"Bad push parameter: \\(key) \\(value)"')
f("account-expiry-floor", "an expiry of 0 unregisters", "max(expiresSeconds, Int64(minExpires))", "expiresSeconds")
f("account-register-first", "a failed register loses the new password",
  "    do {\n      try keep()\n    } catch {\n      onKeepFailed(error)\n    }\n    return try register()\n",
  "    let result = try register()\n    do {\n      try keep()\n    } catch {\n      onKeepFailed(error)\n    }\n    return result\n")

# ---- how a call ended

f = file("Mapping.swift")
f("end-insecure-remote", "an insecure call looks like an ordinary end",
  "case .insecureMedia, .redirected: return .failed", "case .insecureMedia, .redirected: return .remote")
f("end-488", "a refusal for want of SRTP looks like an ordinary end",
  "f.reason == .notAcceptable || code == 488", "f.reason == .notAcceptable")

# ---- the engine: small rules

f = file("EngineHold.swift")
f("engine-hold-music", "liblinphone's sample plays on hold", "    core.holdMusicFile = nil\n", "")

f = file("EngineTones.swift")
f("engine-tones-counter", "the next tone comes while one is still going out", "if let passed, passed < Self.packets, waited", "if let passed, passed < 0, waited")
f("engine-tones-stuck", "with no sound the first key holds up all others", ", waited < Self.longest {\n", ", waited >= 0 {\n")
f("engine-tones-gap", "two equal keys are heard as one", "    after(Self.gap) { $0.next() }\n", "    next()\n")
f("engine-tones-early", "keys pressed before the sound starts are lost", "    case .notYet: after(Self.look) { $0.next() }\n", "    case .notYet: stop()\n")
f("engine-tones-held", "keys come out after a hold", "    case .closed: stop()\n", "    case .closed: after(Self.look) { $0.next() }\n")
f("engine-tones-together", "a second key starts a second run", "    if cancel == nil { after(0) { $0.next() } }\n", "    after(0) { $0.next() }\n")
f("engine-tones-stream", "a new stream stops the tones", "let now = sent(), now >= before else { return nil }", "let now = sent(), now >= before else { return 0 }")
f("engine-tones-pile", "sound that had piled up is taken for the tone",
  "      let before = sent()\n      waiting.removeFirst()\n", "      waiting.removeFirst()\n      let before = sent().map { $0 - 9 }\n")
f("engine-tones-count", "the log counts a tone nobody saw go out", "passed >= Self.packets { confirmed += 1 }", "passed >= 0 { confirmed += 1 }")
f = file("EngineEarlyClose.swift")
f("engine-early-not-said", "a second call's sound unit is made twice",
  "    host.tellLiblinphone(audioActive: false)\n", "")
f("engine-early-kept", "with a session that iOS keeps open, the call is silent for good",
  "$0.wait(Self.closeWait) { $0.takeBack(waited: 0) }", "_ = $0")
f("engine-early-kept-interrupted", "a sound unit is started in an interruption, fails and stays silent",
  "if host.isAudioInterrupted, waited < Self.interruptionWait {", "if false, waited < Self.interruptionWait {")
f("engine-early-interrupted-for-good", "an interruption with no end leaves the call silent",
  "waited: waited + Self.closeWait", "waited: waited")
f("engine-early-late", "after a mobile call an old sound unit is trusted",
  "    if (0..<Self.quickly).contains(took) { return checkSound() }\n", "    if took >= 0 { return checkSound() }\n")
f("engine-early-unchecked", "a silent sound unit isn't noticed",
  "    if (0..<Self.quickly).contains(took) { return checkSound() }\n", "    if (0..<Self.quickly).contains(took) { return }\n")
f("engine-early-one-look", "a hold at the wrong moment ends the check",
  "else { return me.look(since: host.packetsSent) }", "else { return }")
f("engine-early-look-interrupted", "the sound unit is made again in an interruption",
  "let now = host.packetsSent, !host.isAudioInterrupted else", "let now = host.packetsSent else")
f("engine-early-other-call", "another call's packets pass for sound",
  "let before, before.call == now.call, before.count", "let before, before.count")
f("engine-early-always-again", "a sound unit that works is made again",
  "if now.count - before.count < Self.enough {", "if now.count >= before.count {")
f("engine-early-again-silent", "the silent sound unit isn't replaced",
  "    host?.tellLiblinphone(audioActive: true)\n", "")
f("engine-early-looks-on", "it goes on looking for sound after the last call",
  "host.isAudioActive, host.hasLiveCall else { return }", "host.isAudioActive else { return }")
f("engine-early-closed-timer", "a timer from before iOS closed the session runs on",
  "  public func closed() {\n    stopWaiting()\n", "  public func closed() {\n",
  harmless="takeBack and look ask for the session themselves")
f("engine-early-new-core", "a new Core's first call pays for the old one's",
  "    (isEarly, isUnproven) = (false, false)\n", "    isEarly = false\n")
f("engine-early-last-calls", "the next call's sound unit is made twice, for a call long gone",
  "public func callsEnded() { isUnproven = false }", "public func callsEnded() {}")
f("engine-early-word-lost", "the last call ends in the change, and the next one in that session is silent",
  "public func callsEnded() { isUnproven = false }", "public func callsEnded() { forget() }")
f("engine-early-no-session", "liblinphone hears of a session it doesn't have",
  "guard let host, host.isAudioActive, !isEarly else { return }", "guard let host, !isEarly else { return }")

f = file("EngineCalls.swift")
f("engine-early-in-app", "said for an answer in our own app, when iOS may not close the session",
  "if now, fromSystem, takesHeldSound(t, host)", "if now, takesHeldSound(t, host)")
f("engine-early-held-before", "said for a call held long ago",
  "clock().timeIntervalSince(at) < Self.sameTap else", "clock().timeIntervalSince(at) < 1e9 else")
f("engine-early-first-call", "said for a first call", "    return !others.isEmpty\n      && others.allSatisfy", "    return others.allSatisfy")
f("engine-early-third-call", "said when only one of two others was just held",
  "      && others.allSatisfy { other in", "      && others.contains { other in")
f("engine-early-after-session", "liblinphone turns the session off and on before it hears",
  "    if now, fromSystem, takesHeldSound(t, host) { host.sayAudioClosed() }\n    host.prepareAudio()\n",
  "    host.prepareAudio()\n    if now, fromSystem, takesHeldSound(t, host) { host.sayAudioClosed() }\n")

f = file("EngineProximity.swift")
f("engine-proximity-ringing", "the screen goes off while a call rings",
  "[.dialling, .ringing, .connected, .heldByRemote]", "[.incoming, .dialling, .ringing, .connected, .heldByRemote]")

f = file("EngineRefresh.swift")
f("engine-refresh-one-go", "a renewal cut short is never tried again",
  "    due = nil\n    ask()\n    host.renew", "    due = nil\n    host.renew")
f("engine-refresh-old-time", "a failed renewal is asked for at the old time",
  "    due = nil\n    ask()\n    host.renew", "    ask()\n    host.renew")
f("engine-refresh-after-sign-out", "the last account's time outlives a sign-out",
  "    due = nil\n    host?.forgetRefresh()\n", "    host?.forgetRefresh()\n")

f = file("EngineCallerId.swift")
f("engine-caller-id-zero", "+0 passes as E.164", '      && digits.first != UInt8(ascii: "0")\n', "")

f = file("EngineCodecs.swift")
f("engine-codecs-stay-on", "codecs that aren't ours stay on", "turn(on: enabled)", "turn(on: true)")

# ---- the engine: calls nobody asked for (REFER, redirects)

f = file("EngineCalls.swift")
f("engine-unasked-allowed", "a call liblinphone placed by itself counts as ours",
  "if !leg.isIncoming && !placing {", "if !leg.isIncoming && placing {")
f("engine-placing-sticks", "after one call of ours every later one counts as ours",
  "    defer { placing = false }\n", "")
f("engine-unasked-goes-on", "a call nobody asked for isn't ended",
  "    if t.state != .ended { endSoon(t) }\n", "")
f("engine-unasked-sent", "its INVITE goes to the real address first",
  "    if state == .outgoingInit { t.leg.disarm() }\n    if let", "    if let")
f("engine-unasked-shown", "the app and CallKit see a call nobody asked for",
  "    if t.isHidden { return }\n    let call = snapshot(t)",
  "    let call = snapshot(t)")
f("engine-unasked-merged", "a call nobody asked for is offered as connected",
  "$0.state == .connected && !$0.isHidden",
  "$0.state == .connected")
f("engine-redirect-goes-on", "a redirected call isn't ended",
  "    t.intent = .redirected\n    endSoon(t)\n", "    t.intent = .redirected\n")
f("engine-redirect-sent", "a redirected INVITE goes to the new address first",
  "        if state == .outgoingInit { t.leg.disarm() }\n        redirected(t)", "        redirected(t)")
f("engine-redirect-not-refused", "redirects aren't refused in advance",
  "        t.leg.refuseRedirects(true)\n", "        break\n")
f("engine-redirect-early-media", "a redirect liblinphone followed isn't noticed while it rings",
  "      if t.leg.followedRedirect { redirected(t) }\n    case .idle", "      break\n    case .idle")
f("engine-redirect-one-try", "an end that is refused isn't tried again",
  "      t.ending = false\n      self.endSoon(t, after: 1)\n", "")
f("engine-refer-target", "the emergency rule isn't asked for an address",
  "    try refuseEmergency(number)\n    try refuseOutsideTest(number)\n    guard let domain",
  "    try refuseOutsideTest(number)\n    guard let domain")
f("engine-refer-order", "a transfer to an emergency number is told it isn't connected",
  "    try refuseEmergency(number)\n    let t = try tracked", "    let t = try tracked")

# ---- the engine and media security (APP13)

f = file("EngineSrtp.swift")
f("media-suite-weaker", "a suite with a 32-bit tag is offered too",
  'suites = "AES_CM_128_HMAC_SHA1_80"', 'suites = "AES_CM_128_HMAC_SHA1_80,AES_CM_128_HMAC_SHA1_32"')
f("media-suite-name", "a weaker suite has the good one's name in the call log",
  'case 1: return "AES_CM_128_HMAC_SHA1_32"', 'case 1: return "AES_CM_128_HMAC_SHA1_80"')
f("media-suite-unknown", "a suite nobody knows gets a name", "    default: return nil\n", '    default: return "AES_CM_128_HMAC_SHA1_80"\n')

f = file("EngineCalls.swift")
f("media-engine-not-judged", "the engine never asks about a call's media",
  "      if t.enforcer.entered(checked) { return }\n", "")
f("media-engine-shown", "a call that is ending for plain media is still shown",
  "      if t.enforcer.entered(checked) { return }\n", "      _ = t.enforcer.entered(checked)\n")
f("media-engine-place", "a call is placed on a Core that only prefers SRTP",
  "    try requireSrtpOnly(host)\n    // liblinphone would", "    // liblinphone would")
f("media-engine-answer", "a call is answered on a Core that only prefers SRTP",
  "    try requireSrtpOnly(host)\n    if t.answering", "    if t.answering")
f("media-engine-core", "the Core's setting isn't looked at", "    if host.isSrtpOnly { return }\n", "    if host.isRunning { return }\n")
f("media-engine-lock-plain", "plain media shows as encrypted",
  "t.connectedAt != nil && t.leg.encryption == .srtp && host", "t.connectedAt != nil && host")
f("media-engine-lock-signalling", "a call shows as encrypted without TLS",
  "t.leg.encryption == .srtp && host?.signallingIsTls == true", "t.leg.encryption == .srtp")
f("media-engine-lock-early", "a call shows as encrypted before it is up",
  "!ended && t.connectedAt != nil && t.leg.encryption", "!ended && t.leg.encryption")
f("media-engine-reason", "the call ends as if the far end had hung up",
  "      intent = .insecureMedia\n    }\n", "    }\n")
f("media-engine-others", "the other calls end as if the far end had hung up",
  "      for t in owner.calls where t.state != .ended { t.intent = .insecureMedia }\n", "      intent = .insecureMedia\n")
f("media-engine-over-core", "a call liblinphone has ended isn't over yet",
  " || Mapping.callState(leg.state) == .ended\n", "\n")
f("media-engine-over-untracked", "a call that isn't tracked any more is ended again",
  "state == .ended || !owner.calls.contains { $0 === self } ||", "state == .ended ||",
  harmless="the enforcer holds the call weakly, and only the list holds it, so it is gone with it")
f("media-engine-claims", "a refused end is taken as done",
  "func terminate() -> Bool { (try? owner.leave(self)) != nil }", "func terminate() -> Bool { try? owner.leave(self); return true }")
f("media-engine-claims-all", "a refused end of every call is taken as done",
  "return (try? host.terminateAll()) != nil", "try? host.terminateAll(); return true")
f("media-engine-said", "a refused end isn't in the log",
  "      if ending == .terminated { return }\n", "      if ending != .failed { return }\n")
f("media-engine-too-soon", "a good call shows for a moment as not encrypted",
  "t.awaitingMedia = state == .connected && t.leg.encryption != .srtp", "t.awaitingMedia = false")
f("media-engine-always-late", "every call shows a second late",
  "t.awaitingMedia = state == .connected && t.leg.encryption != .srtp", "t.awaitingMedia = state == .connected")
f("media-engine-never-shown", "a call whose media comes late is never shown",
  "      t.awaitingMedia = false\n      self.publish(t)\n", "      t.awaitingMedia = false\n")
f("media-engine-sync-soon", "a late Flutter engine hears of it as not encrypted",
  "!t.isHidden && !t.awaitingMedia { host", "!t.isHidden { host")
f("media-engine-log-once", "the suite is logged again at every state", "      t.suiteLogged = true\n      return\n", "      return\n",
  harmless="at most one line more")
f("media-engine-log-late", "a suite that comes late isn't logged", '      self.log("call \\(t.id) \\(line(t))")\n', "")

# ---- the engine and emergency numbers: where the rule is asked, and what waits behind it

f("engine-emergency-place", "a place where the rule is asked is left out",
  "    try refuseEmergency(number)\n    try refuseOutsideTest(number)\n    try refuseBelowMinimum()\n    let callerId",
  "    try refuseOutsideTest(number)\n    try refuseBelowMinimum()\n    let callerId")
f("engine-emergency-place-order", "another check comes first",
  "    try refuseEmergency(number)\n    try refuseOutsideTest(number)\n    try refuseBelowMinimum()\n    let callerId",
  "    try refuseBelowMinimum()\n    try refuseEmergency(number)\n    try refuseOutsideTest(number)\n    let callerId")
f("engine-emergency-place-list", "another check comes first",
  "    try refuseEmergency(number)\n    try refuseOutsideTest(number)\n    try refuseBelowMinimum()\n    let callerId",
  "    try refuseOutsideTest(number)\n    try refuseEmergency(number)\n    try refuseBelowMinimum()\n    let callerId")
f("engine-emergency-check", "a place where the rule is asked is left out",
  "    try refuseEmergency(number)\n    try refuseOutsideTest(number)\n    try refuseBelowMinimum()\n    // Not started",
  "    try refuseOutsideTest(number)\n    try refuseBelowMinimum()\n    // Not started",
  harmless="place(), callGate() and target() ask as well; the same number each time")
f("engine-emergency-no-error", "the refusal doesn't stop anything",
  "      throw VpEngineError.emergencyUseDialler\n", "")
f("engine-emergency-transfer", "a place where the rule is asked is left out",
  "    try refuseEmergency(number)\n    let t = try tracked", "    let t = try tracked",)
f("engine-emergency-waiting", "a call that waits goes out behind it",
  "    endWaiting(.local)\n    for t in calls where t.answering", "    for t in calls where t.answering")
f("engine-emergency-answer", "an answer that waits goes on behind it",
  "    for t in calls where t.answering { refuseAnswered(t) }\n", "")
f("engine-emergency-steps", "a transfer or merge that waits goes on behind it",
  "    drop { _ in true }\n", "")
f("engine-emergency-resume", "a call on its way back from hold goes live behind it",
  "else { holdAgain(t) }\n    }\n  }\n\n  /// Steps", "\n    }\n  }\n\n  /// Steps")
f("engine-emergency-undo", "a dropped transfer still shows as one", "      step.cancelTimeout?()\n      step.undo()\n", "      step.cancelTimeout?()\n")
f("engine-emergency-drop-timer", "a dropped step is reported as failed later",
  "      step.cancelTimeout?()\n      step.undo()\n", "      step.undo()\n",
  harmless="the timer looks for its step in the list, and it is gone")
f("engine-emergency-line", "an emergency caller gets a line's name in front",
  "guard let line = t.line, !EmergencyNumbers.isEmergency(caller.number) else", "guard let line = t.line else")

f = file("EngineDialler.swift")
f("engine-dialler-pad", "an iPad opens a link it can't call with",
  "isPad ? .explain(cannotCall) : .open($0)", ".open($0)")
f("engine-dialler-phone", "an iPhone explains and doesn't dial",
  "isPad ? .explain(cannotCall) : .open($0)", ".explain(cannotCall + $0.path)")
f("engine-dialler-any", "any number opens the dialler from here",
  'EmergencyNumbers.emergencyNumber(in: number).flatMap { URL(string: "tel:\\($0)") }', 'URL(string: "tel:\\(Rules.dialString(number))")')
f("engine-dialler-as-typed", "the link has the number as it was written",
  'flatMap { URL(string: "tel:\\($0)") }', 'flatMap { _ in URL(string: "tel:\\(Rules.dialString(number))") }')
f("engine-dialler-clears-now", "the dialler waits for our own calls",
  "{ _ = scheduler.after(0, cancel) }", "{ cancel() }")
f("engine-dialler-clears-any", "any number drops the calls that wait",
  "if EmergencyNumbers.isEmergency(number) { _ = scheduler", "if !number.isEmpty { _ = scheduler")
f("engine-dialler-never-clears", "nothing is dropped for the dialler",
  "if EmergencyNumbers.isEmergency(number) { _ = scheduler.after(0, cancel) }", "_ = scheduler")
f("engine-dialler-mac", "a Mac is taken for a phone", "    onMac || model", "    model")
f("engine-dialler-machine", "an iPad that says it is a phone is taken for one",
  ' || machine.hasPrefix("iPad")', "")
f("engine-dialler-model", "an iPad is taken for a phone", 'model.hasPrefix("iPad") || ', "")
f("engine-dialler-late", "the dialler comes up a minute later", "(0...10).contains", "(0...60).contains")
f("engine-dialler-clock-back", "a clock set back opens the dialler", "(0...10).contains", "(-60...10).contains")
f("engine-dialler-words", "a refused microphone isn't explained",
  '    case .microphoneDenied:\n      return (\n        "Let', '    case .microphoneDenied where false:\n      return (\n        "Let')
f("engine-dialler-words-registration", "a phone that isn't connected yet isn't told so",
  '    case .notRegistered: return ("Not connected yet. Try again in a moment.", nil)\n', "")

# ---- a test build's own list

f = file("EngineDialOnly.swift")
f("dial-off", "with no list nothing may be called",
  "guard let allowed else { return true }",
  "guard let allowed else { return false }")
f("dial-empty", "an empty list turns the limit off",
  "guard let list else {",
  "guard let list, !list.isEmpty else {")
f("dial-nothing", "a list that names no number turns the limit off",
  "guard let allowed else { return true }",
  "guard let allowed, !allowed.isEmpty else { return true }")
f("dial-kept-odd", "an entry that isn't a number is kept", ".filter(Rules.isDialable)", "")
f("dial-as-typed", "a number with spaces isn't found", "contains(Rules.dialString(number))", "contains(number)")
f("dial-list-as-typed", "a list with spaces doesn't work",
  "Set(entries.map(Rules.dialString)",
  "Set(entries.map { $0 }")
f("dial-prefix", "a longer number is allowed",
  "allowed.contains(Rules.dialString(number))",
  "allowed.contains(where: Rules.dialString(number).hasPrefix)")

f = file("EngineCalls.swift")
f("dial-place", "a call isn't checked at once",
  "    try refuseOutsideTest(number)\n    try refuseBelowMinimum()\n    let callerId", "    try refuseBelowMinimum()\n    let callerId")
f("dial-check", "a call isn't checked again before it goes out",
  "    try refuseOutsideTest(number)\n    try refuseBelowMinimum()\n    // Not started", "    try refuseBelowMinimum()\n    // Not started",
  harmless="place() and target() ask as well")
f("dial-target", "a transfer or a 302 isn't checked",
  "    try refuseOutsideTest(number)\n    guard let domain", "    guard let domain")
f("dial-never", "the list is never looked at", "    if dialOnly.allows(number) { return }\n", "    if !number.isEmpty { return }\n")
f("dial-log-number", "the refused number is in the log",
  'log("number refused: this test build may not call it")', 'log("number refused: this test build may not call \\(number)")')

# ---- the registration

f = file("EngineRegistration.swift")
f("reg-closed-told", "closing the connection on purpose is told as signed out",
  "    if state == .none && !linkOpen { return nil }\n", "")
f("reg-none-hidden", "an account that is gone isn't told", "if state == .none && !linkOpen", "if state == .none")
f("reg-code-zero", "a failure with no answer has the SIP code 0", "sipCode: code > 0 ? code : nil", "sipCode: code")
f("reg-code-lost", "the SIP code of a refusal is lost", "sipCode: code > 0 ? code : nil", "sipCode: nil")
f("reg-failure-lost", "a refused password looks like any failure",
  "var failure = Mapping.registrationFailure(code: code, reason: reason, phrase: phrase)",
  "var failure = VpRegistrationFailure.unknown")
f("reg-no-account", "without an account the phone may look registered",
  "    guard hasAccount else { return EngineRegistrationEvent(.none) }\n", "")
f("reg-closed-forgets", "in the background the phone looks not registered",
  "    if !linkOpen { return last ?? EngineRegistrationEvent(.progress) }\n", "")
f("reg-closed-last", "the last word is lost while the connection is closed",
  "return last ?? EngineRegistrationEvent(.progress)", "_ = last; return EngineRegistrationEvent(.progress)")
f("reg-no-network", "without a network the phone still looks registered",
  "    if !reachable { return .offline }\n", "")
f("reg-order", "with the connection closed no network looks like a failure",
  "    if !linkOpen { return last ?? EngineRegistrationEvent(.progress) }\n    if !reachable { return .offline }\n",
  "    if !reachable { return .offline }\n    if !linkOpen { return last ?? EngineRegistrationEvent(.progress) }\n")
f("reg-refreshing", "a renewal looks like connecting again",
  "    case .ok, .refreshing: return .ok\n    // With the network there, liblinphone registers on its next turn.\n    case .progress, .none:",
  "    case .ok: return .ok\n    // With the network there, liblinphone registers on its next turn.\n    case .progress, .none, .refreshing:")
f("reg-before-first", "an account that is about to register looks signed out",
  "    case .progress, .none: return EngineRegistrationEvent(.progress)\n",
  "    case .progress: return EngineRegistrationEvent(.progress)\n    case .none: return EngineRegistrationEvent(.none)\n")
f("reg-failed-now", "a failed registration looks like connecting",
  "case .failed: return EngineRegistrationEvent(.failed, failure: .unknown)", "case .failed: return EngineRegistrationEvent(.progress)")
f("reg-leave-same", "the same address un-REGISTERs over the new one",
  "old.lowercased() != new.lowercased()", "!old.isEmpty")
f("reg-leave-case", "another spelling of the address un-REGISTERs over the new one",
  "old.lowercased() != new.lowercased()", "old != new")
f("reg-leave-never", "the last user's calls go on ringing here", "old.lowercased() != new.lowercased()", "false")
f("reg-leave-first", "a first account un-REGISTERs", "guard let old else { return false }", "guard let old else { return true }")
f("reg-wait-signed-out", "a call waits though nobody is signed in", "    signedIn && (last", "    (last")
f("reg-wait-refused", "a call waits for an account that was refused",
  "(last?.state != .failed || canRetry(last?.failure))", "(last?.state != .failed || last?.failure != nil)")
f("reg-wait-network", "a call doesn't wait after a lost network",
  "(last?.state != .failed || canRetry(last?.failure))", "last?.state != .failed")
f("reg-retry-tls", "a TLS failure isn't tried again", "case .network, .timeout, .tls, .unknown: return true\n    case .badCredentials,",
  "case .network, .timeout, .unknown: return true\n    case .tls, .badCredentials,")
f("reg-retry-password", "a refused password is tried again",
  "case .network, .timeout, .tls, .unknown: return true\n    case .badCredentials, .forbidden, nil",
  "case .network, .timeout, .tls, .unknown, .badCredentials: return true\n    case .forbidden, nil")
f("reg-retry-forbidden", "a blocked account is tried again",
  "case .network, .timeout, .tls, .unknown: return true\n    case .badCredentials, .forbidden, nil",
  "case .network, .timeout, .tls, .unknown, .forbidden: return true\n    case .badCredentials, nil")
f("reg-offline-reason", "no network doesn't say so", ".failed, failure: .network)", ".failed, failure: .unknown)")

f = file("EngineRefresh.swift")
f("reg-refresh-gap", "the renewal is asked for at the expiry", "max(expires, 0)) / 2", "max(expires, 0))")
f("reg-refresh-daily", "a 30 day contact is renewed once in 15 days", "longestGap: TimeInterval = 86_400", "longestGap: TimeInterval = 8_640_000")
f("reg-refresh-negative", "a negative expiry asks for a time that has gone", "max(expires, 0)", "expires",
  harmless="ask() never asks for a time before now")
f("reg-refresh-not-asked", "a registration in the background asks for no renewal", "    if !inFront { ask() }\n", "")
f("reg-refresh-background", "going to the background asks for no renewal", "func enteredBackground() { ask() }", "func enteredBackground() {}")
f("reg-refresh-nobody", "a renewal is asked for with nobody signed in",
  "guard let host, host.hasStoredAccount else { return }", "guard let host else { return }")
f("reg-refresh-past", "a renewal is asked for a time that has gone", "notBefore: max(now, due ??", "notBefore: (due ??")
f("reg-refresh-retry", "a failed renewal is tried again after four hours", "retryAfter: TimeInterval = 900", "retryAfter: TimeInterval = 14_400")

f = file("EngineAccountRecord.swift")
f("reg-token-same", "the same push token registers again", "let old = pushPrid, old != token else", "pushPrid != nil else")
f("reg-token-no-push", "an account without push gets a token", "guard pushProvider != nil, pushParam != nil, let", "guard let")
f("reg-token-lost", "the new push token isn't kept", "    new.pushPrid = token\n", "    new.pushPrid = nil\n")
f("reg-printed", "printing an account shows its password",
  "Mirror(self, children: [:])", 'Mirror(self, children: ["password": password])')
f("reg-described", "describing an account shows its password",
  '"EngineAccountRecord(\\(authUsername)@\\(domain))"', '"EngineAccountRecord(\\(authUsername):\\(password)@\\(domain))"')

f = file("EngineCalls.swift")
f("reg-call-no-wait", "a call made as the app opens is refused",
  "    if waits, let id = try wait(number, callerId) { return id }\n", "")
f("reg-call-wait-refused", "a call waits for an account that won't come", "host.registrationMayCome, !hasLiveCall else", "!hasLiveCall else")
f("reg-call-wait-second", "a second call waits behind the first", "host.registrationMayCome, !hasLiveCall else", "host.registrationMayCome else")
f("reg-call-wait-microphone", "a call waits though it can't be made",
  "    guard host.microphoneGranted else { throw VpEngineError.microphoneDenied }\n    guard Rules", "    guard Rules")
f("reg-call-wait-number", "a call to no number waits",
  '    guard Rules.isDialable(Rules.dialString(number)) else { throw VpEngineError.invalidState("Not a dialable number") }\n    let w', "    let w")
f("reg-call-wait-long", "a call goes out a minute after the tap",
  "registrationWait: TimeInterval = 10", "registrationWait: TimeInterval = 60")
f("reg-call-wait-for-ever", "a call that waits never ends",
  "      self.endWaiting(.networkLost, .notRegistered)\n    }\n    log", "      _ = self\n    }\n    log")
f("reg-call-not-hurried", "nothing hurries the registration", "    host.callWaiting()\n    return w.id\n", "    return w.id\n")
f("reg-call-twice", "registered twice in a row asks CallKit twice",
  "self.waiting === w, w.askedCallKit == nil else { return }\n      if state", "self.waiting === w else { return }\n      if state")
f("reg-call-inside", "a call is placed from inside liblinphone's callback",
  "guard let w = waiting, w.askedCallKit == nil, state == .ok || (state == .failed && canRetry) else { return }\n",
  "guard let w = waiting, w.askedCallKit == nil, state == .ok || (state == .failed && canRetry) else { return }\n"
  "    if state == .ok { return dialWaiting(w) }\n")
f("reg-call-refused-again", "a refused account is asked again", "state == .ok || (state == .failed && canRetry) else", "state == .ok || state == .failed else")
f("reg-call-stale", "a call goes out long after the app was suspended",
  "    if clock().timeIntervalSince(w.startedAt) > Self.registrationWait { return endWaiting(.networkLost, .notRegistered) }\n", "")
f("reg-call-gone-again", "a call goes on though the registration has gone again",
  "guard let host, canDial(host) else { return }\n    // The app", "guard host != nil else { return }\n    // The app")
f("reg-call-old-timer", "the wait for the registration ends a call CallKit has",
  "    w.cancelTimeout?()\n    w.cancelTimeout = nil\n    do {\n", "    do {\n",
)
f("reg-call-unchecked", "a call that waited isn't checked again",
  "      if reporting == nil { return try send(w) }\n      try check(w.number)\n", "      if reporting == nil { return try send(w) }\n",
  harmless="startCall() checks everything again before the INVITE")

# ---- the engine's connection

f = file("EngineLink.swift")
f("link-close-late", "the connection outlives the time iOS gives", "closeAfter: TimeInterval = 5", "closeAfter: TimeInterval = 50")
f("link-busy-long", "a REGISTER that hangs keeps the connection open", "busyLimit: TimeInterval = 20", "busyLimit: TimeInterval = 200")
f("link-invite-long", "a push that brings nothing outlives the time iOS gives", "inviteWithin: TimeInterval = 25", "inviteWithin: TimeInterval = 40")
f("link-renew-long", "a renewal outlives the time iOS gives", "renewWithin: TimeInterval = 20", "renewWithin: TimeInterval = 40")
f("link-retry-late", "a failed REGISTER waits 5 s after a push", "retryAfter: TimeInterval = 1", "retryAfter: TimeInterval = 5")
f("link-retry-few", "a failed REGISTER is tried once more only", "maxRetries = 3", "maxRetries = 1")
f("link-trusts-old", "a connection that slept with the app is trusted",
  "      } else if suspendedOpen, !hasLiveCall {\n", "      } else if suspendedOpen, false {\n")
f("link-front-call", "coming to the front cuts the connection under a call",
  "      } else if suspendedOpen, !hasLiveCall {\n", "      } else if suspendedOpen {\n",
  harmless="with a call up nothing is planned to close, so nothing was overdue")
f("link-front-always", "every return to the app reconnects", "timeIntervalSince($0.due) > 2 }", "timeIntervalSince($0.due) > -100 }")
f("link-front-closed", "the phone stays unregistered in front",
  "        if refusedAt == nil { open() }\n",
  "        _ = refusedAt\n")
f("link-expired-open", "iOS suspends the app with the connection open",
  '    if running, isOpen, !inFront, !hasLiveCall { close("background time is up") }\n', "")
f("link-expired-call", "a call loses its connection when the time is up",
  'if running, isOpen, !inFront, !hasLiveCall { close("background', 'if running, isOpen, !inFront { close("background')
f("link-expired-asks", "time is asked for again when iOS took it back", "    timeIsUp = true\n", "")
f("link-expired-for-ever", "a push gets no time after it once ran out",
  "  public func push() {\n    timeIsUp = false\n", "  public func push() {\n")
f("link-expired-front", "coming to the front gives no time back", "    inFront = true\n    timeIsUp = false\n", "    inFront = true\n")
f("link-expired-renew", "a renewal gets no time after it once ran out",
  "Bool) -> Void) {\n    timeIsUp = false\n", "Bool) -> Void) {\n")
f("link-expired-task", "a background task never hears that the time is up",
  '    endWake()\n    cancelClosing()\n    updateAwake()\n  }\n\n  // MARK: Calls and', '    cancelClosing()\n    updateAwake()\n  }\n\n  // MARK: Calls and')
f("link-use-closed", "a REGISTER goes nowhere", "    guard running, refusedAt == nil else { return }\n    if !isOpen { open() }\n    planClosing()\n", "    guard running, refusedAt == nil else { return }\n    planClosing()\n")
f("link-use-stays", "a call from Siri leaves the connection open", "    guard running, refusedAt == nil else { return }\n    if !isOpen { open() }\n    planClosing()\n", "    guard running, refusedAt == nil else { return }\n    if !isOpen { open() }\n")
f("link-push-second", "a second push only waits", "      case .ok: host?.refreshRegistration()\n", "      case .ok: break\n")
f("link-push-second-time", "a second push has only the rest of the first's time",
  "      w.retries = 0\n      startIdleTimer()\n", "      w.retries = 0\n")
f("link-push-second-retries", "a second push has only the rest of the first's tries",
  "      w.retries = 0\n      startIdleTimer()\n", "      startIdleTimer()\n")
f("link-push-over-renewal", "a renewal closes the connection a push needs", "      w.forPush = true\n", "")
f("link-push-failed", "a push after a failed try waits for nothing",
  '        if hasLiveCall { host?.refreshRegistration() } else { reconnect("push after a failed try") }\n', "        break\n")
f("link-push-failed-call", "a push cuts the connection under a call",
  'if hasLiveCall { host?.refreshRegistration() } else { reconnect("push after a failed try") }', 'reconnect("push after a failed try")')
f("link-push-call", "a push reconnects under a call", "    } else if inFront || hasLiveCall {\n      host?.refresh", "    } else if inFront {\n      host?.refresh")
f("link-push-front", "a push reconnects in front", "    } else if inFront || hasLiveCall {\n      host?.refresh", "    } else if hasLiveCall {\n      host?.refresh")
f("link-push-old-link", "a push trusts a connection that may be dead", "    } else {\n      reconnect(why)\n    }\n", "    } else {\n      host?.refreshRegistration()\n    }\n")
f("link-push-no-core", "a push doesn't start the Core",
  "if !running || host?.hasAccount != true {", "if false {")
f("link-push-core-closed", "a Core brought up for a push stays off the network",
  "        return\n      }\n      if !isOpen { open() }\n", "        return\n      }\n")
f("link-push-no-account", "a push with nobody signed in holds the time iOS gives",
  'no account to register")\n        endWake()\n', 'no account to register")\n')
f("link-renew-front", "a renewal in front closes the connection", "if inFront || hasLiveCall { return done(", "if hasLiveCall { return done(")
f("link-renew-call", "a renewal closes the connection under a call", "if inFront || hasLiveCall { return done(", "if inFront { return done(")
f("link-renew-joins", "a renewal beside a push is lost", "      w.renewal = done\n      return\n", "      return\n")
f("link-renew-first", "the first of two renewals never hears", "      w.renewal?(false)\n", "")
f("link-renew-inside", "a renewal closes the connection inside liblinphone's callback",
  "      _ = scheduler.after(0) { [weak self, weak w] in\n        if let self, let w { self.renewed(w, state == .ok) }\n      }\n      return\n",
  "      self.renewed(w, state == .ok)\n      return\n")
f("link-renew-gives-up", "a renewal gives up at the first failure", "!(canRetry && w.retries < Self.maxRetries)", "!w.forPush")
f("link-renew-open", "a renewal leaves the connection open",
  '      if running, isOpen, !inFront, !hasLiveCall { close(registered ? "renewed" : "not renewed") }\n', "")
f("link-renew-came-front", "a renewal closes the connection the user now looks at",
  'if running, isOpen, !inFront, !hasLiveCall { close(registered', 'if running, isOpen, !hasLiveCall { close(registered')
f("link-renew-came-call", "a renewal closes the connection a call now has",
  'if running, isOpen, !inFront, !hasLiveCall { close(registered', 'if running, isOpen, !inFront { close(registered')
f("link-renew-silent", "a renewal's task never hears", "    done(registered)\n  }\n\n  // MARK: -\n", "    _ = done\n  }\n\n  // MARK: -\n")
f("link-waiting-closed", "a call that waits doesn't open the connection",
  "    if !isOpen {\n      open()\n    } else if canRetry",
  "    if !isOpen {\n      return\n    } else if canRetry")
f("link-waiting-refused", "a refused password is tried again for a call",
  "} else if canRetry, !retryPending, host",
  "} else if !retryPending, host")
f("link-waiting-again", "a call registers over a REGISTER on its way",
  "canRetry, !retryPending, host?.registrationState == .failed {",
  "canRetry, !retryPending {")
f("link-arrived", "the wake's timer closes the connection under a call",
  "    endWake(registered: host?.registrationState == .ok)\n", "")
f("link-arrived-renewal", "a renewal that a call cut short is told as failed",
  "endWake(registered: host?.registrationState == .ok)", "endWake()")
f("link-calls-over", "the connection stays open after a call in the background",
  "if hasLiveCall { cancelClosing() } else { planClosing() }", "if hasLiveCall { cancelClosing() }")
f("link-calls-start", "a call's connection is closed as planned before it",
  "if hasLiveCall { cancelClosing() } else { planClosing() }", "if !hasLiveCall { planClosing() }",
  harmless="closeIfIdle() looks for a call again")
f("link-retry-password", "a refused password is tried again after a push",
  "guard state == .failed, canRetry, w.retries < Self.maxRetries else { return }", "guard state == .failed, w.retries < Self.maxRetries else { return }")
f("link-retry-registered", "a retry throws away a registration that worked",
  "self.wake === w, self.isOpen, self.host?.registrationState == .failed else", "self.wake === w, self.isOpen else")
f("link-retry-call", "a retry cuts the connection under a call",
  'if self.hasLiveCall { self.host?.refreshRegistration() } else { self.reconnect("try \\(w.retries + 1)") }', 'self.reconnect("try \\(w.retries + 1)")')
f("link-close-order", "closing on purpose is taken for a lost network",
  '    isOpen = false\n    host?.log("connection closed: \\(why)")\n    host?.closeLink()\n', '    host?.log("connection closed: \\(why)")\n    host?.closeLink()\n    isOpen = false\n')
f("link-plan-front", "the connection is closed in front", "guard running, isOpen, !inFront, wake == nil, !hasLiveCall else { return }\n    schedule", "guard running, isOpen, wake == nil, !hasLiveCall else { return }\n    schedule",
  harmless="closeIfIdle() looks again, and in front nothing is held awake for it")
f("link-plan-wake", "the connection is closed while a push waits", "guard running, isOpen, !inFront, wake == nil, !hasLiveCall else { return updateAwake() }", "guard running, isOpen, !inFront, !hasLiveCall else { return updateAwake() }",
  harmless="start() cancels the plan, and none is made while a push waits")
f("link-idle-call", "the connection is closed under a call", "guard running, isOpen, !inFront, wake == nil, !hasLiveCall else { return updateAwake() }", "guard running, isOpen, !inFront, wake == nil else { return updateAwake() }")
f("link-busy-cut", "a REGISTER on its way is cut off",
  "host.isUnregistering || host.registrationState == .progress || host.registrationState == .refreshing", "host.isUnregistering")
f("link-busy-refresh", "a renewal on its way is cut off", " || host.registrationState == .refreshing\n", "\n")
f("link-busy-leaving", "an un-REGISTER on its way is cut off", "return host.isUnregistering || host", "return host")
f("link-busy-restart", "each look at a busy connection starts the limit again",
  "      schedule(since: planned.since, in: 1)\n", "      schedule(since: clock(), in: 1)\n")
f("link-idle-front", "the app in front is cut off when no call came",
  "if self.running, self.isOpen, !self.inFront, !self.hasLiveCall { self.close(why) }", "if self.running, self.isOpen, !self.hasLiveCall { self.close(why) }")
f("link-idle-open", "the connection stays open when no call came",
  "      if self.running, self.isOpen, !self.inFront, !self.hasLiveCall { self.close(why) }\n", "")
f("link-awake-call", "a ringing call has no background time", "(wake != nil || closing != nil || (running && hasLiveCall))", "(wake != nil || closing != nil)")
f("link-awake-wake", "a push has no background time", "(wake != nil || closing != nil || (running && hasLiveCall))", "(closing != nil || (running && hasLiveCall))")
f("link-awake-closing", "the app is suspended before it has closed", "(wake != nil || closing != nil || (running && hasLiveCall))", "(wake != nil || (running && hasLiveCall))")
f("link-awake-repeat", "background time is asked for again and again", "    guard want != awake else { return }\n", "")
f("link-stopped-awake", "a stopped engine keeps the phone awake", "    isStopped = false\n    cancelClosing()\n    endWake()\n", "    isStopped = false\n    cancelClosing()\n")

# ---- hold

f = file("EngineHold.swift")
f("hold-play-file", "a file is played in place of the microphone", "    core.playFile = nil\n", "")
f("hold-music-said", "music that is still set isn't noticed", '(core.holdMusicFile ?? "").isEmpty && (core', '(core')
f("hold-play-said", "a file that is still set isn't noticed", '.isEmpty && (core.playFile ?? "").isEmpty', ".isEmpty")
f("hold-idle-asked", "a call whose hold isn't answered counts as settled", "wanted == nil && asked == nil", "wanted == nil")
f("hold-idle-wanted", "a call whose hold isn't sent counts as settled", "wanted == nil && asked == nil", "asked == nil")
f("hold-refusal-missed", "a refused hold is asked for again and again", "      if asked != held {\n", "      if asked != held, wanted == nil {\n")
f("hold-refusal-mind", "a refusal the user no longer cares about is told as a failure",
  "let stillWanted = wanted == asked", "let stillWanted = true")
f("hold-refusal-sticks", "a refused hold is asked for again and again",
  "        wanted = nil\n        return .refused", "        return .refused")
f("hold-asked-sticks", "one answer counts for two changes", "      self.asked = nil\n", "")
f("hold-done-sticks", "a hold that is done is still wanted", "      self.wanted = nil\n      return .nothing\n", "      return .nothing\n")
f("hold-flipped", "resume holds and hold resumes", "return wanted ? .pause : .resume", "return wanted ? .resume : .pause")
f("hold-remote", "with the far end's hold nothing more is asked", "    case .streamsRunning, .pausedByRemote: return false\n", "    case .streamsRunning: return false\n")
f("hold-busy-connected", "a call that has only just been answered is held", "case .connected, .pausing, .resuming,", "case .pausing, .resuming,")
f("hold-busy-pausing", "a call is transferred while its hold is on its way", "case .connected, .pausing, .resuming,", "case .connected, .resuming,")
f("hold-busy-resuming", "a call is transferred while its resume is on its way", "case .connected, .pausing, .resuming,", "case .connected, .pausing,")
f("hold-busy-updating", "a call is transferred while an offer is on its way", ".resuming, .updating, .updatedByRemote: return true", ".resuming, .updatedByRemote: return true")
f("hold-busy-updated", "a call is transferred while the far end's offer is answered", ".resuming, .updating, .updatedByRemote: return true", ".resuming, .updating: return true")

f = file("EngineCalls.swift")
f("hold-ringing", "a call that isn't up can be held",
  "    guard t.state == .connected || t.state == .heldByRemote || t.state == .heldByMe else {\n", "    guard t.state != .ended else {\n")
f("hold-remote-held", "a call the far end holds can't be held", "t.state == .connected || t.state == .heldByRemote || t.state == .heldByMe else", "t.state == .connected || t.state == .heldByMe else")
f("hold-merge-waits", "a merge that waits takes a held call live",
  "      steps.removeAll { $0 === step }\n      step.cancelTimeout?()\n      fail(step)\n", "      _ = step\n")
f("hold-heard", "a held caller hears us until the far end answers",
  "    mute(t, true)\n    t.hold.want(true)\n    let held", "    t.hold.want(true)\n    let held")
f("hold-over-resume", "a hold tapped after a resume is lost", "t.state == .heldByMe, t.hold.wanted != false { return }", "t.state == .heldByMe { return }")
f("hold-repeated", "a call on hold is asked to hold again",
  "    if t.leg.state == .paused || t.leg.state == .pausing, t.state == .heldByMe, t.hold.wanted != false { return }\n", "")
f("hold-merge-left", "a merge can't be held", "        if t.leg.merged == .joined { try self.host?.leaveMerge(t.leg) }\n", "")
f("hold-merge-left-twice", "a merge that is on hold is left again", "if t.leg.merged == .joined { try self.host?.leaveMerge", "if t.leg.merged != .none { try self.host?.leaveMerge")
f("hold-merge-said", "CallKit shows a merge on hold as live",  "        held.forEach(self.stayedOnHold)\n", "        _ = held\n")
f("hold-stayed-said", "CallKit shows a call that stayed on hold as live", "    if held { stayedOnHold(t) }\n", "    _ = held\n")
f("hold-resume-any", "a call that isn't on hold can be resumed", 'guard t.state == .heldByMe else { throw VpEngineError.invalidState("Call is not on hold") }', "guard t.state != .ended else { return }")
f("hold-resume-merge", "a resume tapped after merge holds the other call",
  "      merge.resumed = t\n      return\n", "      merge.resumed = t\n")
f("hold-resume-rejoin", "a merge can't be resumed", "        try self.host?.rejoinMerge(t.leg)\n", "")
f("hold-resume-others", "one of the merged calls stays on hold", "other.leg.merged == .joined && other.leg.state == .paused {", "false {")
f("hold-resume-joined", "a merged call that is live is resumed", "      if t.leg.state != .paused { return }\n", "")
f("hold-resume-twice", "a second tap on resume asks again", "    if t.hold.wanted == false { return }\n", "")
f("hold-resume-both", "two calls are live at once", "    keepOthersHeld(t)\n    // Back to this one", "    // Back to this one")
f("hold-dial-both", "a call on its way back takes the sound from a new one", "    keepOthersHeld(nil)\n", "")
f("hold-answer-both", "a call on its way back takes the sound from an answered one", "    keepOthersHeld(t)\n    endUnanswered()\n", "    endUnanswered()\n")
f("hold-others-heard", "a call that must stay on hold is heard", "      mute(other, true)\n      other.hold.want(true)\n", "      other.hold.want(true)\n")
f("hold-no-timeout", "a resume nobody answers hangs for ever", "    startHoldTimeout(t)\n    if callbackDepth", "    if callbackDepth")
f("hold-long-timeout", "a resume nobody answers hangs for a minute", "answerWait: TimeInterval = 10", "answerWait: TimeInterval = 60")
f("hold-inside", "liblinphone is asked from inside its own callback",
  "    if callbackDepth > 0 {\n      settleSoon()\n    } else {\n      try attempt(failure) { try settleHold(t) }\n    }\n", "    try attempt(failure) { try settleHold(t) }\n")
f("hold-merge-gone", "the call left from a merge on hold goes live by itself",
  "          t.insists = true\n          holdAgain(t)\n", "          t.insists = true\n")
f("hold-merge-gone-insists", "a hold refused behind liblinphone's own isn't asked again", "          t.insists = true\n", "")
f("hold-merge-busy", "a hold is taken from the middle of a merge", "    if merging { return }\n", "",
  harmless="a merge that fails half way leaves its call on hold either way (LinphoneEngine.merge)")
f("hold-merge-forgets", "a merge that is live again counts as held", "case .joined: t.heldInMerge = t.keptOnHold", "case .joined: break")
f("hold-settled-heard", "a call that is live again can't be heard by the far end", "      if t.leg.state != .paused { mute(t, false) }\n", "")
f("hold-settled-early", "a held caller hears us", "      if t.leg.state != .paused { mute(t, false) }\n", "      mute(t, false)\n")
f("hold-refused-muted", "a refused hold leaves the microphone off",
  "        holdIsSettled(t)\n        mute(t, false)\n        throw error\n", "        holdIsSettled(t)\n        throw error\n")
f("hold-resume-busy", "a resume is asked for while the other call can't be held",
  "EngineHoldPlan.isBusy($0.leg.state) && $0.leg.state != .pausing }) {\n        return\n", "EngineHoldPlan.isBusy($0.leg.state) && false }) {\n        return\n")
f("hold-resume-muted", "a call that is back can't be heard by the far end", "      t.hold.ask(false)\n      mute(t, false)\n", "      t.hold.ask(false)\n")
f("hold-resume-refused-heard", "a refused resume leaves the microphone on",
  "        mute(t, true)\n        holdIsSettled(t)\n        throw error\n", "        holdIsSettled(t)\n        throw error\n")
f("hold-far-refused-heard", "a resume the far end refuses leaves the microphone on",
  "if hold { soundIsBack(t) } else { mute(t, true) }", "if hold { soundIsBack(t) }")
f("hold-far-refused-silent", "a hold the far end refuses leaves the call without sound",
  "if hold { soundIsBack(t) } else { mute(t, true) }", "if !hold { mute(t, true) }")
f("hold-far-refused-unsaid", "a hold the far end refuses isn't said", "      if stillWanted, !t.keptOnHold { failed(t, hold ? .hold : .resume) }\n", "      _ = stillWanted\n")
f("hold-far-refused-wrong", "a refused resume is told as a refused hold", "failed(t, hold ? .hold : .resume)", "failed(t, .hold)")
f("hold-back-muted", "a call whose hold was refused can't be heard", "    if t.keptOnHold { return }\n    mute(t, false)\n    do {\n      try t.leg.restoreSound", "    if t.keptOnHold { return }\n    do {\n      try t.leg.restoreSound")
f("hold-timeout-hold", "a hold nobody answers is given up", "    guard t.hold.wanted == false else {\n      return log", "    guard t.hold.wanted == false || true else {\n      return log")
f("hold-timeout-heard", "an answer to a resume that comes late goes live unseen",
  "    mute(t, true)\n    t.hold.want(true)\n    log(\"call \\(t.id): no answer to the resume", "    t.hold.want(true)\n    log(\"call \\(t.id): no answer to the resume")
f("hold-timeout-live", "a resume nobody answered goes live later",
  "    mute(t, true)\n    t.hold.want(true)\n    log(\"call \\(t.id): no answer to the resume", "    mute(t, true)\n    log(\"call \\(t.id): no answer to the resume")
f("hold-timeout-unsaid", "a resume nobody answers isn't said", "    failed(t, .resume)\n    refresh(t)\n    settleSoon()\n", "    refresh(t)\n    settleSoon()\n")
f("hold-merge-quiet", "a resume that failed is said twice", "      return log(\"call \\(t.id): \\(command) failed, and a merge waits\")\n", "      log(\"call \\(t.id): \\(command) failed, and a merge waits\")\n")
f("hold-shown-early", "a call shows as live before its sound runs", "    case .resuming: return .heldByMe\n", "    case .resuming: return .connected\n")
f("hold-shown-late", "a hold shows only when the far end has answered", "merged == .left || (merged == .none && t.hold.wanted == true) { return .heldByMe }", "merged == .left { return .heldByMe }")
f("hold-shown-merge", "a merge on hold shows as live", "|| merged == .left || (merged == .none", "|| (merged == .none")
f("hold-shown-offer", "a far end's offer shows a held call as live", "Self.up.contains(t.state) || t.state == .heldByRemote ? t.state : state", "state")
f("hold-adopt", "a hold of liblinphone's own leaves the microphone on",
  "    if t.hold.wanted == nil {\n      mute(t, true)\n      t.hold.want(true)\n    }\n", "    if t.hold.wanted == nil {\n      t.hold.want(true)\n    }\n")
f("hold-adopt-want", "a hold of liblinphone's own isn't tracked",
  "    if t.hold.wanted == nil {\n      mute(t, true)\n      t.hold.want(true)\n    }\n", "    if t.hold.wanted == nil {\n      mute(t, true)\n    }\n")
f("hold-adopt-merge", "a merge's own hold is taken for the user's", "    if t.leg.merged != .none { return }\n    guard state == .pausing", "    guard state == .pausing")
f("hold-comes-back", "a merged call that stays on hold isn't said",
  "        failed(t, .resume)\n        stayedOnHold(t)\n", "        stayedOnHold(t)\n")
f("hold-comes-back-shown", "CallKit shows a merged call that stays on hold as live",
  "        failed(t, .resume)\n        stayedOnHold(t)\n", "        failed(t, .resume)\n")
f("hold-early-lost", "a hold of iOS's before the call is up is lost",
  "      t.holdsWhenUp = held\n      mute(t, held)\n", "      mute(t, held)\n")
f("hold-early-heard", "a call iOS held before it is up is heard", "      t.holdsWhenUp = held\n      mute(t, held)\n", "      t.holdsWhenUp = held\n")
f("hold-early-again", "a call iOS held before it is up stays held for ever", "      t.holdsWhenUp = false\n      holdAgain(t)\n", "      holdAgain(t)\n")
f("hold-transferring", "a resume during a transfer claims to be done",
  '    if t.state == .transferring { throw VpEngineError.invalidState("Call is being transferred") }\n', "")
f("hold-kit-echo", "CallKit's resume of a live call is an error", "    if t.state == .heldByMe { try resume(callId) }\n", "    try resume(callId)\n")
f("hold-told-want", "CallKit isn't told of a resume before it is through", "call.state == .heldByMe && t.hold.wanted != false", "call.state == .heldByMe")
f("hold-told-transfer", "CallKit shows a held call as live while it is transferred", "call.state == .transferring ? t.saidHeld : call.state", "call.state == .transferring ? false : call.state")
f("hold-told-again", "CallKit is told of the same hold at every state", "    if held != t.saidHeld, !isMerging {\n", "    if held || held != t.saidHeld, !isMerging {\n")

# ---- PushKit's token

f = file("PushCallRegistration.swift")
f("token-not-asked", "a launch doesn't ask for pushes", "    registry.registerForCalls()\n    if signedIn { nowSignedIn() }\n", "    if signedIn { nowSignedIn() }\n")
f("token-launch-only-signed-in", "a signed-out launch doesn't ask", "    registry.registerForCalls()\n    if signedIn { nowSignedIn() }\n", "    if signedIn {\n      registry.registerForCalls()\n      nowSignedIn()\n    }\n")
f("token-launch-silent", "a signed-in launch with no token is never said", "    if signedIn { nowSignedIn() }\n", "")
f("token-sign-in-silent", "a sign-in with no token is never said", '    nowSignedIn()\n    askAgain("registering")\n', '    askAgain("registering")\n')
f("token-sign-in", "a sign-in doesn't ask again", '    askAgain("registering")\n', "")
f("token-wanted", "the app asking for the token asks nobody", '{ askAgain("the app asked for it") }', "{}")
f("token-opened", "opening the app doesn't ask again", '{ askAgain("the app opened") }', "{}")
f("token-signed-out-note", "a signed-out phone is said to miss calls", "    isSignedIn = false\n    missingSince = nil\n", "    isSignedIn = false\n")
f("token-signed-out-later", "a token withdrawn after a sign-out is said to miss calls", "    isSignedIn = false\n    missingSince = nil\n", "    missingSince = nil\n")
f("token-empty", "an empty token replaces a good one", "    guard !data.isEmpty else { return }\n", "")
f("token-log", "a token's arrival is logged at every launch", 'if token.current == nil { log("VoIP token received") }', 'log("VoIP token received")')
f("token-old-back", "a token iOS gave again isn't taken from the cache", "    withdrawn = nil\n    latest = data\n", "    latest = data\n",
  harmless="dead: invalidated() sets it again before the cache is asked, as `latest` is never nil after a token")
f("token-cache", "a withdrawn token comes back from PushKit's cache", "    if data != withdrawn { received(data) }\n", "    received(data)\n")
f("token-which-withdrawn", "a withdrawn token isn't remembered", "    latest = data\n    missingSince", "    missingSince")
f("token-still-missing", "a token that came is still said to be missing", "    missingSince = nil\n    token.update(data)\n", "    token.update(data)\n")
f("token-not-passed", "the token isn't passed on", "    token.update(data)\n", "    _ = token\n")
f("token-withdrawn-kept", "a withdrawn token is still given to the platform", "    token.invalidate()\n", "")
f("token-withdrawn-twice", "withdrawn twice, it comes back from the cache", "withdrawn = latest ?? withdrawn", "withdrawn = latest")
f("token-withdrawn-latest", "a token withdrawn long ago is taken for the last", "    latest = nil\n    token.invalidate", "    token.invalidate",
  harmless="received() replaces it before it is read again, and until then both are the same token")
f("token-withdrawn-silent", "a token withdrawn while signed in is never said to be missing", "    if isSignedIn { nowSignedIn() }\n", "")
f("token-withdrawn-any", "a token withdrawn while signed out is said to be missing", "    if isSignedIn { nowSignedIn() }\n", "    nowSignedIn()\n")
f("token-due-soon", "support hears of a token that is only slow", "tokenDue: TimeInterval = 180", "tokenDue: TimeInterval = 60")
f("token-due-late", "support hears of a missing token after an hour", "tokenDue: TimeInterval = 180", "tokenDue: TimeInterval = 3600")
f("token-missing-again", "each sign-in starts the wait for a token again", "if token.current == nil, missingSince == nil {", "if token.current == nil {")
f("token-missing-has", "a phone with a token is said to miss calls", "if token.current == nil, missingSince == nil {", "if missingSince == nil {")
f("token-ask-always", "PushKit is asked though there is a token", "    guard token.current == nil else { return }\n", "")

f = file("PushCallToken.swift")
f("token-same-told", "the same token is sent to the platform at every launch", "    guard token != current else { return }\n", "")
f("token-empty-told", "an empty token is taken for one", "token.isEmpty ? nil : Self.hex(token)", "Self.hex(token)")
f("token-hex", "the token is written the wrong way round",
  "digits[Int(byte >> 4)])\n      out.append(digits[Int(byte & 0x0f)])", "digits[Int(byte & 0x0f)])\n      out.append(digits[Int(byte >> 4)])")

# ---- how old a push is

f = file("PushCallClock.swift")
f("push-old-short", "a push that was slow doesn't ring", "tooOld: TimeInterval = 60", "tooOld: TimeInterval = 5")
f("push-old-long", "a push ten minutes old rings", "tooOld: TimeInterval = 60", "tooOld: TimeInterval = 600")
f("push-clock-journey", "a push's own journey is taken for a wrong clock", "worthLearning: TimeInterval = 30", "worthLearning: TimeInterval = 0")
f("push-clock-never", "a clock two minutes wrong is never learnt", "worthLearning: TimeInterval = 30", "worthLearning: TimeInterval = 300")
f("push-clock-ignored", "what was learnt isn't used", "return age - ahead > Self.tooOld", "return age > Self.tooOld")
f("push-clock-sign", "a fast clock makes pushes older still", "return age - ahead > Self.tooOld", "return age + ahead > Self.tooOld")
f("push-clock-future", "a push from the future counts as old", "guard let age, age >= 0 else { return false }", "guard let age else { return false }\n    if age < 0 { return true }")
f("push-clock-unread", "a push without a time counts as old", "guard let age, age >= 0 else { return false }", "guard let age else { return true }")
f("push-clock-behind", "a slow clock is learnt as one that is ahead by less than nothing", "let seen = max(0, age)", "let seen = age")
f("push-clock-one-way", "a clock that was put right stays wrong for us", "guard abs(seen - ahead)", "guard (seen - ahead)")
f("push-clock-not-saved", "the next start of the app knows nothing of the clock", "    save(seen)\n", "")
f("push-clock-not-used", "this run of the app knows nothing of the clock", "    ahead = seen\n", "")
f("push-clock-fraction", "a time with fractions of a second isn't read", "    if date == nil {\n", "    if false {\n")

f = file("PushCallPayload.swift")
f("push-id-spaces", "a push id with a space around it matches nothing", "(value as? String)?.trimmingCharacters(in: .whitespaces), !s", "value as? String, !s")
f("push-id-empty", "an empty push id counts as one", ", !s.isEmpty else", ", s.count >= 0 else")
f("push-cancel-nameless", "a cancel for no call rings", "return pushId.map { .callCancelled(pushId: $0) } ?? .notACall", "return pushId.map { .callCancelled(pushId: $0) } ?? .incomingCall(pushId: nil, sentAt: nil)")
f("push-cancel-unknown", "a cancel push is shown as something unknown", 'case "call_cancelled": return pushId.map { .callCancelled(pushId: $0) } ?? .notACall', 'case "call_cancelled": return .notACall')
f("push-age-lost", "a push's age is never known", "sentAt: text(payload[\"sentAt\"])", "sentAt: nil")

f = file("CallCoordinator.swift")
f("push-register-early", "a call rings on for the whole wait though the caller has gone", "inviteAfterRegistering: TimeInterval = 4", "inviteAfterRegistering: TimeInterval = 9")
f("push-register-soon", "a call is given up before the edge can send it", "inviteAfterRegistering: TimeInterval = 4", "inviteAfterRegistering: TimeInterval = 1")
f("push-register-not", "registering changes nothing", "        if let call, call.intent != .answer { self?.stopWaiting(call, .remoteEnded) }\n", "        _ = call\n")
f("push-register-again", "the first registration's wait still ends the call", "      call.cancelEarlyEnd?()\n      call.cancelEarlyEnd = scheduler", "      call.cancelEarlyEnd = scheduler")
f("push-ended-lifetime", "a late push for a call that is over rings", "endedPushLifetime: TimeInterval = 60", "endedPushLifetime: TimeInterval = 6")
f("push-ended-for-ever", "a push id is taken for an ended call's for an hour", "endedPushLifetime: TimeInterval = 60", "endedPushLifetime: TimeInterval = 3600")
f("push-not-news-forgets", "a repeated push forgets a decline", "    if isNews { forgetDeclined() }\n", "    _ = isNews\n    forgetDeclined()\n")
f("push-decline-taken", "an old decline takes another caller's INVITE", "    if isNews { forgetDeclined() }\n", "    _ = isNews\n")
f("push-asleep", "iOS suspends the app before the INVITE is here", "    stayAwake(for: Self.inviteTimeout)\n    control?.wakeForPush(pushId: pushId)\n", "    control?.wakeForPush(pushId: pushId)\n")
f("push-cancel-wrong-call", "a cancel ends a call matched by order only",
  "return call.ringing && call.invitePushId == pushId", "return call.ringing")
f("push-cancel-answered", "a cancel ends a call that was answered", "return call.ringing && call.invitePushId == pushId", "return call.invitePushId == pushId",
  harmless="the end looks at `ringing` again")
f("push-cancel-second", "a cancel ends a call that is shown for another push too",
  "      if call.pushId == pushId, !call.otherPushIds.isEmpty { call.pushId = call.otherPushIds.removeFirst() }\n", "")
f("push-cancel-repeat", "a repeated cancel ends the call that came after the first", "guard let call, !(isRepeat && call.callId != nil), isOver", "guard let call, isOver")
f("push-cancel-forgotten", "a push that comes after its cancel rings", "    let isRepeat = hasEnded(pushId)\n    rememberEnded(pushId)\n", "    let isRepeat = hasEnded(pushId)\n")
f("push-cancel-declined", "a decline waits for an INVITE that won't come", "      if let call, call.callId == nil, call.intent == .decline { remove(call) }\n      return", "      return")
f("push-cancel-not-ended", "a cancelled call goes on ringing",
  "if declined { self.remove(call) } else { self.finish(call, .remoteEnded, endInEngine: true) }", "if declined { self.remove(call) }")
f("push-cancel-since", "a call answered while CallKit was asked is ended",
  "let ends = self.has(call) && (call.callId != nil) == hadInvite && (!hadInvite || call.ringing)", "let ends = self.has(call)")
f("push-cancel-on-screen", "CallKit's report for a cancel stays on screen", "      if refusal == nil, !shown { self.kit.reportEnded(uuid, .remoteEnded) }\n", "      _ = (refusal, shown)\n")
f("push-cancel-lapse", "the INVITE of a cancelled push waits for a second push", "      if !hadInvite { self.lapse(call) }\n", "")
f("push-ended-shown", "a push whose call is over rings", "      if hasEnded(pushId) { return (nil, .remoteEnded) }\n", "")
f("push-old-rings", "a push that is too old rings", "    if clock.isTooOld(age) {\n", "    if false {\n")
f("push-old-lost", "the INVITE of an old push swallows the next push",
  "      lapsed.append(Lapsed(pushId: pushId, age: age, at: clock.uptime()))\n      return (nil, .unanswered)\n", "      return (nil, .unanswered)\n")
f("push-waiting-twice", "a second push shows a second nameless call", "    if let waiting = calls.first(where: \\.waitingOnScreen) {\n", "    if let waiting = calls.first(where: { _ in false }) {\n")
f("push-waiting-id", "a cancel for the second push ends nothing", "      if let pushId { waiting.otherPushIds.append(pushId) }\n", "")
f("push-ringing-id", "a cancel for a ringing call's second push is not known", "      if let pushId { ringing.otherPushIds.append(pushId) }\n", "",
  harmless="a push with no call of its own is reported with the UUID of a call on screen either way")
f("push-invite-named", "another caller's push is taken for the call that rings", " && $0.invitePushId == nil\n", "\n")
f("push-invite-id-known", "a push for the call that rings shows a second one", "      if let call = calls.first(where: { $0.invitePushId == pushId }) {\n", "      if let call = calls.first(where: { _ in false }) {\n")
f("push-again-uuid", "a push during a call shows for a moment",
  "    case .callsOwn: return shown.uuid\n",
  "    case .callsOwn: return newId()\n")
f("push-lapsed-long", "an INVITE counts for a push long gone", "lapsed.removeAll { now - $0.at > Self.inviteTimeout }", "lapsed.removeAll { now - $0.at > 600 }")
f("push-declined-id", "a declined call rings when its INVITE comes late", "    if let pushId, declinedPushes.contains(pushId) {\n", "    if let pushId, declinedPushes.isEmpty, declinedPushes.contains(pushId) {\n")
f("push-invite-other", "an INVITE that names a push takes another push's call", "      return $0.intent != .decline && $0.has(pushId: pushId)\n", "      return true\n")
f("push-refused-again", "a Focus silences a caller it would let through",
  "      call.uuid = newId()\n      report(call)\n    } else if call.connected", "      call.silent = true\n    } else if call.connected")
f("push-refused-connected", "a call answered in the app during a Focus has no sound", " else { startInstead(call) }\n", " else { call.silent = true }\n")
f("push-refused-any", "a Focus declines a call for every device", "    } else if refusal == .blocked {\n", "    } else if refusal != .unknown {\n")
f("push-silent-answered", "a silent call answered in the app has no sound", "    if call.silent { startInstead(call) } else { bringUpToDate(call) }\n", "    bringUpToDate(call)\n")
f("push-invite-after-end", "a late push for a declined call rings again", "    if let pushId = call.invitePushId { rememberEnded(pushId) }\n    if end", "    if end")
f("call-start-not-sent", "an outgoing call is never sent", "      let sent = tell { try $0.startCall(callId: callId) }\n", "      let sent = !callId.isEmpty\n")
f("call-start-failed", "a call that wasn't sent stays on screen", "        remove(call)\n        return done(false)\n      }\n    }\n    call.reported = true\n", "        return done(false)\n      }\n    }\n    call.reported = true\n")
f("call-start-hang-up", "a call iOS refused is hung up, not refused", "      control?.startRefused(callId: callId)\n      return\n", "      _ = control\n")
f("system-dialler-waiting", "a call from Siri that waits goes out behind the dialler", "        cancelWaitingCall()\n        return done(.useDialler", "        return done(.useDialler")
f("system-cancel-system", "a call from Siri that waits is kept", "    dropSystemCall()\n    for call in calls where call.callId == nil", "    for call in calls where call.callId == nil")
f("system-cancel-answer", "a call answered before its INVITE connects later",
  "    for call in calls where call.callId == nil && call.intent == .answer {\n", "    for call in calls where call.callId != nil && call.intent == .answer {\n")
f("system-cancel-held", "CallKit's answer is never completed", "      failHeldAnswer(call, \"dropped on this phone\")\n      declineLater(call)\n", "      declineLater(call)\n")
f("system-cancel-screen", "a dropped call stays on screen", "if call.reported { kit.reportEnded(call.uuid, .failed) } else { call.endReason = .failed }", "if !call.reported { call.endReason = .failed }")
f("system-cancel-late", "a dropped call comes on screen later", "if call.reported { kit.reportEnded(call.uuid, .failed) } else { call.endReason = .failed }", "if call.reported { kit.reportEnded(call.uuid, .failed) }")

# ---- lines on their way to the call log

f = file("CallLogQueue.swift")
f("log-queue-small", "a bad call loses most of its lines", "limit = 500", "limit = 50")
f("log-queue-no-limit", "the list grows without end", "      if waiting.count >= limit, !fatal {\n", "      if waiting.count < 0, !fatal {\n")
f("log-queue-one-more", "one line more than the limit is kept", "waiting.count >= limit, !fatal", "waiting.count > limit, !fatal")
f("log-queue-fatal-lost", "a fatal line can be one of those lost", "waiting.count >= limit, !fatal", "waiting.count >= limit")
f("log-queue-fatal-late", "a fatal line isn't written before the app ends", "    if fatal { return drain() }\n", "    if fatal { queue.async { [weak self] in self?.write() } }\n")
f("log-queue-lost-stamp", "the lost lines have the time of the last", "stamp: lost?.stamp ?? stamp)", "stamp: stamp)")
f("log-queue-lost-count", "only one lost line is counted", "(lost?.count ?? 0) + 1", "1")
f("log-queue-lost-again", "the lost lines are said again and again", "          self.lost = nil\n", "")
f("log-queue-twice", "every line is written twice", "          waiting.removeAll(keepingCapacity: true)\n", "          if waiting.count > 1 { waiting.removeAll(keepingCapacity: true) } else if !waiting.isEmpty, waiting[0].level != \"\" { waiting[0] = Line(message: waiting[0].message, level: \"\", stamp: waiting[0].stamp) } else { waiting.removeAll() }\n")
f("log-queue-stuck", "after the first line nothing is written by itself", "        scheduled = false\n", "")
f("log-queue-every", "every line wakes the queue", "      if scheduled || fatal { return false }\n", "      if fatal { return false }\n",
  harmless="only more turns of the queue, each with nothing to do")
f("log-queue-settle", "an export and a sign-out don't wait for the lines on their way", "    log.settle = { [weak self] in self?.drain() }\n", "    log.settle = { [weak self] in _ = self }\n")
f("log-queue-last-early", "a password is forgotten before the lines that may hold it",
  "        if waiting.isEmpty, self.lost == nil { last() }\n", "        last()\n")
f("log-queue-deadlock", "a drain from the queue itself hangs", "    if DispatchQueue.getSpecific(key: onQueue) == true { return write(last) }\n", "")
f("log-queue-sealed", "a line handed in while signed out is kept", "    guard let stamp = log.stamp() else { return }\n", "    let stamp = log.stamp() ?? CallLogFile.Stamp(date: Date(), generation: 1)\n")

f = file("CallLogFile.swift")
f("log-restart-stamps", "after a restart lines are taken though the log is shut", "openGeneration = sealed ? nil : generation", "openGeneration = generation",
  harmless="append() looks at the seal again")
f("log-open-shut", "nothing is logged after a sign-in", "      stampLock.withLock { openGeneration = now }\n", "      _ = now\n")
f("log-stamp-now", "a line has the time it was written, not when it was handed in", "Self.timestamp(stamp.date)", "Self.timestamp(clock())")
f("log-clear-unsettled", "a sign-out forgets lines on their way", "  public func clear() {\n    settle()\n", "  public func clear() {\n",
  harmless="the lines have the old generation, so they are dropped either way")
f("log-tail-unsettled", "the teardown's last lines miss the call's log", "    settle()\n    lock.withLock {\n      guard tailRunning", "    lock.withLock {\n      guard tailRunning")
f("log-export-unsettled", "an export misses the lines on their way", "    settle()\n    let (parts", "    let (parts")

# ---- the log scrubber, the rest of it

f = file("LogScrubber.swift")
f("scrub-secret-known", "the same secret is registered again and again", "    if known { return }\n", "    _ = known\n",
  harmless="only slower; it is removed all the same")
f("scrub-digits-off", "phone numbers get through", "    return LogScrubberDigits.scrub(out)\n", "    return out\n")
f("scrub-values-off", "passwords by their key get through", "    out = LogScrubberValues.scrub(out)\n", "")
f("scrub-values-first", "a token after its key keeps what follows Bearer",
  "    for (regex, template) in Self.headers { out = Self.replace(regex, in: out, with: template) }\n    out = LogScrubberValues.scrub(out)\n",
  "    out = LogScrubberValues.scrub(out)\n    for (regex, template) in Self.headers { out = Self.replace(regex, in: out, with: template) }\n")
f("scrub-sdes-params", "a key's lifetime and MKI get through", "(?i:inline):[^\\(space);\\\"]+", "(?i:inline):[A-Za-z0-9+/=]+")
f("scrub-email-sip", "SIP addresses are lost to support", '(?<!sips:)(?<!sip:)(?<!tel:)', "")
f("scrub-hex-prefix", "a token after 0x gets through", '("[0-9A-Fa-f]{64}[0-9A-Fa-f]*"', '("\\(start)[0-9A-Fa-f]{64}[0-9A-Fa-f]*"')
f("scrub-secret-plus", "a secret with + for a space gets through", '''    case " ": ways.append(#"\\+"#)\n''', "")
f("scrub-secret-newline", "a secret with an escaped line break gets through", '    case "\\n": ways.append(escape + "n")\n', "")
f("scrub-secret-quote", "a secret with an escaped quote gets through", '''    case "\\"", "/", "'": ways.append(quoteEscape + literal)\n''', "")
f("scrub-secret-double-escape", "a secret in JSON inside JSON gets through", '#"(?:\\\\{4}|\\\\{1,2})"#', '#"(?:\\\\{1})"#')
f("scrub-secret-backslash", "a secret with a doubled backslash gets through", "[8, 4, 2, 1].map", "[1].map")
f("scrub-base64-padding", "the padding of a secret's base64 stays", '(?:=|%3[Dd]){0,2}"', '"')
f("scrub-base64-slash", "a secret with an escaped slash in base64 gets through", '#"(?:\\\\*/|_|%2[Ff])"#', '#"(?:/|_|%2[Ff])"#')
f("scrub-base64-short", "a short secret's base64 gets through", "whole.count >= 4", "whole.count >= 9")

f = file("LogScrubberBytes.swift")
f("scrub-word-lower", "a key right after a letter counts", "byte | 0x20 <= 0x7A) || byte == 0x5F", "byte | 0x20 <= 0x7A)")
f("scrub-space-tab", "a value after a tab gets through", "first >= 0x09 && first <= 0x0D", "first > 0x09 && first <= 0x0D")
f("scrub-space-nbsp", "a value after a no-break space gets through", "bytes[i + 1] == 0xA0 ? 2 : 0", "bytes[i + 1] == 0xA0 ? 0 : 0")
f("scrub-space-wide", "a value after a wide space gets through", "      return 3\n", "      return 0\n")
f("scrub-line-end-cr", "a value whose quote is open takes the next line", "byte == 0x0A || byte == 0x0D", "byte == 0x0A")

f = file("LogScrubberDigits.swift")
f("scrub-plus-stays", "the plus of a number stays", 'let first = plus ? i + 1 : i', 'let first = i')
f("scrub-percent-lower", "0491%c2%a0570 gets through", "    case 0x61...0x66: return byte - 0x57\n", "")
f("scrub-zero-width", "a number with zero-width marks gets through", "(0xE2, 0x80, 0x80...0x95)", "(0xE2, 0x80, 0x80...0x8A)")
f("scrub-address-zero", "a number with 012 in a dotted part passes as an address", "value <= 255, digits < 3 || value >= 100 else", "value <= 255 else")

# ---- the engine: calls

f = file("EngineCalls.swift")
f("engine-call-second-tap", "a second tap on Call places a second call",
  "    if let w = waiting, w.askedCallKit != nil || host.map(canDial) == true {\n", "    if let w = waiting, w.id.isEmpty {\n")
f("engine-call-no-callkit-wait", "a call CallKit never answers hangs for ever", "      if let self, let w, self.waiting === w { self.noAnswer(w) }\n", "      _ = (self, w)\n")
f("engine-call-callkit-wait", "a call waits half a minute for CallKit", "callKitWait: TimeInterval = 5", "callKitWait: TimeInterval = 30")
f("engine-call-stale", "a call CallKit accepted long ago goes out",
  "    if clock().timeIntervalSince(asked) > Self.callKitWait {\n", "    if clock().timeIntervalSince(asked) < 0 {\n")
f("engine-call-start-any", "a call goes out before CallKit was asked", "w.id == callId, let asked = w.askedCallKit else { throw", "w.id == callId, case let asked = w.askedCallKit ?? clock() else { throw")
f("engine-call-refused-other", "CallKit's refusal ends another call", "guard let w = waiting, w.id == callId, w.askedCallKit != nil else { return }", "guard let w = waiting, w.askedCallKit != nil else { return }")
f("engine-call-refused-reason", "a call CallKit refused looks hung up by the user", '    log("call \\(w.id): refused by CallKit")\n    endWaiting(.failed, Self.notStarted)\n', '    log("call \\(w.id): refused by CallKit")\n    endWaiting(.local)\n')
f("engine-call-sent-late", "nobody hears that a call is out", "      w.whenSent.forEach { $0(nil) }\n", "")
f("engine-call-unsent-lost", "nobody hears that a call never went out", "    unsent = (w.id, error)\n    w.whenSent.forEach { $0(error) }\n", "    unsent = (w.id, error)\n")
f("engine-call-unsent-past", "asked later, a call that never went out looks sent", "    unsent = (w.id, error)\n", "")
f("engine-call-end-callkit", "a call that never went out stays on CallKit's screen", "    if w.askedCallKit != nil { reporting?.ended(callId: w.id, reason: reason) }\n", "")
f("engine-call-end-app", "a call that never went out stays in the app", "    host?.callsChanged()\n    host?.emit(snapshot(w, ended: reason))\n", "    host?.callsChanged()\n")
f("engine-call-both-ring", "a second call goes out while the first still rings out",
  "    if calls.contains(where: { !$0.incoming && $0.state != .ended && Self.unanswered.contains($0.leg.state) }) {\n", "    if calls.contains(where: { _ in false }) {\n")
f("engine-call-not-running", "a call is placed on a stopped Core", "guard let host, host.isRunning else { throw VpEngineError.notRegistered }", "guard let host else { throw VpEngineError.notRegistered }")
f("engine-call-audio", "the audio session isn't set up before a call goes out", "    host.prepareAudio()\n    placing = true\n", "    placing = true\n")
f("engine-call-nil-leg", "a call liblinphone refused counts as placed", 'throw VpEngineError.invalidState("Call could not be placed")\n    }\n    // lib', 'throw VpEngineError.noSuchCall("")\n    }\n    // lib')
f("engine-call-minimum", "an app below the minimum version still places calls", '    guard refusesNewCalls else { return }\n    log("call', '    guard refusesNewCalls, false else { return }\n    log("call')
f("engine-answer-microphone", "nobody hears that the microphone is missing", "      throw VpEngineError.microphoneDenied\n    }\n    try requireSrtpOnly(host)\n    if t", "      return\n    }\n    try requireSrtpOnly(host)\n    if t")
f("engine-answer-microphone-said", "a call lost on iOS's screen is never explained", "      if fromSystem { host.answerNeededMicrophone() }\n", "")
f("engine-answer-microphone-app", "the microphone is explained twice", "if fromSystem { host.answerNeededMicrophone() }", "host.answerNeededMicrophone()")
f("engine-answer-twice", "a second tap on Answer answers twice", "    if t.answering { return }\n    keepOthersHeld(t)\n", "    keepOthersHeld(t)\n")
f("engine-answer-ringing-out", "a call of ours that rings keeps the sound from an answered one", "    keepOthersHeld(t)\n    endUnanswered()\n", "    keepOthersHeld(t)\n")
f("engine-answer-audio", "the audio session isn't set up before an answer", "    host.prepareAudio()\n    if now {", "    if now {")
f("engine-answer-inside", "a call is answered from inside liblinphone's callback", "let now = callbackDepth == 0 && soundIsFree(for: t)", "let now = soundIsFree(for: t)")
f("engine-answer-busy", "an answer is asked for while another call can't be held", "let now = callbackDepth == 0 && soundIsFree(for: t)", "let now = callbackDepth == 0")
f("engine-answer-never", "an answer that waits is never given up on", "      if let self, let t, t.answering { self.accept(t) }\n", "      _ = (self, t)\n")
f("engine-answer-failed", "an answer that failed late leaves the call ringing", '      log("call \\(t.id): Answer failed, ending it", level: "ERROR")\n      refuseAnswered(t)\n', '      log("call \\(t.id): Answer failed, ending it", level: "ERROR")\n')
f("engine-answer-gone", "a call that has ended is answered", "    guard t.state == .incoming else { return }\n    // On hold before", "    // On hold before",
  harmless="ended() has settled the answer by then")
f("engine-decline-stops-all", "declining stops the user's other phones", 'try perform("Decline failed", on: t) { try t.leg.declineBusy() }', 'try perform("Decline failed", on: t) { try t.leg.terminate() }')
f("engine-decline-reason", "a declined call looks missed", '    t.intent = .decline\n    try perform("Decline', '    try perform("Decline')
f("engine-decline-answer", "a declined call whose answer waits is answered", "    let t = try ringing(callId)\n    answerIsSettled(t)\n    t.intent = .decline\n", "    let t = try ringing(callId)\n    t.intent = .decline\n")
f("engine-voicemail-answer", "a call sent to voicemail is answered here", "    answerIsSettled(t)\n    t.intent = .toVoicemail\n", "    t.intent = .toVoicemail\n")
f("engine-voicemail-reason", "a call sent to voicemail looks missed", "    t.intent = .toVoicemail\n    try", "    try")
f("engine-hang-up-refused", "hanging up a refused call stops the user's other phones", "if t.state == .ended || t.refused { return }", "if t.state == .ended { return }")
f("engine-hang-up-reason", "a hang up looks like the far end's", "    t.intent = .hangUp\n    t.referred = false\n", "    t.referred = false\n")
f("engine-hang-up-waiting", "a call that waits can't be hung up", "    if waiting?.id == callId { return endWaiting(.local) }\n    let t", "    let t")
f("engine-end-all-ringing", "ending the app stops the user's other phones", "    endWaiting(.local)\n    refuseRinging(calls)\n", "    endWaiting(.local)\n")
f("engine-end-all-waiting", "ending the app leaves a call that waits", "  public func endAll() {\n    endWaiting(.local)\n", "  public func endAll() {\n")
f("engine-refuse-ringing-busy", "a phone that goes away says that the user is busy", "        try t.leg.declineUnavailable()\n", "        try t.leg.declineBusy()\n")
f("engine-leave-603", "a hang up before the 200 stops the user's other phones", "    if isUnanswered(t) { try t.leg.declineBusy() } else { try t.leg.terminate() }\n", "    try t.leg.terminate()\n")
f("engine-end-all-reason", "calls ended with the app look like the far end's", "      t.intent = .hangUp\n      try? leave(t)\n    }\n  }\n", "      try? leave(t)\n    }\n  }\n")
f("engine-dtmf-held", "keys are sent to a call on hold", '    guard t.state == .connected else { throw VpEngineError.invalidState("Call is not connected") }\n    guard Rules', "    guard Rules")
f("engine-dtmf-any", "anything is sent as keys", '    guard Rules.isValidDtmf(digits) else { throw VpEngineError.invalidState("Not DTMF digits") }\n', "")
f("engine-dtmf-case", "lower-case keys aren't understood", "digits.uppercased()", "digits")
f("engine-transfer-ringing", "a call that rings here can be transferred", "guard t.state != .ended, t.state != .incoming else", "guard t.state != .ended else")
f("engine-transfer-refused", "a refused transfer looks like a hang up later", "        t.intent = nil\n        t.referred = false\n        throw error\n", "        throw error\n")
f("engine-transfer-end", "a transferred call looks ended by the far end", "      t.intent = .hangUp\n      t.referred = true\n", "      t.referred = true\n")
f("engine-transfer-same", "a call is transferred to itself", '    guard held !== consult else { throw VpEngineError.invalidState("Same call") }\n', "")
f("engine-transfer-consult", "a transfer to a call that isn't up", "guard held.state != .ended, Self.up.contains(consult.state) else", "guard held.state != .ended else")
f("engine-transfer-undone", "an attended transfer that was refused still shows", "    } catch {\n      held.transferring = false\n      throw error\n    }\n    held.state", "    } catch {\n      throw error\n    }\n    held.state")
f("engine-transfer-undo", "an attended transfer that waited and failed still shows", "          held.transferring = false\n          if self?.giveWay", "          if self?.giveWay")
f("engine-transfer-far-refused", "a transfer the far end refused is never said", "    failed(t, .transfer)\n  }\n", "  }\n")
f("engine-transfer-far-intent", "after a refused transfer the far end's hang up looks like ours", "    if t.referred {\n      t.referred = false\n      t.intent = nil\n    }\n", "")
f("engine-transfer-far-shown", "after a refused transfer the call still shows as going", "    if t.transferring {\n      t.transferring = false\n", "    if t.transferring {\n")
f("engine-transfer-ok-failed", "a transfer that works is told as failed", "guard state == .error, t.state != .ended else { return }", "guard t.state != .ended else { return }")
f("engine-merge-same", "a call is merged with itself", '    guard a !== b else { throw VpEngineError.invalidState("Same call") }\n', "")
f("engine-merge-ringing", "a call that isn't up is merged", '    guard Self.up.contains(a.state), Self.up.contains(b.state) else {\n      throw VpEngineError.invalidState("Both calls must be up")\n    }\n    // The app keeps', "    // The app keeps")
f("engine-merge-order", "CallKit holds one of two calls being merged", "      host.merging(callIdA: a.id, callIdB: b.id)\n", "")
f("engine-merge-muted", "a merged call can't be heard by the others", "      for t in [a, b] { self.mute(t, false) }\n", "")
f("engine-merge-refused-heard", "after a refused merge a held caller hears us", "        for t in [a, b] where t.state == .heldByMe { self.mute(t, true) }\n", "")
f("engine-merge-refused-said", "after a refused merge CallKit shows both live", "        notMerged()\n        throw error\n", "        throw error\n")
f("engine-merge-refused-held", "after a refused merge CallKit shows the held call live", "      for t in [a, b] where t.saidHeld && t.state != .ended { reporting.held(callId: t.id, held: true) }\n", "")
f("engine-merge-refused-stuck", "after a refused merge the call left from another one goes live by itself", "        self.merging = false\n        for t", "        for t")
f("engine-step-twice", "a second tap on Transfer does it twice", "    if steps.contains(where: isSame) { return }\n", "")
f("engine-step-never", "a transfer that waits hangs for ever", "      self.steps.remove(at: i)\n      self.fail(step)\n", "      _ = i\n")
f("engine-step-inside", "a transfer is asked for from inside liblinphone's callback", "if callbackDepth == 0, calls.allSatisfy(isReady) {", "if calls.allSatisfy(isReady) {")
f("engine-step-busy", "liblinphone is asked for a transfer it can't take", "if callbackDepth == 0, calls.allSatisfy(isReady) {", "if callbackDepth == 0 {")
f("engine-step-ended", "a transfer waits for a call that has ended", "    steps.removeAll { step in gone.contains { $0 === step } }\n    for step in gone {\n      step.cancelTimeout?()\n      if t.intent", "    for step in gone {\n      step.cancelTimeout?()\n      if t.intent")
f("engine-step-hang-up", "after a hang up the user hears that the transfer failed", "      if t.intent == .hangUp { step.undo() } else { fail(step) }\n", "      fail(step)\n")
f("engine-released", "a call that is gone is kept", "      calls.removeAll { $0 === t }\n      return\n", "      return\n")
f("engine-after-end", "a call that has ended comes back", "    if t.state == .ended { return }\n    if t.unasked", "    if t.unasked")
f("engine-end-reason", "the app isn't told why a call ended", "      t.endReason = reason\n", "      _ = reason\n")
f("engine-connected-at", "a call's time starts again at every state", "if mapped == .connected && t.connectedAt == nil { t", "if mapped == .connected { t")
f("engine-next-muted", "the next call starts muted", "    if mapped == .ended { unmuteWhenIdle() }\n", "")
f("engine-mute-other", "the end of one call unmutes the other", "if !hasLiveCall, reporting?.hasCalls != true, host", "if reporting?.hasCalls != true, host")
f("engine-mute-pushed", "a call answered before its INVITE is unmuted by another's end", "if !hasLiveCall, reporting?.hasCalls != true, host", "if !hasLiveCall, host")
f("engine-refuse-old", "an app below the minimum version still rings", "      if refusesNewCalls && !t.announced { return refuse(t, state) }\n", "")
f("engine-refuse-ringing", "a call that rings already is refused", "if refusesNewCalls && !t.announced {", "if refusesNewCalls {")
f("engine-refuse-silent", "a refused call isn't declined", "      refusedInvites.append(invite)\n    }\n    declineSoon(t)\n", "      refusedInvites.append(invite)\n    }\n")
f("engine-refuse-once", "a decline liblinphone refused isn't tried again", "      if (try? t.leg.declineBusy()) == nil { self.declineSoon(t, after: 1) }\n", "      _ = try? t.leg.declineBusy()\n")
f("engine-refuse-push", "the push's call of a refused INVITE rings on", "    if pushId != nil || unmatchedPush.map({ clock().timeIntervalSince($0) < Self.pushMatch }) == true {\n", "    if false {\n")
f("engine-refuse-push-old", "an old push is ended by a new caller's INVITE", "unmatchedPush.map({ clock().timeIntervalSince($0) < Self.pushMatch }) == true", "unmatchedPush != nil")
f("engine-refuse-push-later", "a push after its refused INVITE rings on", "in self?.endPushed(invite.callId, invite.caller, pushId: nil) }", "in _ = self }")
f("engine-refuse-off", "an old refusal ends the first call after the update", "    if !on { (refusedInvites, unmatchedPush) = ([], nil) }\n", "")
f("engine-stop-waiting", "a stopped engine keeps a call that waits", "    if !restarting { endWaiting(.local) } else", "    if !restarting { _ = waiting } else")
f("engine-stop-calls", "a stopped engine keeps its calls on screen", "      t.endReason = t.endReason ?? .local\n      holdIsSettled(t)\n      answerIsSettled(t)\n      publish(t)\n", "      t.endReason = t.endReason ?? .local\n      holdIsSettled(t)\n      answerIsSettled(t)\n")
f("engine-header-push", "CallKit can't match an INVITE to its push", 'withLine(caller, t), pushId: t.leg.remoteHeader("X-VP-Push-Id"))', "withLine(caller, t), pushId: nil)")
f("engine-header-applied", "an empty caller ID header hides the next one", "      !value.trimmingCharacters(in: .whitespaces).isEmpty\n    else { return }\n    t.callerApplied", "      !value.isEmpty\n    else { return }\n    t.callerApplied")
f("engine-header-long", "a header of any length reaches the app", "String(value.prefix(32))", "value")
f("engine-anonymous", "a caller with no number has an empty one", 'Self.text(t.leg.remoteUser) ?? "anonymous"', 't.leg.remoteUser ?? "anonymous"')
f("engine-late-app", "a Flutter engine that comes late misses a call that waits", "    if let waiting { host?.emit(snapshot(waiting)) }\n", "")
f("engine-late-ended", "a Flutter engine that comes late hears of old calls", "for t in calls where t.state != .ended && !t.isHidden && !t.awaiting", "for t in calls where !t.isHidden && !t.awaiting")
f("engine-id-short", "a call id can be too short", 'String(repeating: "0", count: 16 - hex.count) + hex', "hex")
f("engine-error-quoted", "liblinphone's own error reaches the app", "    } catch {\n      throw VpEngineError.invalidState(failure)\n", "    } catch {\n      throw error\n")
f("engine-late-failed", "a command that failed late leaves the call up", "        if self.isUnanswered(t) { self.declineSoon(t, after: 1) } else { try? self.leave(t) }\n", "")

# ---- the engine: what waits for Flutter

f = file("EngineInbox.swift")
f("engine-inbox-repeat", "a notification handed over twice counts twice", "    if seen.contains(notice.pushId) { return false }\n", "")
f("engine-inbox-forgets", "only the last notification is known", "remembered = 64", "remembered = 1")
f("engine-inbox-grows", "the notifications kept have no limit", "    if pending.count > Self.maxPending { pending.removeFirst() }\n", "")
f("engine-inbox-drops-new", "a full inbox drops the newest", "if pending.count > Self.maxPending { pending.removeFirst() }", "if pending.count > Self.maxPending { pending.removeLast() }")
f("engine-inbox-again", "the app gets the same notifications again", "    defer { pending.removeAll() }\n", "")
f("engine-inbox-newer", "a newer request is forgotten with the old one", "    if uiRequest == request { uiRequest = nil }\n", "    uiRequest = nil\n")
f("engine-inbox-over", "the app opens a call that is over", "    if uiRequest?.callId == callId { uiRequest = nil }\n", "")
f("engine-inbox-over-other", "another call's end forgets the one to open", "    if uiRequest?.callId == callId { uiRequest = nil }\n", "    uiRequest = nil\n")
f("engine-inbox-microphone", "the microphone is explained though it is on", "return !microphoneGranted", "return true")
f("engine-inbox-microphone-again", "the microphone is explained again and again", "    memory.microphoneNeeded = false\n    return", "    return")
f("engine-inbox-clear", "the last user's notifications reach the next", "    pending.removeAll()\n    uiRequest = nil\n", "    uiRequest = nil\n")
f("engine-inbox-clear-request", "the last user's call opens for the next", "    pending.removeAll()\n    uiRequest = nil\n", "    pending.removeAll()\n")
f("engine-inbox-clear-microphone", "the last user's lost call is explained to the next", "    memory.microphoneNeeded = false\n    pending", "    pending")
f("engine-inbox-no-id", "a notification without an id is kept", "!id.trimmingCharacters(in: .whitespaces).isEmpty", "id.count >= 0")

f = file("EngineExit.swift")
f("engine-exit-long", "iOS kills the app before it is done", "limit: TimeInterval = 2", "limit: TimeInterval = 8")
f("engine-exit-hangs", "the app's end hangs without a network", "      if now() >= end { return false }\n", "")
f("engine-exit-no-turn", "the far end is never told", "      turn()\n", "      if false { turn() }\n")

f = file("EngineBuild.swift")
f("engine-build-release", "a release build trusts the test CA", "guard debug, let testCa", "guard let testCa")
f("engine-build-key", "a private key is taken for a certificate", 'guard !pem.contains("PRIVATE KEY") else', 'guard !pem.isEmpty else')
f("engine-build-roots", "a build with the test CA trusts nothing else", "(roots.isEmpty ? [pem] : [roots, pem])", "[pem]")
f("engine-build-push", "a debug build's token goes to the wrong push service", '? "sandbox" : "production"', '? "production" : "sandbox"')
f("engine-build-leftover", "a deleted app's account signs in again", "    unlocked && !marked\n", "    false\n")
f("engine-build-locked", "a locked phone forgets its account", "    unlocked && !marked\n", "    !marked\n")

f = file("EngineCodecs.swift")
f("engine-codecs-unwanted", "a codec that stayed on isn't noticed", "codecs[$0].isOn && !allowed.contains($0)", "!codecs[$0].isOn && !allowed.contains($0)")

f = file("EngineProximity.swift")
f("engine-proximity-speaker", "the screen goes off on speaker", "inFront && route == .earpiece && calls", "inFront && calls")
f("engine-proximity-back", "the sensor stays on in the background", "inFront && route == .earpiece && calls", "route == .earpiece && calls")

# ---- the engine: the line a call came in on

f = file("EngineLineCalled.swift")
f("engine-line-long", "a header of any length is read", "header.utf8.count <= 256, ", "")
f("engine-line-odd-number", "anything passes for the line's number", "guard first.isEmpty || Self.isE164(first) else { return nil }", "")
f("engine-line-two-labels", "the second label wins", "guard label == nil, let text", "guard let text")
f("engine-line-quote-open", "a quote that never closes is read", "return quoted ? nil : parts.map(String.init)", "return parts.map(String.init)")
f("engine-line-group", "a group's line says group twice", "    if name.lowercased().hasSuffix(\" group\") {\n", "    if false {\n")
f("engine-line-hidden-marks", "a label can turn the text around it", "        default: return false\n        }\n      })", "        default: return true\n        }\n      })")
f("engine-line-only-number", "a label that is only a number is shown", "s.contains(where: \\.properties.isAlphabetic),", "!s.isEmpty,")
f("engine-line-contact", "a caller in the user's contacts shows as a number", "(isNumber ? known(contact(number)) : nil)", "nil")
f("engine-line-anonymous", "a private caller is called Anonymous", "&& !hidden.contains(name.lowercased()) ? name : nil", "? name : nil")
f("engine-line-name-marks", "a caller's name can turn the text around it", "case .control, .format, .lineSeparator, .paragraphSeparator, .privateUse, .surrogate, .unassigned: return false", "case .control: return false")
f("engine-line-cut", "iOS cuts off the line", "longestCaller = 24", "longestCaller = 64")
f("engine-line-one", "a user with one line sees it on every call", "return memory.hasSeveral || memory.toldSeveral", "return true")
f("engine-line-told", "what the app said of the lines isn't used", "return memory.hasSeveral || memory.toldSeveral", "return memory.hasSeveral")
f("engine-line-seen", "calls on two lines aren't noticed", "      if first != line.key { memory.hasSeveral = true }\n", "      _ = first\n")
f("engine-line-next-user", "the last user's lines count for the next", "    memory.firstLine = nil\n    memory.hasSeveral = false\n    memory.toldSeveral = false\n", "    memory.firstLine = nil\n")

# ---- the engine: sound

f = file("EngineAudio.swift")
f("engine-audio-active", "a second call takes the session from the first", "    if active { return [] }\n", "")
f("engine-audio-one-stops", "one refused step stops the call's set-up", "(try? step()) == nil ? name : nil", "nil")
f("engine-audio-socket", "the earpiece is offered with headphones in", "if hasReceiver && !available.contains(.wiredHeadset) {", "if hasReceiver {")
f("engine-audio-ipad", "the earpiece is offered where there is none", "if hasReceiver && !available", "if !available")
f("engine-audio-before", "a call shows on speaker before it has the session", "if current == .speaker && !active {", "if false {")
f("engine-audio-gone", "a route that is gone is still shown", "    if !available.contains(current) { current = quiet }\n", "")
f("engine-audio-ble", "Bluetooth LE headsets can't be chosen", "wanted = [.bluetoothHFP, .bluetoothLE]", "wanted = [.bluetoothHFP]")
f("engine-audio-usb", "USB headsets can't be chosen", "wanted = [.headsetMic, .usbAudio]", "wanted = [.headsetMic]")
f("engine-audio-device-name", "a car's or USB device's sound goes to the default", "      if let input { found = own", "      if let input, input < 0 { found = own")
f("engine-audio-device-default", "liblinphone keeps the old device", " ?? devices.firstIndex(where: \\.followsSystem)\n", "\n")
f("engine-audio-device-own", "the default device is taken for the route's own", "devices.indices.filter { !devices[$0].followsSystem }", "Array(devices.indices)")

f = file("EngineAudioMoves.swift")
f("engine-moves-inactive", "the session is changed before a call has it", "    guard active else { return [.engine] }\n", "")
f("engine-moves-earpiece", "leaving the speaker sets a microphone while it still plays", "return [.speakerOff, .engine, .input]", "return [.engine, .speakerOff, .input]")
f("engine-moves-headset", "the sound stops at the earpiece on its way to a headset", "    return [.engine, .speakerOff, .input]\n", "    return [.speakerOff, .engine, .input]\n")
f("engine-moves-speaker", "liblinphone sets the speaker first", "return [.speakerOn, .engine]", "return [.engine, .speakerOn]")

f = file("EngineAudioWatch.swift")
f("engine-watch-short", "a late timer is logged as lost audio", "shortest: TimeInterval = 0.1", "shortest: TimeInterval = 0.01")
f("engine-watch-flood", "a bad network fills the log", "maxGaps = 20", "maxGaps = 2000")
f("engine-watch-together", "packets that came together count as lost", " - Double(new - count) * EngineAudioWatch.packet", "")
f("engine-watch-hold", "a hold is logged as lost audio", "      self.call = nil\n      return []\n", "      return []\n")
f("engine-watch-noise", "noise is logged as the first sound", "sound = -60.0", "sound = -100.0")
f("engine-watch-sides", "lost audio is put on the wrong side", "for (i, new) in [sent, received].enumerated()", "for (i, new) in [received, sent].enumerated()")

# ---- how a call ended, and what a state means

f = file("Mapping.swift")
f("end-elsewhere", "a call answered on another phone looks missed", 'f.logStatus == .acceptedElsewhere || (f.proto?.lowercased() == "sip" && code == 200)', "false")
f("end-elsewhere-connected", "a call that was up looks answered elsewhere", "    if f.incoming, !f.wasConnected,\n", "    if f.incoming,\n")
f("end-declined-elsewhere", "a call declined on another phone looks missed", "    if f.logStatus == .declinedElsewhere { return .declined }\n", "")
f("end-busy", "a busy line isn't said", "if f.reason == .busy || code == 486 || code == 600 { return .busy }", "if f.reason == .busy { return .busy }")
f("end-declined", "a call the far end declined isn't said", "if f.reason == .declined || code == 603 { return .declined }", "if f.reason == .declined { return .declined }")
f("end-no-answer", "a call nobody answered isn't said", "f.reason == .notAnswered || code == 480 || code == 408", "f.reason == .notAnswered")
f("end-lost", "a call cut off by the network looks hung up", "      return f.wasConnected ? .networkLost : .failed\n", "      return .remote\n")
f("end-lost-early", "a call that never connected looks cut off", "f.wasConnected ? .networkLost : .failed", ".networkLost")
f("end-error", "a failed call looks hung up", "    if f.finalState == .error { return .failed }\n", "")
f("end-local-decline", "a decline here looks like a hang up", "    case .decline: return .declined\n", "    case .decline: return .local\n")
f("end-local-voicemail", "voicemail looks like a decline", "    case .toVoicemail: return .toVoicemail\n", "    case .toVoicemail: return .declined\n")
f("end-refer", "a REFER changes a call's state", "    case .referred: return nil\n", "    case .referred: return .connected\n")
f("end-tls", "a certificate failure looks like any other", 'p.contains("tls") || p.contains("certificate") || p.contains("handshake")', 'p.contains("tls")')
f("end-password-order", "a refused password with TLS in its phrase looks like TLS",
  '    if code == 401 || code == 407 || reason == .unauthorized { return .badCredentials }\n    if code == 403 || reason == .forbidden { return .forbidden }\n    if p.contains("tls") || p.contains("certificate") || p.contains("handshake") { return .tls }\n',
  '    if p.contains("tls") || p.contains("certificate") || p.contains("handshake") { return .tls }\n    if code == 401 || code == 407 || reason == .unauthorized { return .badCredentials }\n    if code == 403 || reason == .forbidden { return .forbidden }\n')

# ---- what no list of a test build can allow, and a cancel after a sign-out

f = file("EngineDialOnly.swift")
f("dial-bad-entry", "a bad entry is only left out of the list", "entries.contains(where: Self.isNever) ? [] : Set", "entries.isEmpty ? [] : Set")
f("dial-number-unchecked", "only the list is checked, not the number", "return !Self.isNever(number) && allowed", "return allowed")
f("dial-term-shared", "one of the list's terms is left out", "    if EmergencyNumbers.isEmergency(kept) { return true }\n", "")
f("dial-term-reserved", "one of the list's terms is left out", " || digits == reservedExtension", "")
f("dial-term-zero", "one of the list's terms is left out", 'return digits.hasPrefix("0") || digits', "return digits")
f("dial-term-length", "one of the list's terms is left out", " || digits.count > 5\n", "\n")
f("dial-term-longer", "one of the list's terms is looser", "digits.count > 5", "digits.count > 6")
f("dial-term-caller-id", "one of the list's terms is left out", '      || ["1831", "1832", "#31#", "*31#"].contains(where: kept.hasPrefix)\n', "")
f("dial-term-signs", "one of the list's terms is left out", '    if kept.unicodeScalars.contains(where: { !"0123456789*#".unicodeScalars.contains($0) }) { return true }\n', "")
f("dial-term-star", "one of the list's terms counts signs as digits", 'kept.filter { $0 != "*" && $0 != "#" }', "kept")

f = file("EngineCalls.swift")
f("dial-attended", "an attended transfer isn't checked", '    try refuseOutsideTest(consult.dialled ?? consult.leg.remoteUser ?? "")\n', "")
f("dial-attended-nobody", "a transfer to a party without a number is allowed", 'consult.leg.remoteUser ?? "")', 'consult.leg.remoteUser ?? "202")')

f = file("CallCoordinator.swift")
f("push-cancel-signed-out", "a call stays on screen when its cancel comes after a sign-out",
  "    case .callCancelled(let pushId): callCancelled(pushId, done)\n",
  "    case .callCancelled(let pushId): if isSignedIn() { callCancelled(pushId, done) } else { reportAgain(nil, .failed, done) }\n")
f("push-repeat-switch", "the release reports a repeat under a new UUID", "repeatReport = PushRepeatReport.callsOwn", "repeatReport = PushRepeatReport.alwaysFresh")
f("push-repeat-in-call", "a fresh report shows over a call", "calls.contains { $0.up || $0.connected } ? shown.uuid : newId()", "newId()")
f("push-repeat-in-call-outgoing", "a fresh report shows over a call answered in the app", "calls.contains { $0.up || $0.connected }", "calls.contains { $0.up }")

# ---- trying again after a failure, and leaving a refused account alone

f = file("EngineLink.swift")
f("link-again-pending", "a call that waits adds a try to the one about to go", "canRetry, !retryPending, host", "canRetry, host")
f("link-again-never", "a registration that failed during a call isn't tried again", "      if state == .failed, canRetry { retrySoon() }\n", "")
f("link-again-for-ever", "a server that fails is asked without end", "guard shouldRetry, !retryPending, retries < Self.maxRetries else", "guard shouldRetry, !retryPending else")
f("link-again-together", "two failures at once bring two tries", "guard shouldRetry, !retryPending, retries < Self.maxRetries else", "guard shouldRetry, retries < Self.maxRetries else")
f("link-again-once", "only one try is ever made", "      self.retryPending = false\n", "")
f("link-again-registering", "a try throws away a REGISTER on its way", "guard self.shouldRetry, self.host?.registrationState == .failed else", "guard self.shouldRetry else")
f("link-again-late", "a try is made though the reason has gone", "guard self.shouldRetry, self.host", "guard self.host")
f("link-again-background", "a phone in the background with no call goes on trying", " && (inFront || hasLiveCall)\n", "\n")
f("link-again-call-only", "the app in front isn't tried again for", "(inFront || hasLiveCall)\n      && host", "hasLiveCall\n      && host")
f("link-again-front-only", "a call in the background isn't tried again for", "(inFront || hasLiveCall)\n      && host", "inFront\n      && host")
f("link-again-sign-out", "a sign-out on its way is registered over", " && host?.isUnregistering == false\n", "\n")
f("link-again-no-account", "with no account a REGISTER is tried", "      && host?.hasAccount == true && host", "      && host")
f("link-again-closed", "a closed connection is tried on", "running && isOpen && wake == nil && refusedAt", "running && wake == nil && refusedAt")
f("link-again-stopped", "a stopped Core is tried on", "running && isOpen && wake == nil && refusedAt", "isOpen && wake == nil && refusedAt")
f("link-again-wake", "a push's own tries are doubled", "running && isOpen && wake == nil && refusedAt", "running && isOpen && refusedAt")
f("link-again-refused", "a refused account is tried again a second later", "wake == nil && refusedAt == nil && (", "wake == nil && (")
f("link-network-no-new-tries", "a new network gets no tries", "    if up {\n      retries = 0\n    }", "    if up {\n    }")
f("link-network-gone", "a network that goes counts as a new one", "    if up {\n      retries = 0\n    }", "    retries = 0\n    if up {\n    }")
f("link-refused-unnoticed", "a refused account is sent again and again", "    if state == .failed, !canRetry { refused() }\n", "")
f("link-refused-sign-out", "a sign-out that was refused shuts the next account out", "    if host?.isUnregistering == true { return }\n    refusedAt", "    refusedAt")
f("link-refused-for-ever", "an account that works counts as refused", "    if state == .ok {\n      refusedAt = nil\n", "    if state == .ok {\n")
f("link-refused-given", "a new password isn't used", "func accountGiven() {\n    refusedAt = nil\n", "func accountGiven() {\n")
f("link-refused-raced", "a new password is shut out by the last one's refusal", "guard let self, self.refusedAt != nil else { return }", "guard let self else { return }")
f("link-refused-inside", "the connection is closed inside liblinphone's callback",
  "    // Not from inside liblinphone's callback.\n    _ = scheduler", "    rest()\n    _ = scheduler")
f("link-refused-front", "opening the app sends a refused account again", "        if refusedAt == nil { open() }\n", "        open()\n")
f("link-refused-use", "a call from Siri sends a refused account again", "guard running, refusedAt == nil else { return }\n    if !isOpen", "guard running else { return }\n    if !isOpen")
f("link-refused-waiting", "a call that waits sends a refused account again", "guard running, refusedAt == nil, host?.hasAccount", "guard running, host?.hasAccount")
f("link-refused-push", "each push sends a refused account again", '    guard mayRegister() else {\n      host?.log("push', '    if !running {\n      host?.log("push')
f("link-refused-renew", "the background task sends a refused account again", "    guard mayRegister() else { return done(false) }\n", "")
f("link-refused-rest", "a refused account is sent again after a minute", "refusalRest: TimeInterval = 600", "refusalRest: TimeInterval = 60")
f("link-refused-clock", "a clock set back shuts pushes out", "rested < 0 || rested >=", "rested >=")
f("link-refused-after-rest", "once refused, no push ever registers again", "return rested < 0 || rested >= Self.refusalRest", "return rested < 0")
f("link-refused-start", "after its rest the account still counts as refused", "    refusedAt = nil\n    let wasStopped", "    let wasStopped")
f("link-refused-call-over", "the connection stays open after the call", "    if refusedAt != nil { rest() }\n", "")
f("link-refused-call", "a refused account cuts the connection under a call", "if isOpen, !hasLiveCall { close(\"the account", "if isOpen { close(\"the account")
f("link-refused-open", "a refused account's connection stays open", '    if isOpen, !hasLiveCall { close("the account was refused") }\n', "")
f("link-refused-timer", "liblinphone's own timer goes on sending it", "    host?.pauseRegistration()\n", "")

f = file("EngineRegistration.swift")
f("reg-gone", "an account that has gone is tried again", "      if failure == .unknown, isRefusal(code) { failure = .forbidden }\n", "")
f("reg-gone-over", "every refusal looks the same", "if failure == .unknown, isRefusal(code)", "if isRefusal(code)")
f("reg-not-now", "a busy platform's answer is taken for a refusal", " && ![408, 423, 429, 480, 491].contains(code)", "")
f("reg-global", "a 6xx is tried again", " || (600..<700).contains(code)", "")
f("reg-server", "a server's own failure is taken for a refusal", "(400..<500).contains(code)", "(400..<600).contains(code)")

# ---- the moments between two steps of a call (CallGapsTests, EngineEarlyCloseTests)

f = file("EngineEarlyClose.swift")
f("engine-early-count-back", "a new stream's lower packet count crashes the app in a call",
  "before.call == now.call, before.count <= now.count else", "before.call == now.call else")
f("engine-early-kept-unchecked", "with a session iOS kept, a silent sound unit isn't noticed",
  "    host.tellLiblinphone(audioActive: true)\n    checkSound()\n", "    host.tellLiblinphone(audioActive: true)\n")
f("engine-early-ordinary-close", "after a mobile call the sound unit is made twice",
  "    if !isEarly { isUnproven = false }\n", "")
f("engine-early-kept-stays", "after a session iOS kept, the next change isn't said early",
  "    isEarly = false\n    host.log(\"early close: iOS didn't", "    host.log(\"early close: iOS didn't")

f = file("EngineCalls.swift")
f("engine-call-hung-up-registering", "a call hung up as the phone registers is placed",
  "self.waiting === w, w.askedCallKit == nil else { return }\n      if state", "w.askedCallKit == nil else { return }\n      if state",
  harmless="nobody else holds the call, so it is gone by then")
f("engine-call-tap-registering", "a second tap as the phone registers leaves the first call dialling for ever",
  "w.askedCallKit != nil || host.map(canDial) == true {", "w.askedCallKit != nil {")
f("engine-call-waiting-unheard", "the connection doesn't hear of a call that waits for it",
  "    host.callsChanged()\n    host.emit(snapshot(w))\n    host.callWaiting()\n", "    host.emit(snapshot(w))\n    host.callWaiting()\n")
f("engine-call-asked-unheard", "the connection doesn't hear of a call CallKit is asked about",
  "    host?.callsChanged()\n    host?.emit(snapshot(w))\n    askCallKit(w)\n", "    host?.emit(snapshot(w))\n    askCallKit(w)\n")
f("engine-call-unsent-unheard", "the connection stays open for a call that never went out",
  "    host?.callsChanged()\n    host?.emit(snapshot(w, ended: reason))\n", "    host?.emit(snapshot(w, ended: reason))\n")
f("engine-call-start-other", "a late word from CallKit for one call sends another",
  "guard let w = waiting, w.id == callId, let asked", "guard let w = waiting, let asked")
f("engine-call-sent-other", "asked about one call, the answer is another's",
  "if let w = waiting, w.id == callId { return w.whenSent", "if let w = waiting { return w.whenSent")
f("engine-call-unsent-twice", "a call that failed as it was made ends twice",
  "if !calls.contains(where: { $0.id == w.id }) { emitEnded", "if !w.id.isEmpty { emitEnded")
f("engine-call-ended-twice", "a call that failed as it was made ends twice",
  "if t.state == .ended { report(t, snapshot(t)) } else { publish(t) }", "publish(t)")
f("engine-emergency-place-caller-id", "another check comes first",
  "    try refuseEmergency(number)\n    try refuseOutsideTest(number)\n    try refuseBelowMinimum()\n"
  "    let callerId = try EngineCallerId.checked(callerId)\n",
  "    let callerId = try EngineCallerId.checked(callerId)\n"
  "    try refuseEmergency(number)\n    try refuseOutsideTest(number)\n    try refuseBelowMinimum()\n")
f("engine-emergency-place-tap", "another check comes first",
  "    try refuseEmergency(number)\n    try refuseOutsideTest(number)\n    try refuseBelowMinimum()\n    let callerId",
  "    if waiting?.askedCallKit != nil { throw VpEngineError.invalidState(\"Another call is starting\") }\n"
  "    try refuseEmergency(number)\n    try refuseOutsideTest(number)\n    try refuseBelowMinimum()\n    let callerId")
f("engine-emergency-live-held", "the dialler puts a live call on hold",
  "    for t in calls where t.hold.wanted == false {\n      // One that is out", "    for t in calls {\n      // One that is out")
f("engine-hold-drops-transfer", "a second tap on Hold drops the transfer that waits",
  "for step in steps where step.command == .merge && step.calls", "for step in steps where step.calls")
f("engine-hold-late-said", "a hold or resume refused after it waited is never said",
  "        refresh(t)\n        failed(t, command)\n", "        refresh(t)\n")
f("engine-hold-refused-stays", "a hold liblinphone refused is asked for again later",
  "        holdIsSettled(t)\n        mute(t, false)\n        throw error\n", "        mute(t, false)\n        throw error\n")
f("engine-resume-refused-stays", "a resume liblinphone refused is asked for again later",
  "        mute(t, true)\n        holdIsSettled(t)\n        throw error\n", "        mute(t, true)\n        throw error\n")
f("engine-hold-for-ever", "a far end that refuses the hold left from a merge is asked for ever",
  "        t.insists = false\n        t.hold.want(true)\n", "        t.hold.want(true)\n")
f("engine-step-far-change", "a transfer that waited for the far end's own change is never sent",
  "    if !steps.isEmpty || calls.contains", "    if calls.contains")
f("engine-transfer-attended-end", "after a refused attended transfer the far end's hang up looks like ours",
  "          held.intent = .hangUp\n          held.referred = true\n", "          held.intent = .hangUp\n")
f("engine-transfer-attended-shown", "an attended transfer isn't shown",
  "    held.state = .transferring\n    publish(held)\n", "    held.state = .transferring\n")
f("engine-resume-refused-transfer", "a refused resume isn't said while a transfer waits",
  "if command == .resume, steps.contains(where: { $0.command == .merge && $0.calls", "if command == .resume, steps.contains(where: { $0.calls")
f("engine-merge-refused-live", "after a refused merge the live caller hears nothing",
  "        for t in [a, b] where t.state == .heldByMe { self.mute(t, true) }\n", "        for t in [a, b] { self.mute(t, true) }\n")
f("engine-merge-held-by-them", "a merge on hold leaves out the call its far end holds",
  "(Self.up.contains(t.state) || t.state == .heldByRemote) {\n      guard t.leg.merged", "Self.up.contains(t.state) {\n      guard t.leg.merged")
f("engine-early-long-call", "after a call of more than a second nothing is said early",
  "if state == .pausing { t.pausingAt = clock() }", "if t.pausingAt == nil { t.pausingAt = clock() }")
f("engine-stop-before-sound", "the engine stops before a call has its sound, and the app shows it for ever",
  "      t.awaitingMedia = false\n      t.endReason", "      t.endReason")
f("engine-stop-legs", "a stopped engine still has something to wait for",
  "    steps.removeAll()\n    calls.removeAll()\n", "    steps.removeAll()\n")
f("engine-redirect-up", "a call that is up is ended for its new address",
  "!t.unasked && (t.state == .dialling || t.state == .ringing) {", "!t.unasked {")

f = file("CallCoordinator.swift")
f("system-dialler-live-call", "the dialler ends a live call that was answered before its INVITE",
  "where call.callId == nil && call.intent == .answer {", "where call.intent == .answer {")
f("system-wakes-again", "each try for a call from Siri starts the registration over",
  "if call.waited == 0 { control?.wakeForPush", "if call.waited >= 0 { control?.wakeForPush")
f("system-told-twice", "a call from Siri that was placed is told as failed later",
  "      systemCall = nil\n      // CallKit may", "      // CallKit may")
f("push-clock-named", "a wrong clock isn't learnt from an INVITE that names its push",
  "        clock.callCame(age: age)\n        return (call, .answeredElsewhere)\n", "        return (call, .answeredElsewhere)\n")
f("push-clock-first", "a wrong clock isn't learnt from an INVITE that names none",
  "      clock.callCame(age: age)\n      let call = find", "      let call = find")
f("call-merge-again", "a merge that failed once is never shown by CallKit again",
  "      mergedCalls = []\n      if let first", "      if let first")
f("call-mute-refused-echo", "after a mute CallKit refused once, an unmute on iOS's screen is lost",
  "      call.muteEchoes.remove(at: echo)\n      call.kitMuted", "      _ = echo\n      call.kitMuted")
f("call-hold-refused-echo", "after a hold CallKit refused once, a resume on iOS's screen is lost",
  "      call.holdEchoes.remove(at: echo)\n      call.kitHeld", "      _ = echo\n      call.kitHeld")

# ---- the phone's dialler has the line (IOS-74)

f("call-dialler-hold", "iOS is asked to resume by itself while the phone's dialler has the line",
  "    if !held, !mayLift(call) { return leaveOnHold(call) }\n", "")
f("call-dialler-merge", "the last call of a merge shows as live, and is silent",
  "    if call.keepsQuiet || !mayLift(call) { return leaveOnHold(call) }\n", "    if call.keepsQuiet || !mayLift(call) { return }\n")
f("call-dialler-answer", "iOS is asked to answer by itself while the phone's dialler has the line",
  "      if !call.keepsQuiet || call.isResumed { requestAnswer(call) }", "      if true { requestAnswer(call) }")
f("call-dialler-resume", "Resume does nothing on iOS's screen after the dialler",
  "    call.isResumed = true\n", "")
f("call-dialler-once", "one Resume lets iOS be asked for ever",
  "    call.isResumed = false\n    call.kitHeld = held\n", "    call.kitHeld = held\n")
f("call-dialler-both", "a merge that iOS has on hold shows as live",
  "$0.up && !$0.kitHeld && !$0.leftHeld", "$0.up")
f = file("EngineCalls.swift")
f("hold-kept-heard", "a call kept on hold is heard", "    let on = on || t.keptOnHold\n", "")
f("hold-kept-shown", "a call kept on hold shows as live", "    if t.keptOnHold || merged == .left", "    if merged == .left")
f("hold-kept-silent", "Resume on a call whose hold was refused brings no sound",
  "    keepOthersHeld(t)\n    soundIsBack(t)\n", "    keepOthersHeld(t)\n    mute(t, false)\n    refresh(t)\n")
f("hold-kept-both", "Resume on such a call leaves another one live as well",
  "      try hold(other.id)\n    }\n    // Not before", "      _ = other\n    }\n    // Not before")
f("hold-kept-last", "the last of a merge isn't held for its far end",
  "case .joined: t.heldInMerge = t.keptOnHold", "case .joined: t.heldInMerge = false")
f("hold-kept-told", "the app hears that a call is live, and that it is on hold after",
  "if !t.awaitingMedia, t.state == call.state { host?.emit(call) }", "if !t.awaitingMedia { host?.emit(call) }")
f("hold-kept-early", "Resume that fails leaves a call live and silent",
  "    if t.keptOnHold {\n      if t.hold.isIdle", "    if t.keptOnHold {\n      t.keptOnHold = false\n      if t.hold.isIdle")
f("hold-kept-lost", "Resume just after the other caller left is lost",
  "      if t.leg.merged == .joined, t.leg.state != .paused {\n        // The last", "      if false {\n        // The last")
f("hold-back-tap", "one tap on Resume counts twice",
  "if let back, back.state == .heldByMe { try? takeOffHold(back) }", "if let back, back.state == .heldByMe { try? resume(back.id) }")
f = file("CallCoordinator.swift")
f("call-dialler-group", "iOS is asked to split a merge as the dialler opens",
  "if both.contains(where: { !mayLift($0) }) { last.staysGrouped = first.uuid } else { group(last, with: nil) }", "group(last, with: nil)")
f("call-dialler-group-later", "a merge that was dropped stays on iOS's screen",
  "      grouped.staysGrouped = nil\n      group(grouped, with: nil)\n", "      grouped.staysGrouped = nil\n")
f("call-dialler-moment", "a merge that iOS has on hold looks live until iOS performs it",
  "    if !held, !mayLift(call) { return leaveOnHold(call) }\n    // Joined", "    if !held, !mayLift(call), !call.joining { return leaveOnHold(call) }\n    // Joined")
f("call-dialler-joining", "a merge that iOS has yet to perform looks live as the dialler opens",
  "    calls.filter(\\.joining).forEach(bringUpToDate)\n    dropSystemCall()", "    dropSystemCall()")
f("call-other-lift", "iOS is asked to resume by itself over a mobile call",
  "isNearDialler || hasOtherCall?() == true)", "isNearDialler)")
f("call-other-tap", "Resume does nothing during a mobile call",
  "    return call.isResumed || !(call.keepsQuiet", "    return !(call.keepsQuiet")
f("call-other-answer", "a call answered in the app during a mobile call has no sound",
  "      if !call.keepsQuiet || call.isResumed { requestAnswer(call) }", "      if mayLift(call) { requestAnswer(call) }")
f("call-again-app", "iOS is asked to split two calls that have been merged again",
  "    calls.forEach { $0.staysGrouped = nil }\n    mergedCalls = both\n", "    mergedCalls = both\n")
f("call-again-screen", "the same, merged again on iOS's screen",
  "      calls.forEach { $0.staysGrouped = nil }\n      // It may", "      // It may")
f("call-again-left", "iOS is asked to split a merge that has ended",
  "where other.staysGrouped == call.uuid { other", "where other.staysGrouped == nil { other")
f("call-again-other", "a call that is refused leaves two others merged on iOS's screen",
  "where other.staysGrouped == call.uuid { other", "where other.staysGrouped != nil { other")
f("call-again-lift", "one Resume lets iOS be asked twice for the last one of a merge",
  "    (call.askedToLift, call.isResumed) = (true, false)\n", "    call.askedToLift = true\n")
f = file("EngineCalls.swift")
f("hold-refused-late", "a resume the far end refuses goes out again behind the dialler",
  "if t.leg.state == .resuming { t.hold.ask(false) } else { holdAgain(t) }", "if t.leg.state != .resuming { holdAgain(t) }")
f = file("CallCoordinator.swift")
f("call-again-tap", "a Resume that has done its work counts for a later hold",
  "if !held, !call.leftHeld, call.holdEchoes.isEmpty { call.isResumed = false }", "")
f("call-refused-lift", "iOS refuses Resume, and the call looks live and is silent",
  "      if !held { self?.notLifted(call) }\n", "")
f("call-refused-last", "the same for the last one of a merge",
  "      call.holdEchoes.remove(at: echo)\n      self?.notLifted(call)\n", "      call.holdEchoes.remove(at: echo)\n")
f("call-near-dialler", "a call that begins after the dialler was opened isn't covered",
  "call.keepsQuiet || isNearDialler || has", "call.keepsQuiet || has")
f("call-near-ends", "it is for ever", "call.began < $0 + Self.diallerLasts", "call.began < .infinity || $0 < 0")
f("call-near-begins", "every call counts as one from the start", "    call.began = clock.uptime()\n", "")
