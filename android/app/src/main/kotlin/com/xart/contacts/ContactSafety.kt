package com.xart.contacts

/** Pure safety checks shared by the Android contact engine and local JVM tests. */
internal object ContactSafety {
    /**
     * An aggregate contact may only be removed if all of its live raw contacts were explicitly
     * selected. Deleting an aggregate otherwise risks deleting a different account's contact.
     */
    fun safeAggregateIds(
        targetRawIds: Set<Long>,
        candidateAggregateIds: List<Long>,
        liveRawContactToAggregate: List<Pair<Long, Long>>,
    ): List<Long> = candidateAggregateIds.distinct().filter { aggregateId ->
        val members = liveRawContactToAggregate.filter { it.second == aggregateId }
        members.isNotEmpty() && members.all { targetRawIds.contains(it.first) }
    }
}
