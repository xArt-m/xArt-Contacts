package com.xart.contacts

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class EnginePartitionTest {
    @Test
    fun `10000 contacts split into exactly 20 balanced ranges`() {
        val ranges = EnginePartition.partition(10000, 20)
        assertEquals(20, ranges.size)
        assertTrue(ranges.all { it.size == 500 })
        assertEquals(EnginePartition.Range(1, 0, 500), ranges.first())
        assertEquals(EnginePartition.Range(20, 9500, 10000), ranges.last())
        assertTrue(EnginePartition.isExact(ranges, 10000))
    }

    @Test
    fun `remainder goes to first engines without gaps or overlap`() {
        val ranges = EnginePartition.partition(10001, 20)
        assertEquals(501, ranges.first().size)
        assertTrue(ranges.drop(1).all { it.size == 500 })
        assertEquals(10001, ranges.sumOf { it.size })
        assertTrue(EnginePartition.isExact(ranges, 10001))
    }

    @Test
    fun `small counts leave empty ranges for remaining engines`() {
        val ranges = EnginePartition.partition(7, 20)
        assertEquals(20, ranges.size)
        assertTrue(ranges.take(7).all { it.size == 1 })
        assertTrue(ranges.drop(7).all { it.isEmpty })
        assertTrue(EnginePartition.isExact(ranges, 7))
    }

    @Test
    fun `mandatory benchmark sizes are exact and balanced`() {
        for (n in listOf(500, 1000, 5000, 10000, 100000)) {
            val ranges = EnginePartition.partition(n, 20)
            assertTrue(EnginePartition.isExact(ranges, n))
            assertEquals(n, ranges.sumOf { it.size })
            val sizes = ranges.map { it.size }
            assertTrue(sizes.max() - sizes.min() <= 1)
        }
    }

    @Test(expected = IllegalArgumentException::class)
    fun `negative count is rejected`() {
        EnginePartition.partition(-1, 20)
    }

    @Test(expected = IllegalArgumentException::class)
    fun `zero engines is rejected`() {
        EnginePartition.partition(10, 0)
    }

    @Test
    fun `isExact rejects gaps and overlaps`() {
        assertFalse(EnginePartition.isExact(listOf(EnginePartition.Range(1, 0, 5), EnginePartition.Range(2, 6, 10)), 10))
        assertFalse(EnginePartition.isExact(listOf(EnginePartition.Range(1, 0, 6), EnginePartition.Range(2, 5, 10)), 10))
    }
}
