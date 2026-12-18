package org.moonfin.nativevideo

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

class DriverDisplayInventoryTest {
    private fun display(
        id: Int = 7,
        width: Int = 2000,
        height: Int = 810,
        valid: Boolean = true,
        on: Boolean = true,
        privateDisplay: Boolean = false,
    ) = DriverDisplayCandidate(id, width, height, valid, on, privateDisplay)

    private fun qualify(vararg displays: DriverDisplayCandidate, product: String = "aegean_orange") =
        DriverDisplayInventory.qualify(product, displays.toList())

    @Test
    fun `only the exact GM product admits a unique nondefault public panel`() {
        val panel = display(id = 19)
        val result = qualify(display(id = 0), display(id = 4, width = 1920, height = 1080), panel)

        assertTrue(result.available)
        assertEquals("ready", result.reason)
        assertSame(panel, result.candidate)
        assertEquals(19, result.candidate?.displayId)
        assertEquals(2000, result.candidate?.width)
        assertEquals(810, result.candidate?.height)
    }

    @Test
    fun `the known panel does not qualify another vehicle or a case variant`() {
        for (product in listOf("", "unknown", "aegean", "AEGEAN_ORANGE", "aegean_orange_other")) {
            val result = qualify(display(), product = product)
            assertFalse(product, result.available)
            assertEquals(product, "unsupported_product", result.reason)
            assertNull(product, result.candidate)
        }
    }

    @Test
    fun `the default display is never the driver even when it matches`() {
        val result = qualify(display(id = 0))
        assertFalse(result.available)
        assertEquals("not_found", result.reason)
        assertNull(result.candidate)
    }

    @Test
    fun `an empty inventory and a wrong geometry never choose an arbitrary panel`() {
        val empty = qualify()
        assertFalse(empty.available)
        assertEquals("not_found", empty.reason)
        assertNull(empty.candidate)

        val wrong = qualify(display(id = 2, width = 1920, height = 1080), display(id = 3, width = 810, height = 2000))
        assertFalse(wrong.available)
        assertEquals("wrong_geometry", wrong.reason)
        assertNull(wrong.candidate)
    }

    @Test
    fun `the display ID is not a hardcoded fallback`() {
        val result = qualify(display(id = 2, width = 1920, height = 1080), display(id = 11))
        assertTrue(result.available)
        assertEquals(11, result.candidate?.displayId)
    }

    @Test
    fun `two compatible nondefault displays are ambiguous even when one is off`() {
        for (displays in listOf(
            listOf(display(id = 2), display(id = 7)),
            listOf(display(id = 2, on = false), display(id = 7)),
            listOf(display(id = 2, privateDisplay = true), display(id = 7)),
            listOf(display(id = 2, valid = false), display(id = 7)),
            listOf(display(id = 7), display(id = 7)),
        )) {
            val result = DriverDisplayInventory.qualify("aegean_orange", displays)
            assertFalse(displays.toString(), result.available)
            assertEquals(displays.toString(), "ambiguous", result.reason)
            assertNull(displays.toString(), result.candidate)
        }
    }

    @Test
    fun `an off matching target is rejected without substituting a different panel`() {
        val result = qualify(display(on = false), display(id = 2, width = 1920, height = 1080))
        assertFalse(result.available)
        assertEquals("off", result.reason)
        assertNull(result.candidate)
    }

    @Test
    fun `an invalid matching target is rejected`() {
        val result = qualify(display(valid = false))
        assertFalse(result.available)
        assertEquals("invalid_display", result.reason)
        assertNull(result.candidate)
    }

    @Test
    fun `a private matching target is rejected`() {
        val result = qualify(display(privateDisplay = true))
        assertFalse(result.available)
        assertEquals("private_display", result.reason)
        assertNull(result.candidate)
    }

    @Test
    fun `public launch admission queries only the exact qualified id`() {
        val qualified = qualify(display(id = 23))
        val queries = mutableListOf<Int>()
        val admitted = DriverDisplayInventory.admitLaunch(qualified) { id ->
            queries.add(id)
            true
        }
        assertTrue(admitted.available)
        assertEquals("ready", admitted.reason)
        assertSame(qualified.candidate, admitted.candidate)
        assertEquals(listOf(23), queries)
    }

    @Test
    fun `public launch denial rejects a geometrically valid target`() {
        val qualified = qualify(display(id = 23))
        val denied = DriverDisplayInventory.admitLaunch(qualified) { false }
        assertFalse(denied.available)
        assertEquals("launch_denied", denied.reason)
        assertNull(denied.candidate)
    }

    @Test
    fun `a throwing public launch check fails closed`() {
        val denied = DriverDisplayInventory.admitLaunch(qualify(display())) { throw IllegalStateException("denied") }
        assertFalse(denied.available)
        assertEquals("launch_denied", denied.reason)
        assertNull(denied.candidate)
    }

    @Test
    fun `an unqualified target never reaches the public launch check`() {
        val cases = listOf(
            qualify(), qualify(display(id = 0)), qualify(display(privateDisplay = true)),
            qualify(display(on = false)), qualify(display(valid = false)),
            qualify(display(id = 2), display(id = 7)), qualify(display(width = 1920)),
            qualify(display(), product = "other"),
        )
        for (unavailable in cases) {
            val result = DriverDisplayInventory.admitLaunch(unavailable) {
                throw AssertionError("unqualified target queried public launch: $unavailable")
            }
            assertFalse(result.available)
            assertEquals(unavailable.reason, result.reason)
            assertNull(result.candidate)
        }
    }
}
