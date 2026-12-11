package dev.macland.sim

import dev.macland.core.session.ClientAuth
import dev.macland.core.session.PairingLink
import java.io.File
import java.math.BigInteger
import java.net.InetSocketAddress
import java.net.Socket
import java.nio.file.Files
import java.nio.file.attribute.PosixFilePermissions
import java.security.KeyFactory
import java.security.KeyPair
import java.security.KeyPairGenerator
import java.security.MessageDigest
import java.security.Signature
import java.security.cert.CertificateException
import java.security.cert.X509Certificate
import java.security.interfaces.ECPublicKey
import java.security.spec.ECGenParameterSpec
import java.security.spec.PKCS8EncodedKeySpec
import java.security.spec.X509EncodedKeySpec
import java.util.Properties
import javax.net.ssl.SSLContext
import javax.net.ssl.SSLSocket
import javax.net.ssl.X509TrustManager

/**
 * The simulator's side of pairing (D79): an EC P-256 device key and the paired Mac's certificate pin, kept in
 * ~/.macland/desktop-sim (0700, files 0600). The phone apps keep the same things in the Keychain / Keystore.
 */
class Credentials(private val dir: File = File(System.getProperty("user.home"), ".macland/desktop-sim")) {
    /** The paired Mac: where to find it and the SHA-256 of its certificate (DER). */
    data class Host(val name: String, val address: String, val port: Int, val fingerprint: ByteArray)

    val deviceId: String
    private val keys: KeyPair
    var host: Host? = load(); private set
    /** Set by [startPairing]; used for the next Hello only, then [pairingDone] saves the host. */
    private var pending: Pair<Host, ByteArray>? = null

    init {
        dir.mkdirs(); private(dir, "rwx------")
        val idFile = File(dir, "device-id")
        deviceId = idFile.takeIf { it.exists() }?.readText()?.trim()?.takeIf { it.isNotEmpty() }
            ?: ("sim-" + java.util.UUID.randomUUID().toString().take(8)).also { write(idFile, it.toByteArray()) }
        keys = loadKeys() ?: newKeys()
    }

    fun startPairing(link: PairingLink, address: String?) {
        val a = address ?: link.addresses.firstOrNull() ?: throw IllegalArgumentException("pairing link has no address; pass --host")
        pending = Host(link.hostName, a, link.port, link.fingerprint) to link.secret
    }

    /** Where to connect, and the pin to check: the pairing in progress, else the saved host. */
    val target: Host? get() = pending?.first ?: host

    /** What goes in the next Hello. */
    fun auth(): ClientAuth? {
        pending?.let { (_, secret) -> return ClientAuth.Pair(secret, publicKeyX963(), "Desktop Simulator") }
        val h = host ?: return null
        return ClientAuth.Signed(h.fingerprint) { msg -> Signature.getInstance("SHA256withECDSA").run { initSign(keys.private); update(msg); sign() } }
    }

    /**
     * The Mac refused the pairing secret (spent or expired). If this Mac is already paired, carry on with
     * the saved pairing instead of retrying a link that can't work. Returns whether it did.
     */
    fun pairingRefused(): Boolean {
        val (h, _) = pending ?: return false
        val saved = host ?: return false
        if (!saved.fingerprint.contentEquals(h.fingerprint)) return false
        pending = null
        return true
    }

    /** The Mac said PAIRED: keep its pin; the secret was single-use, so later Hellos are signed. */
    fun pairingDone() {
        val (h, _) = pending ?: return
        pending = null; host = h
        val p = Properties().apply {
            setProperty("name", h.name); setProperty("address", h.address); setProperty("port", h.port.toString())
            setProperty("fingerprint", h.fingerprint.joinToString("") { "%02x".format(it) })
        }
        write(File(dir, "host.properties"), java.io.ByteArrayOutputStream().also { p.store(it, null) }.toByteArray())
    }

    /** A TLS 1.3 socket that accepts only the certificate whose SHA-256 is [pin] (no CA, no host name: D33). */
    fun tlsSocket(address: InetSocketAddress, pin: ByteArray, timeoutMs: Int): Socket {
        val trust = object : X509TrustManager {
            override fun getAcceptedIssuers(): Array<X509Certificate> = emptyArray()
            override fun checkClientTrusted(chain: Array<X509Certificate>, authType: String) = throw CertificateException("no client certificates")
            override fun checkServerTrusted(chain: Array<X509Certificate>, authType: String) {
                val leaf = chain.firstOrNull() ?: throw CertificateException("no certificate")
                if (!MessageDigest.isEqual(MessageDigest.getInstance("SHA-256").digest(leaf.encoded), pin)) throw CertificateException("certificate doesn't match the paired Mac")
            }
        }
        val ctx = SSLContext.getInstance("TLSv1.3").apply { init(null, arrayOf(trust), null) }
        val raw = Socket().apply { tcpNoDelay = true; connect(address, timeoutMs) }
        return (ctx.socketFactory.createSocket(raw, address.hostString, address.port, true) as SSLSocket).apply {
            enabledProtocols = arrayOf("TLSv1.3"); soTimeout = timeoutMs; startHandshake(); soTimeout = 0
        }
    }

    /** Uncompressed X9.63 point (0x04 | X | Y), what the host's CryptoKit expects. */
    private fun publicKeyX963(): ByteArray {
        val w = (keys.public as ECPublicKey).w
        fun fixed(b: BigInteger) = b.toByteArray().let { if (it.size > 32) it.copyOfRange(it.size - 32, it.size) else ByteArray(32 - it.size) + it }
        return byteArrayOf(4) + fixed(w.affineX) + fixed(w.affineY)
    }

    private fun load(): Host? {
        val f = File(dir, "host.properties").takeIf { it.exists() } ?: return null
        val p = Properties().apply { f.inputStream().use { load(it) } }
        val fp = p.getProperty("fingerprint")?.chunked(2)?.map { it.toInt(16).toByte() }?.toByteArray() ?: return null
        return Host(p.getProperty("name", ""), p.getProperty("address") ?: return null, p.getProperty("port")?.toIntOrNull() ?: return null, fp)
    }

    private fun loadKeys(): KeyPair? = runCatching {
        val kf = KeyFactory.getInstance("EC")
        KeyPair(kf.generatePublic(X509EncodedKeySpec(File(dir, "device.pub").readBytes())), kf.generatePrivate(PKCS8EncodedKeySpec(File(dir, "device.key").readBytes())))
    }.getOrNull()

    private fun newKeys(): KeyPair = KeyPairGenerator.getInstance("EC").apply { initialize(ECGenParameterSpec("secp256r1")) }.generateKeyPair().also {
        write(File(dir, "device.key"), it.private.encoded); write(File(dir, "device.pub"), it.public.encoded)
    }

    private fun write(f: File, bytes: ByteArray) { f.writeBytes(bytes); private(f, "rw-------") }
    private fun private(f: File, perms: String) { runCatching { Files.setPosixFilePermissions(f.toPath(), PosixFilePermissions.fromString(perms)) } }
}
