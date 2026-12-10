package dev.macland.sim

import androidx.compose.ui.window.Window
import androidx.compose.ui.window.application
import dev.macland.ui.PanelPlaceholder

/** Skeleton: opens a window. Phase 1 adds the scene view and mouse-as-head input. */
fun main() = application {
    Window(onCloseRequest = ::exitApplication, title = "MACLand Simulator") {
        PanelPlaceholder("MACLand Simulator")
    }
}
