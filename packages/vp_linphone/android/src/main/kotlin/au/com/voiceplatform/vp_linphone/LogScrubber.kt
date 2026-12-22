package au.com.voiceplatform.vp_linphone

/**
 * Removes secrets and personal data from a log line before it is written
 * anywhere (spec 22, Diagnostics; APP4, APP9). The same rules are mirrored in
 * Dart (lib/src/log_scrubber.dart), which scrubs the exported bytes again.
 *
 * Removed: SIP Authorization and Proxy-Authorization values, digest
 * parameters (including nextnonce and rspauth), password-like key/value pairs
 * (also as JSON keys), push tokens (pn-prid) and other tokens, bearer tokens,
 * SDES-SRTP keys (`a=crypto` `inline:` key-params),
 * any exact secret registered with [addSecret], email addresses (SIP URIs are
 * kept), and runs of 6 or more digits (phone numbers), which may be broken by
 * up to two spaces, dashes, dots, slashes or brackets. Dotted IPv4 addresses
 * are kept.
 */
class LogScrubber {
    private val secrets = LinkedHashSet<String>()

    /** Registers an exact value (the SIP password, the push token) to remove. */
    @Synchronized
    fun addSecret(value: String?) {
        if (value != null && value.length >= MIN_SECRET_LENGTH) secrets.add(value)
    }

    @Synchronized
    fun clearSecrets() = secrets.clear()

    fun scrub(line: String): String {
        var out = line
        val known = synchronized(this) { secrets.toList() }
        // Exact secrets first, longest first, before any rule can split them.
        for (s in known.sortedByDescending { it.length }) out = out.replace(s, REDACTED)
        for ((regex, replacement) in RULES) out = regex.replace(out, replacement)
        return digits(out)
    }

    companion object {
        const val REDACTED = "[scrubbed]"
        const val NUMBER = "[n]"
        const val EMAIL = "[email]"
        private const val MIN_SECRET_LENGTH = 4

        private val RULES: List<Pair<Regex, String>> = listOf(
            // Whole value of an Authorization or Proxy-Authorization header.
            Regex("""(?i)\b((?:Proxy-)?Authorization\s*:)[^\r\n]*""") to "$1 $REDACTED",
            // Digest parameters wherever they appear (WWW-Authenticate too).
            Regex("""(?i)\b(response|rspauth|nextnonce|cnonce|nonce|opaque|nc)\s*=\s*("[^"]*"|[^,\s;>]+)""") to "$1=$REDACTED",
            // password=..., pass=..., passwd: ..., ha1 = "...", JSON "password":"..."
            Regex("""(?i)\b(password|passwd|pass|pwd|ha1|secret)("?\s*[=:]\s*)("[^"]*"|[^\s,;&>"}]+)""") to "$1$2$REDACTED",
            // RFC 8599 push token. An APNs pn-prid holds two tokens joined by
            // "&" (remote and VoIP), so "&" doesn't end its value (iOS review).
            Regex("""(?i)\b(pn-prid)("?\s*[=:]\s*)("[^"]*"|[^;,\s>"}]+)""") to "$1$2$REDACTED",
            // Other tokens, also as JSON keys.
            Regex("""(?i)\b(pn-prid|prid|token|access_token|refresh_token)("?\s*[=:]\s*)("[^"]*"|[^;,\s>&"}]+)""") to "$1$2$REDACTED",
            Regex("""(?i)\bBearer\s+[A-Za-z0-9._~+/=-]+""") to "Bearer $REDACTED",
            // SDES-SRTP master key and salt (RFC 4568 a=crypto key-params,
            // with any |lifetime|MKI): "inline:<key>" in the SDP (APP13).
            Regex("""(?i)\binline:[^\s;"]+""") to "inline:$REDACTED",
            // Email addresses; a SIP or tel URI's user@host is left alone.
            Regex("""(?<![\w.%+-])(?<!sips:)(?<!sip:)(?<!tel:)[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}""") to EMAIL,
        )

        // Runs of 6 or more digits, allowing up to two of " -()./" between
        // digits (0491 570 737, 0491.570.737, (03) 5550 1201). A dotted IPv4
        // address is kept: it is not a phone number and helps support.
        private const val SEPARATORS = " ()-./"
        private val IPV4 = Regex("""^(25[0-5]|2[0-4]\d|1?\d?\d)(\.(25[0-5]|2[0-4]\d|1?\d?\d)){3}$""")

        private fun isDigit(c: Char) = c in '0'..'9'

        /**
         * The same matches as the Dart rule `\+?\d(?:[ ()\-./]{0,2}\d){5,}`,
         * found in one pass with no regex. Java's regex recursed once per
         * digit there, so an extremely long run of digits overflowed the
         * stack (iOS review, finding 3).
         */
        private fun digits(s: String): String {
            val out = StringBuilder(s.length)
            var copied = 0
            var i = 0
            while (i < s.length) {
                if (!isDigit(s[i])) {
                    i++
                    continue
                }
                val start = if (i > 0 && s[i - 1] == '+') i - 1 else i
                var count = 1
                var end = i + 1 // just after the run's last digit
                while (true) {
                    var k = end
                    while (k < s.length && k - end < 2 && s[k] in SEPARATORS) k++
                    if (k < s.length && isDigit(s[k])) {
                        count++
                        end = k + 1
                    } else {
                        break
                    }
                }
                if (count >= 6) {
                    val run = s.substring(start, end)
                    out.append(s, copied, start).append(if (run.length <= 15 && IPV4.matches(run)) run else NUMBER)
                    copied = end
                }
                i = end
            }
            return out.append(s, copied, s.length).toString()
        }
    }
}
