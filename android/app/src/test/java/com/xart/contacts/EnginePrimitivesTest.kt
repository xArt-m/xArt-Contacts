package com.xart.contacts

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class EnginePrimitivesTest {
    @Test
    fun `name and phone always come from the same global index`() {
        val ranges = EnginePartition.partition(10000, 20)
        val phones = HashSet<String>()
        for (range in ranges) {
            for (index in range.start until range.end) {
                val c = EnginePrimitives.contact("batch", range.id, 9120000000L, 11, "xArt", index)
                assertEquals(index, c.index)
                assertEquals(range.id, c.engineId)
                assertEquals(EnginePrimitives.phoneAt(9120000000L, 11, index), c.phone)
                assertEquals(EnginePrimitives.nameAt("xArt", index), c.name)
                assertTrue(c.name.isNotBlank())
                assertNull(EnginePrimitives.validateContact(c))
                assertTrue(phones.add(c.phone))
            }
        }
        assertEquals(10000, phones.size)
    }

    @Test
    fun `empty base name still produces a non-blank name`() {
        val c = EnginePrimitives.contact("batch", 1, 9120000000L, 11, "  ", 0)
        assertEquals("xArt Contact 1", c.name)
        assertNull(EnginePrimitives.validateContact(c))
    }

    @Test
    fun `operation ids are unique and stable per index`() {
        val a = EnginePrimitives.operationId("batch", 7)
        val b = EnginePrimitives.operationId("batch", 8)
        assertEquals(a, EnginePrimitives.operationId("batch", 7))
        assertTrue(a != b)
        assertTrue(a.startsWith(EnginePrimitives.MARKER_PREFIX))
    }

    @Test
    fun `accounting advances exactly one contact at a time`() {
        val accounting = EnginePrimitives.Accounting()
        val c1 = EnginePrimitives.contact("batch", 1, 9120000000L, 11, "xArt", 0)
        val c2 = EnginePrimitives.contact("batch", 1, 9120000000L, 11, "xArt", 1)
        accounting.resolve(c1.index, EnginePrimitives.Status.CREATED)
        assertEquals(1L, accounting.snapshot().created)
        assertEquals(1L, accounting.snapshot().processed)
        accounting.resolve(c2.index, EnginePrimitives.Status.CREATED)
        assertEquals(2L, accounting.snapshot().created)
        assertEquals(2L, accounting.snapshot().processed)
    }

    @Test
    fun `retry replaces failed status instead of double counting`() {
        val accounting = EnginePrimitives.Accounting()
        accounting.resolve(0, EnginePrimitives.Status.FAILED)
        assertEquals(1L, accounting.snapshot().failed)
        assertEquals(1L, accounting.snapshot().processed)
        accounting.resolve(0, EnginePrimitives.Status.CREATED)
        val snap = accounting.snapshot()
        assertEquals(1L, snap.created)
        assertEquals(0L, snap.failed)
        assertEquals(1L, snap.processed)
        // Resolving the same status again is idempotent.
        accounting.resolve(0, EnginePrimitives.Status.CREATED)
        assertEquals(1L, accounting.snapshot().created)
    }

    @Test
    fun `restore rebuilds counters from persistent ledger`() {
        val accounting = EnginePrimitives.Accounting()
        accounting.restore(mapOf(0 to EnginePrimitives.Status.CREATED, 1 to EnginePrimitives.Status.SKIPPED, 2 to EnginePrimitives.Status.UNKNOWN))
        val snap = accounting.snapshot()
        assertEquals(1L, snap.created)
        assertEquals(1L, snap.skipped)
        assertEquals(1L, snap.unknown)
        assertEquals(3L, snap.processed)
        assertEquals(EnginePrimitives.Status.UNKNOWN, accounting.statusOf(2))
    }

    @Test
    fun `10000 real contacts form exactly 200 batches of 50`() {
        val contacts = (0 until 10000).map {
            EnginePrimitives.contact("batch", 1, 9120000000L, 11, "xArt", it)
        }
        val batches = EnginePrimitives.batchContacts(contacts, 50)
        assertEquals(200, batches.size)
        assertTrue(batches.all { it.size == 50 })
        assertEquals(10000, batches.flatten().size)
        assertEquals(contacts, batches.flatten())
    }

    @Test
    fun `batch remainder is real and never padded`() {
        val contacts = (0 until 101).map {
            EnginePrimitives.contact("batch", 1, 9120000000L, 11, "xArt", it)
        }
        val batches = EnginePrimitives.batchContacts(contacts, 50)
        assertEquals(listOf(50, 50, 1), batches.map { it.size })
        assertEquals(contacts, batches.flatten())
    }

    @Test(expected = IllegalArgumentException::class)
    fun `batch size must be positive`() {
        EnginePrimitives.batchContacts(emptyList(), 0)
    }

    @Test
    fun `rate meter resets between runs`() {
        val meter = EnginePrimitives.RateMeter()
        meter.addCreated(1_000_000_000L)
        meter.addCreated(1_500_000_000L)
        assertTrue(meter.instantRate(2_000_000_000L) > 0)
        meter.reset()
        assertEquals(0.0, meter.instantRate(3_000_000_000L), 0.0001)
        assertEquals(0.0, meter.averageRate(3_000_000_000L, 1_000_000_000L), 0.0001)
    }
}
