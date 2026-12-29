package com.xart.contacts

/**
 * Deterministic work partition for the 20-engine create coordinator.
 *
 * Pure integer math (no Android dependencies) so the split itself costs
 * microseconds even for 100k contacts and can be reasoned about in isolation.
 *
 * Contract — mirrored 1:1 by `lib/core/gen.dart` (`partitionWork`):
 *  - [count] contacts are split into [engines] contiguous ranges `[start, end)`.
 *  - Balanced: `base = count / engines`, `rem = count % engines`; the first
 *    [rem] engines own `base + 1` contacts, the rest own `base`.
 *  - Ranges never overlap, never leave a gap, and together cover `[0, count)`.
 *  - Name and phone of contact `i` derive from the *global* index `i`, so each
 *    engine always builds exactly its own name/phone range and the
 *    name↔phone pairing cannot drift between engines.
 */
object EnginePartition {

    /** One engine's owned global index range `[start, end)`. [id] is 1-based. */
    data class Range(val id: Int, val start: Int, val end: Int) {
        val size: Int get() = end - start
        val isEmpty: Boolean get() = size <= 0
    }

    fun partition(count: Int, engines: Int = 20): List<Range> {
        require(count >= 0) { "count must be >= 0" }
        require(engines >= 1) { "engines must be >= 1" }
        val base = count / engines
        val rem = count % engines
        val out = ArrayList<Range>(engines)
        var cursor = 0
        for (e in 0 until engines) {
            val size = base + if (e < rem) 1 else 0
            out.add(Range(e + 1, cursor, cursor + size))
            cursor += size
        }
        return out
    }

    /** True when [ranges] cover `[0, count)` exactly once (no overlap, no gap). */
    fun isExact(ranges: List<Range>, count: Int): Boolean {
        if (ranges.isEmpty()) return count == 0
        var cursor = 0
        for (r in ranges) {
            if (r.start != cursor || r.end < r.start) return false
            cursor = r.end
        }
        return cursor == count
    }
}
