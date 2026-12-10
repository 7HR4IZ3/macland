package dev.macland.ui.panel

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.requiredSize
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicText
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import dev.macland.core.session.ViewNode
import dev.macland.proto.v1.Kind
import dev.macland.proto.v1.NodeFlag

// Faithful mode (D43): a streamed Mac window drawn at its own frames, in the liquid glass style (D105).
// The headset renders the same composables into panel textures (Phase 3–4).

object Glass {
    val Fill = Color(0x9418223F)
    val Rim = Color(0x33FFFFFF)
    val RimLit = Color(0x5CFFFFFF)
    val Hover = Color(0x24FFFFFF)
    val Selected = Color(0x33FFFFFF)
    val Accent = Color(0xFF9CC2FF)
    val Dim = Color(0x99FFFFFF)
}

/** Panel chrome around a window's content; [scale] is dp per Mac point. */
@Composable
fun WindowPanel(
    title: String,
    root: ViewNode,
    scale: Float,
    gazeId: Int?,
    focusedId: Int?,
    lit: Boolean,
    modifier: Modifier = Modifier,
    overlay: @Composable () -> Unit = {},
) {
    Column(modifier) {
        BasicText(title, style = TextStyle(color = Glass.Dim, fontSize = 13.sp, fontWeight = FontWeight.Medium), modifier = Modifier.padding(start = 14.dp, bottom = 8.dp))
        Box(
            Modifier.size((root.w * scale).dp, (root.h * scale).dp)
                .clip(RoundedCornerShape(28.dp))
                .background(Brush.linearGradient(listOf(Color(0x24FFFFFF), Color.Transparent), end = Offset(400f, 600f)))
                .background(Glass.Fill)
                .border(1.dp, if (lit) Glass.RimLit else Glass.Rim, RoundedCornerShape(28.dp)),
        ) {
            root.children.forEach { NodeView(it, scale, gazeId, focusedId) }
            overlay()
        }
    }
}

@Composable
private fun NodeView(n: ViewNode, s: Float, gazeId: Int?, focusedId: Int?) {
    val gazed = n.id == gazeId
    val pos = Modifier.offset((n.x * s).dp, (n.y * s).dp).requiredSize((n.w * s).dp.coerceAtLeast(0.dp), (n.h * s).dp.coerceAtLeast(0.dp))
    val textSize = (n.h * s * 0.5f).coerceIn(10f, 26f).sp
    when (n.kind) {
        Kind.KIND_TEXT, Kind.KIND_LINK -> BasicText(
            n.text ?: n.label ?: "", maxLines = 1, overflow = TextOverflow.Ellipsis,
            style = TextStyle(color = if (n.kind == Kind.KIND_LINK) Glass.Accent else Color.White, fontSize = textSize, fontWeight = if (n.h * s > 24) FontWeight.SemiBold else FontWeight.Normal),
            modifier = pos,
        )
        Kind.KIND_BUTTON, Kind.KIND_POPUP -> Box(pos.clip(CircleShape).background(if (gazed) Color(0x3DFFFFFF) else Color(0x1FFFFFFF)), contentAlignment = Alignment.Center) {
            BasicText(n.label ?: "•", maxLines = 1, overflow = TextOverflow.Ellipsis, style = TextStyle(color = Color.White, fontSize = (n.h * s * 0.42f).coerceIn(9f, 18f).sp, fontWeight = FontWeight.Medium))
        }
        Kind.KIND_TOGGLE, Kind.KIND_RADIO -> Row(pos.clip(RoundedCornerShape(50)).background(if (gazed) Glass.Hover else Color.Transparent).padding(start = (6 * s).dp), verticalAlignment = Alignment.CenterVertically) {
            val d = (n.h * s * 0.62f).coerceIn(12f, 26f)
            Box(Modifier.size(d.dp).clip(CircleShape).background(if (n.on == true) Glass.Accent else Color.Transparent).border(1.5.dp, if (n.on == true) Glass.Accent else Glass.Dim, CircleShape), contentAlignment = Alignment.Center) {
                if (n.on == true) Canvas(Modifier.size((d * 0.55f).dp)) {
                    drawLine(Color(0xFF0B1430), Offset(0f, size.height * .55f), Offset(size.width * .38f, size.height * .9f), strokeWidth = 2.2f * density, cap = StrokeCap.Round)
                    drawLine(Color(0xFF0B1430), Offset(size.width * .38f, size.height * .9f), Offset(size.width, size.height * .1f), strokeWidth = 2.2f * density, cap = StrokeCap.Round)
                }
            }
            BasicText(n.label ?: "", maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.padding(start = (10 * s).dp),
                style = TextStyle(color = if (n.on == true) Glass.Dim else Color.White, fontSize = textSize))
        }
        Kind.KIND_TEXT_FIELD, Kind.KIND_TEXT_AREA, Kind.KIND_COMBO_BOX, Kind.KIND_SECURE_FIELD -> {
            val focused = n.id == focusedId
            Box(pos.clip(RoundedCornerShape(50)).background(if (gazed || focused) Color(0x2EFFFFFF) else Color(0x14FFFFFF))
                .border(1.dp, if (focused) Glass.Accent else Color.Transparent, RoundedCornerShape(50)).padding(horizontal = (12 * s).dp), contentAlignment = Alignment.CenterStart) {
                val t = if (n.kind == Kind.KIND_SECURE_FIELD) "" else n.text.orEmpty()
                BasicText(if (t.isEmpty()) n.placeholder ?: n.label ?: "" else t + if (focused) "│" else "", maxLines = 1, overflow = TextOverflow.Ellipsis,
                    style = TextStyle(color = if (t.isEmpty()) Color(0x73FFFFFF) else Color.White, fontSize = textSize))
            }
        }
        Kind.KIND_SLIDER, Kind.KIND_PROGRESS -> Canvas(pos) {
            val f = n.num?.let { val r = it.max - it.min; if (r > 0) ((it.value - it.min) / r).toFloat().coerceIn(0f, 1f) else 0f } ?: 0f
            val y = size.height / 2
            drawLine(Color(0x33FFFFFF), Offset(0f, y), Offset(size.width, y), strokeWidth = 4f * density, cap = StrokeCap.Round)
            drawLine(Glass.Accent, Offset(0f, y), Offset(size.width * f, y), strokeWidth = 4f * density, cap = StrokeCap.Round)
            if (n.kind == Kind.KIND_SLIDER) drawCircle(Color.White, radius = (if (gazed) 9f else 7f) * density, center = Offset(size.width * f, y))
        }
        Kind.KIND_OPAQUE, Kind.KIND_IMAGE -> Canvas(pos.clip(RoundedCornerShape(14.dp)).background(Color(0x14FFFFFF))) {
            // Pixel regions arrive as patches in Phase 2; until then, a quiet placeholder.
            val step = 14f * density
            var x = -size.height
            while (x < size.width) { drawLine(Color(0x12FFFFFF), Offset(x, size.height), Offset(x + size.height, 0f), strokeWidth = 1.5f * density); x += step }
        }
        else -> {
            val bg = when {
                n.kind == Kind.KIND_ROW && n.has(NodeFlag.NODE_FLAG_SELECTED) -> Glass.Selected
                n.kind == Kind.KIND_ROW && gazed -> Glass.Hover
                n.kind == Kind.KIND_TOOLBAR -> Color(0x0DFFFFFF)
                else -> Color.Transparent
            }
            Box(pos.clip(RoundedCornerShape(if (n.kind == Kind.KIND_ROW) 50 else 0)).background(bg)) {
                n.children.forEach { NodeView(it, s, gazeId, focusedId) }
            }
        }
    }
}

/** The reticle: ring + dot with a dark halo (D107), dwell [progress] 0–1. */
@Composable
fun Reticle(progress: Float, modifier: Modifier = Modifier, color: Color = Color.White, size: Dp = 28.dp) {
    Canvas(modifier.size(size)) {
        val r = this.size.minDimension / 2 - 3 * density
        drawCircle(Color(0x8008102A), radius = r, style = androidx.compose.ui.graphics.drawscope.Stroke(6f * density))
        drawCircle(Color(0x4DFFFFFF), radius = r, style = androidx.compose.ui.graphics.drawscope.Stroke(2f * density))
        if (progress > 0f) drawArc(color, -90f, 360f * progress, false, topLeft = Offset(center.x - r, center.y - r), size = androidx.compose.ui.geometry.Size(r * 2, r * 2),
            style = androidx.compose.ui.graphics.drawscope.Stroke(2.5f * density, cap = StrokeCap.Round))
        drawCircle(Color(0x8008102A), radius = 4f * density)
        drawCircle(color, radius = 2.5f * density)
    }
}
