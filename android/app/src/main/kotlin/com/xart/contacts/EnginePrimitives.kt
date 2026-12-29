package com.xart.contacts

import java.util.ArrayDeque
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicLong

/**
 * Android-free contact identity, naming and accounting primitives.
 *
 * These rules are deliberately outside the Contacts Provider code so they can
 * be tested on a normal JVM. A contact is identified by its global index; its
 * name and phone are derived from that same index. Accounting resolves one
 * index at a time and never counts a whole batch as successful.
 */
object EnginePrimitives {
    const val MARKER_PREFIX = "xArtContacts:"

    enum class Status { CREATED, SKIPPED, FAILED, UNKNOWN }

    data class Contact(
        val index: Int,
        val engineId: Int,
        val phone: String,
        val name: String,
        val operationId: String,
    )

    data class ResolvedContact(
        val contact: Contact,
        val status: Status,
        val rawId: Long? = null,
        val error: String? = null,
    )

    data class CounterSnapshot(
        val created: Long,
        val skipped: Long,
        val failed: Long,
        val unknown: Long,
    ) {
        val processed: Long get() = created + skipped + failed + unknown
    }

    /** Comparable phone key used by the existing UI and delete logic. */
    fun phoneKey(raw: String): String {
        val digits = raw.filter { it in '0'..'9' }
        return if (digits.length > 10) digits.takeLast(10) else digits
    }

    fun phoneAt(firstNumber: Long, phoneLength: Int, globalIndex: Int): String =
        (firstNumber + globalIndex).toString().padStart(phoneLength, '0')

    /** Always returns a non-blank name, even when the base name is empty. */
    fun nameAt(baseName: String, globalIndex: Int): String {
        val base = baseName.trim()
        if (base.isEmpty()) return "xArt Contact ${globalIndex + 1}"
        return if (globalIndex == 0) base else "$base ${globalIndex + 1}"
    }

    /** Unique ownership marker for one contact, stable across resume/retry. */
    fun operationId(batchId: String, globalIndex: Int): String =
        "$MARKER_PREFIX$batchId:$globalIndex"

    fun contact(
        batchId: String,
        engineId: Int,
        firstNumber: Long,
        phoneLength: Int,
        baseName: String,
        globalIndex: Int,
    ): Contact = Contact(
        index = globalIndex,
        engineId = engineId,
        phone = phoneAt(firstNumber, phoneLength, globalIndex),
        name = nameAt(baseName, globalIndex),
        operationId = operationId(batchId, globalIndex),
    )

    fun validateContact(contact: Contact): String? {
        if (contact.index < 0) return "negative contact index"
        if (contact.engineId < 1) return "invalid engine id"
        if (!contact.phone.matches(Regex("\\d{7,15}"))) return "invalid generated phone"
        if (contact.name.isBlank()) return "generated name is empty"
        if (contact.operationId.isBlank()) return "empty operation id"
        return null
    }

    /**
     * Splits real contacts into fixed-size work units without inventing rows.
     * All full units have exactly [batchSize] contacts; only the final unit can
     * be shorter when the requested count is not divisible by the batch size.
     */
    fun batchContacts(contacts: List<Contact>, batchSize: Int): List<List<Contact>> {
        require(batchSize > 0) { "batchSize must be positive" }
        return contacts.chunked(batchSize)
    }

    /**
     * Thread-safe per-index status ledger and counters.
     *
     * `resolve` is the only operation that changes counters. Retrying an index
     * replaces its previous status instead of adding another success, so a
     * failed item can be retried without double-counting it.
     */
    class Accounting {
        private val statuses = ConcurrentHashMap<Int, Status>()
        private val created = AtomicLong(0)
        private val skipped = AtomicLong(0)
        private val failed = AtomicLong(0)
        private val unknown = AtomicLong(0)

        fun statusOf(index: Int): Status? = statuses[index]

        fun snapshot(): CounterSnapshot =
            CounterSnapshot(created.get(), skipped.get(), failed.get(), unknown.get())

        @Synchronized
        fun resolve(index: Int, status: Status): CounterSnapshot {
            val old = statuses.put(index, status)
            if (old == status) return snapshot()
            if (old != null) decrement(old)
            increment(status)
            return snapshot()
        }

        @Synchronized
        fun restore(entries: Map<Int, Status>) {
            statuses.clear()
            created.set(0)
            skipped.set(0)
            failed.set(0)
            unknown.set(0)
            for ((index, status) in entries) {
                statuses[index] = status
                increment(status)
            }
        }

        fun reset() = restore(emptyMap())

        fun entries(): Map<Int, Status> = statuses.toMap()

        private fun increment(status: Status) {
            when (status) {
                Status.CREATED -> created.incrementAndGet()
                Status.SKIPPED -> skipped.incrementAndGet()
                Status.FAILED -> failed.incrementAndGet()
                Status.UNKNOWN -> unknown.incrementAndGet()
            }
        }

        private fun decrement(status: Status) {
            when (status) {
                Status.CREATED -> created.decrementAndGet()
                Status.SKIPPED -> skipped.decrementAndGet()
                Status.FAILED -> failed.decrementAndGet()
                Status.UNKNOWN -> unknown.decrementAndGet()
            }
        }
    }

    /** Instant and average confirmed-success rates, with an explicit reset. */
    class RateMeter(private val windowNanos: Long = 1_000_000_000L) {
        private val lock = Any()
        private val samples = ArrayDeque<Long>()
        private var created = 0L

        fun addCreated(nowNanos: Long) {
            synchronized(lock) {
                created++
                samples.addLast(nowNanos)
                trim(nowNanos)
            }
        }

        fun instantRate(nowNanos: Long): Double {
            synchronized(lock) {
                trim(nowNanos)
                if (samples.isEmpty()) return 0.0
                val elapsed = (nowNanos - samples.first()) / 1e9
                return if (elapsed > 0.000001) samples.size / elapsed else samples.size.toDouble()
            }
        }

        fun averageRate(nowNanos: Long, startedNanos: Long): Double {
            val elapsed = (nowNanos - startedNanos) / 1e9
            if (elapsed <= 0) return 0.0
            synchronized(lock) { return created / elapsed }
        }

        fun reset() {
            synchronized(lock) {
                samples.clear()
                created = 0L
            }
        }

        private fun trim(nowNanos: Long) {
            while (samples.isNotEmpty() && nowNanos - samples.first() > windowNanos) {
                samples.removeFirst()
            }
        }
    }
}
