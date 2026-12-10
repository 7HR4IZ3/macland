package dev.macland.core.protocol

import java.util.zip.DataFormatException
import java.util.zip.Deflater
import java.util.zip.Inflater

internal actual object Deflate {
    actual fun compress(data: ByteArray): ByteArray {
        val d = Deflater(Deflater.BEST_SPEED, true)
        try {
            d.setInput(data); d.finish()
            val out = ByteWriter(data.size / 2 + 64)
            val buf = ByteArray(16 * 1024)
            while (!d.finished()) { val n = d.deflate(buf); out.bytes(buf, 0, n) }
            return out.toByteArray()
        } finally { d.end() }
    }

    actual fun decompress(data: ByteArray, size: Int): ByteArray {
        val inf = Inflater(true)
        try {
            inf.setInput(data)
            val out = ByteArray(size)
            var n = 0
            while (n < size) {
                val r = inf.inflate(out, n, size - n)
                if (r == 0 && (inf.finished() || inf.needsInput() || inf.needsDictionary())) break
                n += r
            }
            if (n != size || !inf.finished() && inf.inflate(ByteArray(1)) > 0) throw ProtocolException("snapshot size mismatch")
            return out
        } catch (e: DataFormatException) { throw ProtocolException("bad deflate data", e) } finally { inf.end() }
    }
}
