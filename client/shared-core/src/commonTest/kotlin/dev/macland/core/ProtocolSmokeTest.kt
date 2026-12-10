package dev.macland.core

import dev.macland.core.protocol.Lane
import dev.macland.proto.v1.Kind
import dev.macland.proto.v1.Node
import dev.macland.proto.v1.NodeAction
import kotlin.test.Test
import kotlin.test.assertEquals

/** Proves the Wire codegen pipeline works and sizes match docs/protocol.md. */
class ProtocolSmokeTest {

    @Test
    fun buttonNodeEncodesTo27Bytes() {
        val node = Node(
            id = 412,
            kind = Kind.KIND_BUTTON,
            flags = 0,
            actions = NodeAction.NODE_ACTION_PRESS.value,
            label = "Send",
            x = 12, y = 8, w = 64, h = 24,
            child_count = 0,
            style = 3,
        )
        assertEquals(27, node.encode().size)
        assertEquals(node, Node.ADAPTER.decode(node.encode()))
    }

    @Test
    fun lanesRoundTrip() {
        Lane.entries.forEach { assertEquals(it, Lane.of(it.id)) }
    }
}
