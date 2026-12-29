package com.xart.contacts

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Regression guard for the v4.2/v4.3 slowdown: a latency-targeted sizer collapsed
 * batches to the minimum when the provider's per-transaction fixed cost F was
 * large, dropping throughput from ~40/s (B=200) to ~4/s (B=10) on the reference
 * device. The sizer must always end up exploiting the best-throughput size.
 */
class BatchSizerTest {

    /** Simulates a provider with fixed cost F ms per transaction + w ms/contact. */
    private fun simulate(sizer: BatchSizer, batches: Int, fixedMs: Double, perContactMs: Double): MutableMap<Int, Double> {
        val rates = mutableMapOf<Int, Double>()
        var size = sizer.current
        repeat(batches) {
            val durationMs = fixedMs + size * perContactMs
            rates[size] = size / (durationMs / 1000.0)
            size = sizer.onBatchDone(size, durationMs)
        }
        return rates
    }

    @Test
    fun fixedCostDominantProvider_picksLargeBatch() {
        // F=2000ms, w=5ms: B=10 -> ~4.9/s (the regression), B=200 -> ~66/s, B=500 -> ~111/s
        val sizer = BatchSizer()
        simulate(sizer, 30, fixedMs = 2000.0, perContactMs = 5.0)
        assertEquals(500, sizer.bestSize)
        assertTrue("bestSize must never collapse to the minimum", sizer.bestSize >= 200)
    }

    @Test
    fun moderateProvider_picksBestMeasuredThroughput() {
        // F=100ms, w=25ms: B=100 -> 38.5/s, B=200 -> 39.2/s, B=500 -> 39.7/s
        val sizer = BatchSizer()
        val rates = simulate(sizer, 12, fixedMs = 100.0, perContactMs = 25.0)
        val expectedBest = rates.entries.maxByOrNull { it.value }!!.key
        assertEquals(expectedBest, sizer.bestSize)
    }

    @Test
    fun fastProvider_staysLarge() {
        // F=20ms, w=2ms: bigger is monotonically better up to the cap
        val sizer = BatchSizer()
        simulate(sizer, 12, fixedMs = 20.0, perContactMs = 2.0)
        assertEquals(500, sizer.bestSize)
    }

    @Test
    fun tailBatchDoesNotPoisonBest() {
        val sizer = BatchSizer()
        // establish a best with a clean full batch at B=200 (batch 1 is the clean re-probe)
        var size = sizer.current
        repeat(2) {
            size = sizer.onBatchDone(size, 200.0 * 25.0) // 40/s at B=200
        }
        val bestBefore = sizer.bestSize
        // a tiny tail batch with a huge duration must not change the best size
        sizer.onBatchDone(attempted = 3, durationMs = 5000.0)
        assertEquals(bestBefore, sizer.bestSize)
    }

    @Test
    fun explorationTriesLargerSizePeriodically() {
        // Provider penalizes batches above 200 (super-linear cost), so best stays 200
        // and the periodic exploration batch (300) must still be attempted.
        val sizer = BatchSizer()
        var size = sizer.current
        var sawExploration = false
        repeat(45) {
            val penalty = if (size > 200) (size - 200) * 50.0 else 0.0
            val durationMs = 100.0 + size * 10.0 + penalty
            val next = sizer.onBatchDone(size, durationMs)
            if (next > size && size >= 200) sawExploration = true
            size = next
        }
        assertEquals(200, sizer.bestSize)
        assertTrue("sizer must periodically probe a larger batch", sawExploration)
    }
}
