package dev.macland.sim

import androidx.compose.ui.ExperimentalComposeUiApi
import androidx.compose.ui.ImageComposeScene
import androidx.compose.ui.unit.Density
import dev.macland.ui.panel.PixelWindowPanel
import org.jetbrains.skia.Bitmap
import org.jetbrains.skia.ColorAlphaType
import org.jetbrains.skia.ColorType
import org.jetbrains.skia.EncodedImageFormat
import org.jetbrains.skia.Image
import org.jetbrains.skia.ImageInfo
import java.io.File
import kotlin.math.abs
import kotlin.math.log10
import kotlin.math.max

/**
 * Pixel mode against the real window (D138): renders the first window through the same panel the
 * simulator uses, at the capture's resolution, and compares every opaque pixel of the capture
 * (`screencapture -o -l <window id> real.png`). Writes a heat map of the differences to [diffOut].
 */
@OptIn(ExperimentalComposeUiApi::class)
fun comparePixels(conn: Connection, state: () -> SimState, real: File, diffOut: File, windowId: Int? = null) {
    fun pick(s: SimState) = s.windowIds.indexOfFirst { windowId == null || it == windowId }.takeIf { it >= 0 }
    val end = System.currentTimeMillis() + 15_000
    while (System.currentTimeMillis() < end && pick(state())?.let { state().pixels[state().windowIds[it]] } == null) Thread.sleep(100)
    Thread.sleep(1000)   // a settled frame
    val s = state()
    val i = pick(s) ?: run { println("compare: no window"); conn.stop(); return }
    val root = s.windows[i].second
    val px = s.pixels[s.windowIds[i]] ?: run { println("compare: no pixels"); conn.stop(); return }
    val ref = Image.makeFromEncoded(real.readBytes())
    // Our side at the frame's own resolution (no resampling): density = video pixels per point.
    val density = px.image.width.toFloat() / px.pointsW
    val ow = px.image.width; val oh = px.image.height
    val scene = ImageComposeScene(ow, oh, Density(density)) {
        PixelWindowPanel(null, root, px.image, px.pointsW, px.pointsH, px.cornerRadius, 1f, gazeId = null, lit = false)
    }
    val ours = scene.render()
    scene.close(); conn.stop()
    File(diffOut.path.removeSuffix(".png") + "-ours.png").writeBytes(ours.encodeToData(EncodedImageFormat.PNG)!!.bytes)

    val a = pixels(ref); val b = pixels(ours)
    val w = ref.width; val h = ref.height
    // The capture may be a few pixels smaller (window border): find where it sits in our image.
    fun score(dx: Int, dy: Int, step: Int): Double {
        var n = 0; var sum = 0L
        var y = 0
        while (y < h) {
            var x = 0
            while (x < w) {
                val ox = x + dx; val oy = y + dy
                if (ox in 0 until ow && oy in 0 until oh && (a[(y * w + x) * 4 + 3].toInt() and 0xff) == 255) {
                    val i = (y * w + x) * 4; val j = (oy * ow + ox) * 4
                    for (c in 0..2) sum += abs((a[i + c].toInt() and 0xff) - (b[j + c].toInt() and 0xff))
                    n++
                }
                x += step
            }
            y += step
        }
        return if (n == 0) Double.MAX_VALUE else sum.toDouble() / n
    }
    var best = 0 to 0; var bestScore = Double.MAX_VALUE
    for (dy in -2..(oh - h + 2)) for (dx in -2..(ow - w + 2)) { val sc = score(dx, dy, 3); if (sc < bestScore) { bestScore = sc; best = dx to dy } }
    val (dx, dy) = best
    var n = 0; var sum = 0L; var sq = 0.0; var over8 = 0; var over32 = 0; var worst = 0
    val heat = ByteArray(w * h * 4)
    for (y in 0 until h) for (x in 0 until w) {
        val o = (y * w + x) * 4
        val ox = x + dx; val oy = y + dy
        if ((a[o + 3].toInt() and 0xff) < 255 || ox !in 0 until ow || oy !in 0 until oh) continue   // the capture's transparent parts
        val q = (oy * ow + ox) * 4
        var d = 0
        for (c in 0..2) { val e = abs((a[o + c].toInt() and 0xff) - (b[q + c].toInt() and 0xff)); d = max(d, e); sq += (e * e).toDouble() }
        n++; sum += d; worst = max(worst, d)
        if (d > 8) over8++; if (d > 32) over32++
        val g = ((a[o].toInt() and 0xff) + (a[o + 1].toInt() and 0xff) + (a[o + 2].toInt() and 0xff)) / 12   // dim copy of the capture
        heat[o] = (if (d > 8) 255 else g).toByte(); heat[o + 1] = (if (d > 8) max(0, 255 - d * 4) else g).toByte()
        heat[o + 2] = (if (d > 8) 0 else g).toByte(); heat[o + 3] = 255.toByte()
    }
    val mse = sq / (n * 3.0).coerceAtLeast(1.0)
    val psnr = if (mse == 0.0) Double.POSITIVE_INFINITY else 10 * log10(255.0 * 255.0 / mse)
    println("compare: capture ${w}x$h px, ours ${ow}x$oh px (${"%.1f".format(density)} px/pt, ${"%.0f".format(px.pointsW)}x${"%.0f".format(px.pointsH)} pt; AX says ${root.w}x${root.h}), " +
        "capture sits at +$dx,+$dy, frame #${px.seq}, corner ${"%.1f".format(px.cornerRadius)} pt")
    println("compare: mean diff ${"%.2f".format(sum.toDouble() / n)}, PSNR ${"%.1f".format(psnr)} dB, worst $worst, " +
        "${"%.2f".format(100.0 * over8 / n)}% of pixels off by > 8, ${"%.3f".format(100.0 * over32 / n)}% by > 32")
    val info = ImageInfo(w, h, ColorType.RGBA_8888, ColorAlphaType.UNPREMUL)
    val bmp = Bitmap().apply { allocPixels(info); installPixels(info, heat, w * 4) }
    diffOut.writeBytes(Image.makeFromBitmap(bmp).encodeToData(EncodedImageFormat.PNG)!!.bytes)
    println("compare: differences (red/yellow) over a dimmed capture → ${diffOut.path}")
}

/** RGBA bytes of an image, in sRGB. */
private fun pixels(img: Image): ByteArray {
    // Both sides in sRGB: the capture is in the display's colour space, the stream in sRGB.
    val info = ImageInfo(img.width, img.height, ColorType.RGBA_8888, ColorAlphaType.UNPREMUL, org.jetbrains.skia.ColorSpace.sRGB)
    val bmp = Bitmap().apply { allocPixels(info) }
    img.readPixels(bmp, 0, 0)
    return bmp.readPixels(info, img.width * 4, 0, 0)!!
}
