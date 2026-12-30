package com.xart.contacts

/** Normalize Iranian national and international notation without truncating other countries. */
internal object PhoneNumberKey {
    fun normalize(raw: String): String {
        val digits = raw.filter { it in '0'..'9' }
        return when {
            digits.startsWith("0098") && digits.length == 14 -> "0" + digits.drop(4)
            digits.startsWith("98") && digits.length == 12 -> "0" + digits.drop(2)
            else -> digits
        }
    }

    /** Match imported/generated candidates with a merged, binary-searched range index. */
    fun historicalKeysForCandidates(candidates: Set<String>, ranges: List<Pair<String, Int>>): Set<String> {
        if (candidates.isEmpty() || ranges.isEmpty()) return emptySet()
        val grouped = HashMap<Int, MutableList<LongRange>>()
        for ((oldStart, oldCount) in ranges) {
            if (!oldStart.matches(Regex("\\d{7,15}")) || oldCount < 1) continue
            val first = oldStart.toLongOrNull() ?: continue
            val max = "9".repeat(oldStart.length).toLongOrNull() ?: continue
            val last = first + oldCount - 1
            if (last > max) continue
            val normalizedFirst = normalize(oldStart)
            val normalizedLast = normalize(last.toString().padStart(oldStart.length, '0'))
            if (normalizedFirst.length != normalizedLast.length) continue
            val start = normalizedFirst.toLongOrNull() ?: continue
            val end = normalizedLast.toLongOrNull() ?: continue
            if (start <= end) grouped.getOrPut(normalizedFirst.length) { ArrayList() }.add(start..end)
        }
        val merged = grouped.mapValues { (_, source) ->
            val sorted = source.sortedBy { it.first }
            val result = ArrayList<LongRange>()
            for (range in sorted) {
                val last = result.lastOrNull()
                if (last != null && range.first <= last.last + 1) {
                    result[result.lastIndex] = last.first..maxOf(last.last, range.last)
                } else {
                    result.add(range)
                }
            }
            result
        }
        val matched = HashSet<String>()
        for (key in candidates) {
            val number = key.toLongOrNull() ?: continue
            val rangesForLength = merged[key.length] ?: continue
            var low = 0
            var high = rangesForLength.lastIndex
            while (low <= high) {
                val mid = (low + high) ushr 1
                val range = rangesForLength[mid]
                when {
                    number < range.first -> high = mid - 1
                    number > range.last -> low = mid + 1
                    else -> { matched.add(key); break }
                }
            }
        }
        return matched
    }

    /** Return only prior-created numbers that overlap a requested generation range. */
    fun historicalKeysInRange(startPhone: String, count: Int, ranges: List<Pair<String, Int>>): Set<String> {
        if (!startPhone.matches(Regex("\\d{7,15}")) || count < 1 || ranges.isEmpty()) return emptySet()
        val first = startPhone.toLongOrNull() ?: return emptySet()
        val last = first + count - 1
        val maxForLength = "9".repeat(startPhone.length).toLongOrNull() ?: return emptySet()
        if (last > maxForLength) return emptySet()
        val targetFirstKey = normalize(startPhone)
        val targetLastKey = normalize(last.toString().padStart(startPhone.length, '0'))
        if (targetFirstKey.length != targetLastKey.length) return emptySet()
        val targetFirst = targetFirstKey.toLongOrNull() ?: return emptySet()
        val targetLast = targetLastKey.toLongOrNull() ?: return emptySet()
        val targetLength = targetFirstKey.length

        val overlaps = ArrayList<LongRange>()
        for ((oldStart, oldCount) in ranges) {
            if (!oldStart.matches(Regex("\\d{7,15}")) || oldCount < 1) continue
            val oldFirst = oldStart.toLongOrNull() ?: continue
            val oldMax = "9".repeat(oldStart.length).toLongOrNull() ?: continue
            val oldLast = oldFirst + oldCount - 1
            if (oldLast > oldMax) continue
            val normalizedStart = normalize(oldStart)
            val normalizedEnd = normalize(oldLast.toString().padStart(oldStart.length, '0'))
            if (normalizedStart.length != targetLength || normalizedEnd.length != targetLength) continue
            val from = maxOf(targetFirst, normalizedStart.toLongOrNull() ?: continue)
            val to = minOf(targetLast, normalizedEnd.toLongOrNull() ?: continue)
            if (from <= to) overlaps.add(from..to)
        }

        overlaps.sortBy { it.first }
        val keys = HashSet<String>()
        var mergedStart: Long? = null
        var mergedEnd = 0L
        fun addRange(start: Long, end: Long) {
            for (value in start..end) keys.add(value.toString().padStart(targetLength, '0'))
        }
        for (range in overlaps) {
            val currentStart = mergedStart
            if (currentStart == null) {
                mergedStart = range.first
                mergedEnd = range.last
            } else if (range.first <= mergedEnd + 1) {
                mergedEnd = maxOf(mergedEnd, range.last)
            } else {
                addRange(currentStart, mergedEnd)
                mergedStart = range.first
                mergedEnd = range.last
            }
        }
        mergedStart?.let { addRange(it, mergedEnd) }
        return keys
    }
}
