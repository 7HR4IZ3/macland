package dev.macland.core.session

import kotlin.io.encoding.Base64
import kotlin.io.encoding.ExperimentalEncodingApi

// Pairing and device authentication, client side (D79). The host's half is host/Sources/MLServer/Security.swift;
// both must build the same DeviceAuth message and read the same pairing link.

/** How this client proves who it is in its Hello. */
sealed interface ClientAuth {
    /** First connection after scanning the pairing QR: the one-time secret and the new device key. */
    class Pair(val secret: ByteArray, val publicKey: ByteArray, val deviceName: String) : ClientAuth

    /** A paired device: signs [DeviceAuth.message] with its device key (ECDSA P-256, DER). */
    class Signed(val hostFingerprint: ByteArray, val sign: (ByteArray) -> ByteArray) : ClientAuth
}

object DeviceAuth {
    /** "macland-auth-v1" 0x00 | host fingerprint (32) | device ID (UTF-8) 0x00 | time (Unix ms, u64 big-endian) */
    fun message(fingerprint: ByteArray, deviceId: String, timeMs: Long): ByteArray {
        val out = ArrayList<Byte>(64 + deviceId.length)
        "macland-auth-v1".encodeToByteArray().forEach { out += it }; out += 0
        fingerprint.forEach { out += it }
        deviceId.encodeToByteArray().forEach { out += it }; out += 0
        for (i in 7 downTo 0) out += (timeMs ushr (i * 8)).toByte()
        return out.toByteArray()
    }
}

/** The pairing QR (D79): macland://pair?v=1&n=<name>&h=<addresses>&p=<port>&f=<fingerprint>&s=<secret>. */
class PairingLink(val hostName: String, val addresses: List<String>, val port: Int, val fingerprint: ByteArray, val secret: ByteArray) {
    companion object {
        @OptIn(ExperimentalEncodingApi::class)
        fun parse(link: String): PairingLink? {
            if (!link.startsWith("macland://pair?")) return null
            val q = link.substringAfter('?').split('&').mapNotNull {
                val i = it.indexOf('='); if (i < 0) null else decode(it.substring(0, i)) to decode(it.substring(i + 1))
            }.toMap()
            if (q["v"] != "1") return null
            val b64 = Base64.UrlSafe.withPadding(Base64.PaddingOption.ABSENT_OPTIONAL)
            val f = q["f"]?.let { runCatching { b64.decode(it) }.getOrNull() } ?: return null
            val s = q["s"]?.let { runCatching { b64.decode(it) }.getOrNull() } ?: return null
            val p = q["p"]?.toIntOrNull() ?: return null
            if (f.size != 32 || s.size != 16 || p !in 1..65535) return null
            return PairingLink(q["n"] ?: "", q["h"].orEmpty().split(',').filter { it.isNotEmpty() }, p, f, s)
        }

        /** Percent-decoding (UTF-8) of one query component; surrogate pairs aren't split (only %XX is). */
        private fun decode(s: String): String {
            val bytes = ArrayList<Byte>(s.length)
            var i = 0
            while (i < s.length) {
                val c = s[i]
                if (c == '%' && i + 2 < s.length) {
                    s.substring(i + 1, i + 3).toIntOrNull(16)?.let { bytes += it.toByte(); i += 3; continue }
                }
                c.toString().encodeToByteArray().forEach { bytes += it }   // '+' stays '+' (URLComponents keeps it)
                i++
            }
            return bytes.toByteArray().decodeToString()
        }
    }
}
