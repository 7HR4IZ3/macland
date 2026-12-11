package dev.macland.core

import dev.macland.core.session.DeviceAuth
import dev.macland.core.session.PairingLink
import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull

/** Same vectors as host/Tests/MLServerTests/AuthTests.swift testSharedVectors (D79). */
class PairingTest {
    private val fp = ByteArray(32) { it.toByte() }
    private val link = "macland://pair?v=1&n=Studio%20Mac&h=192.168.1.5,10.0.0.2&p=7421&f=AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8&s=ZGVmZ2hpamtsbW5vcHFycw"

    @Test fun authMessageMatchesHost() {
        val hex = DeviceAuth.message(fp, "sim-1", 0x0102030405060708).joinToString("") { (it.toInt() and 0xff).toString(16).padStart(2, '0') }
        assertEquals("6d61636c616e642d617574682d763100000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f73696d2d31000102030405060708", hex)
    }

    @Test fun parsesHostLink() {
        val p = assertNotNull(PairingLink.parse(link))
        assertEquals("Studio Mac", p.hostName); assertEquals(listOf("192.168.1.5", "10.0.0.2"), p.addresses); assertEquals(7421, p.port)
        assertContentEquals(fp, p.fingerprint); assertContentEquals(ByteArray(16) { (100 + it).toByte() }, p.secret)
    }

    @Test fun rejectsBadLinks() {
        assertNull(PairingLink.parse("https://example.com/pair?v=1"))
        assertNull(PairingLink.parse(link.replace("v=1", "v=2")))
        assertNull(PairingLink.parse(link.replace("&s=ZGVmZ2hpamtsbW5vcHFycw", "&s=ZGVm")))   // short secret
        assertNull(PairingLink.parse(link.replace("p=7421", "p=0")))
    }
}
