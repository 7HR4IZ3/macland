package dev.macland.mockhost

import dev.macland.core.protocol.ProtocolInfo
import java.io.File

/**
 * Usage: mock-host [--port 7420] [--fixtures <file or folder of ax-explorer dumps>] [--no-clock]
 * Defaults to fixtures/ax in the repo.
 */
fun main(args: Array<String>) {
    var port = 7420
    var fixtures: File? = null
    var clock = true
    var i = 0
    while (i < args.size) {
        when (args[i]) {
            "--port" -> port = args[++i].toInt()
            "--fixtures" -> fixtures = File(args[++i])
            "--no-clock" -> clock = false
            else -> { System.err.println("unknown option ${args[i]}"); return }
        }
        i++
    }
    val source = fixtures ?: listOf("fixtures/ax", "../fixtures/ax", "../../fixtures/ax").map(::File).firstOrNull { it.isDirectory }
    val files = when {
        source == null -> emptyList()
        source.isDirectory -> source.listFiles { f -> f.extension == "json" }.orEmpty().sortedBy { it.name }
        else -> listOf(source)
    }
    var nextId = 101
    val windows = files.flatMap { f -> AxDump.load(f, nextId).also { nextId += it.size } }
    val host = MockHost(windows, withClock = clock).start(port)
    println("MACLand mock host · protocol ${ProtocolInfo.MAJOR}.${ProtocolInfo.MINOR} · port ${host.port}")
    windows.forEach { println("  window ${it.info.window_id}: ${it.info.app_name} · ${it.info.title}") }
    if (clock) println("  plus a Clock window that changes every second")
    Thread.currentThread().join()
}
