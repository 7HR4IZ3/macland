package dev.macland.ui.spike

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicText
import androidx.compose.runtime.Composable
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import dev.macland.ui.panel.Glass
import dev.macland.ui.surface.MetalPanel
import dev.macland.ui.surface.MetalPanelContext
import kotlin.math.roundToInt

// Spike S3 content: text panels laid out in degrees (D37) for the Cardboard test scene.
// Every panel uses "10 dp per degree" unless stated, so a font size of 13 sp is 1.3° tall (em).
// Textures are drawn at [texPxPerDeg] pixels per degree (D49), i.e. density = texPxPerDeg / dpPerDeg.

/** One panel of the S3 scene: where it sits (degrees, metres) and the Compose panel that draws it. */
class S3Panel(
    val name: String,
    val yawDeg: Float,
    val pitchDeg: Float,
    val widthDeg: Float,
    val heightDeg: Float,
    val distanceM: Float,
    val panel: MetalPanel,
)

class S3Scene(context: MetalPanelContext, val texPxPerDeg: Float) {
    private val mode = mutableStateOf("")
    private val tick = mutableIntStateOf(0)

    val panels: List<S3Panel> = listOf(
        make(context, "chart", yaw = -52f, pitch = 0f, wDp = 400, hDp = 300, dpPerDeg = 10f) { EyeChart(mode.value) },
        make(context, "reading", yaw = 0f, pitch = 0f, wDp = 600, hDp = 400, dpPerDeg = 10f) { ReadingWindow() },
        // The real faithful-mode panel, denser than the budget (16 dp per degree): body text ≈ 0.65°.
        make(context, "faithful", yaw = 62f, pitch = 0f, wDp = 960, hDp = 720, dpPerDeg = 16f) {
            Box(Modifier.padding(top = 4.dp)) { BenchWindow(0, tick.intValue) }
        },
    )

    val count: Int get() = panels.size
    fun panel(index: Int): S3Panel = panels[index]

    /** Label of the current render mode, shown in the eye chart header. */
    fun setMode(label: String) { mode.value = label }

    /** One streamed patch for the faithful panel (call at ~30 Hz). */
    fun change() { tick.intValue++ }

    fun close() = panels.forEach { it.panel.close() }

    private fun make(
        context: MetalPanelContext, name: String, yaw: Float, pitch: Float, wDp: Int, hDp: Int, dpPerDeg: Float,
        content: @Composable () -> Unit,
    ): S3Panel {
        val wDeg = wDp / dpPerDeg
        val hDeg = hDp / dpPerDeg
        val density = texPxPerDeg / dpPerDeg
        val panel = MetalPanel(context, (wDp * density).roundToInt(), (hDp * density).roundToInt(), density) {
            Box(Modifier.size(wDp.dp, hDp.dp)) { content() }
        }
        return S3Panel(name, yaw, pitch, wDeg, hDeg, 1.3f, panel)
    }
}

private val white = Color.White
private fun style(sizeDeg: Float, color: Color = white, weight: FontWeight = FontWeight.Normal) =
    TextStyle(color = color, fontSize = (sizeDeg * 10).sp, fontWeight = weight)

/** Rows of text at known angular sizes (em height in degrees). Read the smallest comfortable row. */
@Composable
private fun EyeChart(mode: String) {
    GlassCard {
        Column(Modifier.padding(horizontal = 16.dp, vertical = 12.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
            BasicText("Legibility · $mode", style = style(1.5f, Glass.Accent, FontWeight.SemiBold))
            listOf(0.7f, 0.8f, 0.9f, 1.0f, 1.1f, 1.2f, 1.3f, 1.5f, 1.8f).forEachIndexed { i, deg ->
                Row(verticalAlignment = Alignment.CenterVertically) {
                    BasicText("${'A' + i}", style = style(1.2f, Glass.Dim, FontWeight.SemiBold), modifier = Modifier.width(24.dp))
                    BasicText("${deg}°  Sphinx of black quartz", style = style(deg))
                }
            }
        }
    }
}

/** A Mac window at the D38 budget: 600 pt wide, body text 1.3°, targets ≥ 3°. */
@Composable
private fun ReadingWindow() {
    GlassCard {
        Column(Modifier.padding(16.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                listOf("◀", "▶", "✎", "Aa", "⌗").forEach { Target(it) }
                Spacer(Modifier.width(12.dp))
                Box(Modifier.width(220.dp).height(30.dp).clip(RoundedCornerShape(15.dp)).background(Glass.Hover).padding(horizontal = 12.dp),
                    contentAlignment = Alignment.CenterStart) { BasicText("Search", style = style(1.3f, Glass.Dim)) }
            }
            Spacer(Modifier.height(14.dp))
            Row {
                Column(Modifier.width(170.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    listOf("Groceries", "Flight to Lisbon", "Standup notes", "Book list", "Gift ideas", "Q3 planning").forEachIndexed { i, t ->
                        Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(10.dp)).background(if (i == 1) Glass.Selected else Color.Transparent).padding(horizontal = 8.dp, vertical = 5.dp)) {
                            BasicText(t, style = style(1.3f, weight = FontWeight.Medium), maxLines = 1)
                            BasicText("12/${10 + i}/2026", style = style(1.0f, Glass.Dim), maxLines = 1)
                        }
                    }
                }
                Spacer(Modifier.width(16.dp))
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    BasicText("Flight to Lisbon", style = style(2.0f, weight = FontWeight.SemiBold))
                    BasicText(
                        "Check in opens 24 hours before departure. Bring the passport, the charger and the " +
                            "headphones. Terminal 2, gate closes 20 minutes before take-off. Hotel is near " +
                            "Rossio; breakfast from 7:00.",
                        style = style(1.3f),
                    )
                    BasicText("Secondary text at 1.0°: last edited today at 18:42", style = style(1.0f, Glass.Dim))
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) { Target("Share", wide = true); Target("Done", wide = true) }
                }
            }
        }
    }
}

/** A dwell target 3° tall (30 dp), label 1.3°. */
@Composable
private fun Target(label: String, wide: Boolean = false) {
    Box(Modifier.height(30.dp).width(if (wide) 90.dp else 30.dp).clip(RoundedCornerShape(15.dp)).background(Glass.Hover)
        .border(1.dp, Glass.Rim, RoundedCornerShape(15.dp)), contentAlignment = Alignment.Center) {
        BasicText(label, style = style(1.3f, weight = FontWeight.Medium))
    }
}

@Composable
private fun GlassCard(content: @Composable () -> Unit) {
    Box(Modifier.fillMaxSize().clip(RoundedCornerShape(24.dp)).background(Glass.Fill).border(1.dp, Glass.Rim, RoundedCornerShape(24.dp))) { content() }
}
