package com.xart.contacts

import android.content.ContentProviderOperation
import android.content.ContentResolver
import android.provider.ContactsContract
import java.io.File
import java.util.ArrayDeque
import java.util.Collections
import java.util.concurrent.CompletableFuture
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong
import java.util.concurrent.locks.ReentrantLock
import kotlin.concurrent.withLock

/**
 * 20-engine parallel contact creation coordinator.
 *
 * Architecture (logical vs physical parallelism are deliberately separated):
 *  - [EnginePartition] splits `[0, count)` into 20 deterministic, balanced,
 *    non-overlapping ranges. Each logical engine owns exactly one range and
 *    derives its names/phones from the *global* index, so no engine can ever
 *    touch another engine's contacts and name↔phone pairing cannot drift.
 *  - 20 engine threads run concurrently, but all writes go through one bounded
 *    queue drained by a small pool of physical writer threads. The Contacts
 *    provider is a single SQLite database: 20 blind concurrent `applyBatch`
 *    writers would only queue on the same DB lock and slow each other down.
 *    The writer pool size is therefore *adaptive*: it starts at 4 and is
 *    raised/lowered at runtime from measured per-contact batch latency
 *    (AIMD control), bounded to [1, maxWriters]. The goal is maximum verified
 *    contacts/second, not maximum thread count.
 *  - Every batch result is verified per contact: a contact counts as created
 *    only when its raw-insert `ContentProviderResult` carries a real URI.
 *    A failed `applyBatch` is split in half and retried (never blindly
 *    counted as success), down to single contacts.
 *  - Pause / stop / resume: engines check a shared gate between sub-batches;
 *    per-engine cursors are persisted to [stateFile] so an interrupted run
 *    (app killed, stop pressed) can resume without re-creating contacts.
 *    The pre-scan duplicate set also protects the mid-batch kill window.
 *
 * All counters are per-contact exact (created/skipped/failed per engine and
 * global); progress events to Flutter are throttled to ~8/sec so reporting
 * itself never becomes the bottleneck.
 */
class CreateEngine(
    private val resolver: ContentResolver,
    private val idsFile: File,
    private val stateFile: File,
    private val onProgress: (Map<String, Any?>) -> Unit
) {
    companion object {
        const val DEFAULT_ENGINES = 20
        const val MAX_WRITERS = 8
        const val AUTO_WRITERS = 0
        const val DEFAULT_BATCH_SIZE = 100
        const val MIN_BATCH_SIZE = 10
        const val MAX_BATCH_SIZE = 250
        private const val QUEUE_CAPACITY = 256
        private const val PROGRESS_INTERVAL_NS = 120_000_000L // ~8 events/sec
        private const val PERSIST_INTERVAL_NS = 1_000_000_000L
        private const val MARKER_PREFIX = "xArtContacts:"
    }

    enum class Status { IDLE, READY, RUNNING, PAUSED, DONE, STOPPED, ERROR }

    /** Mutable per-engine runtime state. Counters are exact per-contact counts. */
    class EngineState(val id: Int, val start: Int, val end: Int) {
        val created = AtomicLong(0)
        val skipped = AtomicLong(0)
        val failed = AtomicLong(0)
        val processed = AtomicLong(0)
        @Volatile var cursor: Int = start
        @Volatile var status: Status = Status.IDLE
        @Volatile var startNanos: Long = 0L
        @Volatile var endNanos: Long = 0L
        @Volatile var lastError: String? = null
        val size: Int get() = end - start
        fun rate(nowNanos: Long): Double {
            val s = if (startNanos == 0L) return 0.0
            val e = if (endNanos != 0L) endNanos else nowNanos
            val sec = (e - s) / 1e9
            return if (sec > 0) created.get() / sec else 0.0
        }
    }

    private data class RunParams(
        val startPhone: String,
        val baseName: String,
        val count: Int,
        val batchId: String,
        val allowDuplicates: Boolean,
        val firstNumber: Long,
        val phoneLen: Int,
        val marker: String
    )

    private class BatchOutcome(val created: Int, val failed: Int, val rawIds: List<Long>, val error: String?)

    private class WriteBatch(
        val engineId: Int,
        val indices: IntArray,          // global contact indices, in op order
        val ops: ArrayList<ContentProviderOperation>,
        val rawPos: IntArray,           // op position of each raw insert (parallel to indices)
        val keys: ArrayList<String>,    // numberKey per index (parallel to indices)
        val future: CompletableFuture<BatchOutcome>
    )

    // ------------------------------------------------------------ shared run state
    private val cancelRequested = AtomicBoolean(false)
    private val paused = AtomicBoolean(false)
    private val enginesDone = AtomicBoolean(false)
    private val pauseLock = ReentrantLock()
    private val pauseCond = pauseLock.newCondition()

    private val seen: MutableSet<String> = ConcurrentHashMap.newKeySet()
    private val gCreated = AtomicLong(0)
    private val gSkipped = AtomicLong(0)
    private val gFailed = AtomicLong(0)
    private val gProcessed = AtomicLong(0)
    private val runRawIds: MutableList<Long> = Collections.synchronizedList(ArrayList())
    private val idsLock = Any()
    private val persistLock = Any()
    private val emitLock = Any()
    private var lastEmitNanos = 0L
    private var lastPersistNanos = 0L
    @Volatile private var commonStartNanos = 0L

    // Writer slot control (adaptive concurrency).
    private val slotLock = ReentrantLock()
    private val slotCond = slotLock.newCondition()
    @Volatile private var activeWriters = 4
    private var runningWriters = 0 // guarded by slotLock

    // Adaptive batch-size control.
    private val currentBatchSize = AtomicInteger(DEFAULT_BATCH_SIZE)
    private var maxBatchSize = DEFAULT_BATCH_SIZE

    // Adaptive writer stats (guarded by statsLock).
    private val statsLock = ReentrantLock()
    private val latenciesPerContact = ArrayDeque<Double>()
    private var completions = 0
    private var successStreak = 0

    // SOURCE_ID marker fallback (some ROMs drop SOURCE_ID on insert).
    private val markerChecked = AtomicBoolean(false)
    @Volatile private var useNote = false

    // ------------------------------------------------------------ public control
    fun pause() {
        paused.set(true)
    }

    fun resume() {
        paused.set(false)
        pauseLock.withLock { pauseCond.signalAll() }
    }

    fun cancel() {
        cancelRequested.set(true)
        paused.set(false)
        pauseLock.withLock { pauseCond.signalAll() }
    }

    fun isPaused(): Boolean = paused.get()

    // ------------------------------------------------------------ helpers
    private fun numberKey(raw: String): String {
        val d = raw.filter { it.isDigit() }
        return if (d.length > 10) d.takeLast(10) else d
    }

    private fun existingKeys(): HashSet<String> {
        val keys = HashSet<String>()
        resolver.query(
            ContactsContract.CommonDataKinds.Phone.CONTENT_URI,
            arrayOf(ContactsContract.CommonDataKinds.Phone.NUMBER), null, null, null
        )?.use { c ->
            val col = c.getColumnIndexOrThrow(ContactsContract.CommonDataKinds.Phone.NUMBER)
            while (c.moveToNext()) {
                val k = numberKey(c.getString(col) ?: "")
                if (k.isNotEmpty()) keys.add(k)
            }
        }
        return keys
    }

    private fun phoneFor(p: RunParams, globalIndex: Int): String =
        (p.firstNumber + globalIndex).toString().padStart(p.phoneLen, '0')

    private fun nameFor(p: RunParams, globalIndex: Int): String {
        val b = p.baseName.trim()
        if (b.isEmpty()) return "xArt Contact ${globalIndex + 1}"
        return if (globalIndex == 0) b else "$b ${globalIndex + 1}"
    }

    private fun appendIds(ids: List<Long>) {
        if (ids.isEmpty()) return
        synchronized(idsLock) {
            try {
                idsFile.appendText(ids.joinToString("\n", postfix = "\n"))
            } catch (_: Exception) {
            }
        }
        runRawIds.addAll(ids)
    }

    private fun countAlive(ids: List<Long>): Int {
        if (ids.isEmpty()) return 0
        var alive = 0
        ids.chunked(500).forEach { chunk ->
            resolver.query(
                ContactsContract.RawContacts.CONTENT_URI, arrayOf(ContactsContract.RawContacts._ID),
                "${ContactsContract.RawContacts._ID} IN (${chunk.joinToString(",")}) AND ${ContactsContract.RawContacts.DELETED}=0",
                null, null
            )?.use { c -> while (c.moveToNext()) alive++ }
        }
        return alive
    }

    // ------------------------------------------------------------ op building
    private fun rawUri() = ContactsContract.RawContacts.CONTENT_URI
        .buildUpon().appendQueryParameter(ContactsContract.CALLER_IS_SYNCADAPTER, "true").build()

    private fun dataUri() = ContactsContract.Data.CONTENT_URI
        .buildUpon().appendQueryParameter(ContactsContract.CALLER_IS_SYNCADAPTER, "true").build()

    /** Builds the 3 (or 4 with Note fallback) ops per contact. No duplicate filtering here. */
    private fun buildOps(indices: IntArray, p: RunParams): Triple<ArrayList<ContentProviderOperation>, IntArray, ArrayList<String>> {
        val ops = ArrayList<ContentProviderOperation>(indices.size * 4)
        val rawPos = IntArray(indices.size)
        val keys = ArrayList<String>(indices.size)
        val raw = rawUri()
        val data = dataUri()
        for (k in indices.indices) {
            val gi = indices[k]
            val phone = phoneFor(p, gi)
            keys.add(numberKey(phone))
            val rawIndex = ops.size
            rawPos[k] = rawIndex
            ops.add(
                ContentProviderOperation.newInsert(raw)
                    .withValue(ContactsContract.RawContacts.ACCOUNT_TYPE, null)
                    .withValue(ContactsContract.RawContacts.ACCOUNT_NAME, null)
                    .withValue(ContactsContract.RawContacts.AGGREGATION_MODE, ContactsContract.RawContacts.AGGREGATION_MODE_DISABLED)
                    .withValue(ContactsContract.RawContacts.SOURCE_ID, p.marker)
                    .build()
            )
            ops.add(
                ContentProviderOperation.newInsert(data)
                    .withValueBackReference(ContactsContract.Data.RAW_CONTACT_ID, rawIndex)
                    .withValue(ContactsContract.Data.MIMETYPE, ContactsContract.CommonDataKinds.StructuredName.CONTENT_ITEM_TYPE)
                    .withValue(ContactsContract.CommonDataKinds.StructuredName.DISPLAY_NAME, nameFor(p, gi))
                    .build()
            )
            ops.add(
                ContentProviderOperation.newInsert(data)
                    .withValueBackReference(ContactsContract.Data.RAW_CONTACT_ID, rawIndex)
                    .withValue(ContactsContract.Data.MIMETYPE, ContactsContract.CommonDataKinds.Phone.CONTENT_ITEM_TYPE)
                    .withValue(ContactsContract.CommonDataKinds.Phone.NUMBER, phone)
                    .withValue(ContactsContract.CommonDataKinds.Phone.TYPE, ContactsContract.CommonDataKinds.Phone.TYPE_MOBILE)
                    .build()
            )
            if (useNote) {
                ops.add(
                    ContentProviderOperation.newInsert(data)
                        .withValueBackReference(ContactsContract.Data.RAW_CONTACT_ID, rawIndex)
                        .withValue(ContactsContract.Data.MIMETYPE, ContactsContract.CommonDataKinds.Note.CONTENT_ITEM_TYPE)
                        .withValue(ContactsContract.CommonDataKinds.Note.NOTE, p.marker)
                        .build()
                )
            }
        }
        return Triple(ops, rawPos, keys)
    }

    // ------------------------------------------------------------ writer side
    private fun acquireSlot() {
        slotLock.withLock {
            while (runningWriters >= activeWriters) {
                slotCond.await(100, TimeUnit.MILLISECONDS)
            }
            runningWriters++
        }
    }

    private fun releaseSlot() {
        slotLock.withLock {
            runningWriters--
            slotCond.signalAll()
        }
    }

    private fun onBatchSuccess(latencyMs: Double, batchSize: Int) {
        statsLock.withLock {
            val perContact = if (batchSize > 0) latencyMs / batchSize else latencyMs
            latenciesPerContact.addLast(perContact)
            if (latenciesPerContact.size > 60) latenciesPerContact.removeFirst()
            completions++
            successStreak++
            if (successStreak >= 15) {
                successStreak = 0
                if (currentBatchSize.get() < maxBatchSize) {
                    currentBatchSize.set(minOf(maxBatchSize, currentBatchSize.get() + 10))
                }
            }
            if (completions % 20 == 0 && latenciesPerContact.size >= 10) {
                val avg = latenciesPerContact.average()
                if (avg > 7.0 && activeWriters > 1) {
                    activeWriters-- // provider is saturated: fewer writers, less contention
                } else if (avg < 1.8 && activeWriters < MAX_WRITERS) {
                    activeWriters++ // provider has headroom: more writers
                }
            }
        }
    }

    private fun onBatchFailure() {
        statsLock.withLock {
            successStreak = 0
            val cur = currentBatchSize.get()
            if (cur > MIN_BATCH_SIZE) currentBatchSize.set(maxOf(MIN_BATCH_SIZE, cur / 2))
        }
    }

    private fun checkMarkerOnce(marker: String) {
        if (!markerChecked.compareAndSet(false, true)) return
        try {
            resolver.query(
                ContactsContract.RawContacts.CONTENT_URI, arrayOf(ContactsContract.RawContacts._ID),
                "${ContactsContract.RawContacts.SOURCE_ID}=?", arrayOf(marker), null
            )?.use { if (it.count == 0) useNote = true }
        } catch (_: Exception) {
        }
    }

    /** Executes one batch; on failure splits in half and retries (never blindly succeeds). */
    private fun execute(batch: WriteBatch, p: RunParams, depth: Int): BatchOutcome {
        val t0 = System.nanoTime()
        try {
            val results = resolver.applyBatch(ContactsContract.AUTHORITY, batch.ops)
            val latencyMs = (System.nanoTime() - t0) / 1e6
            onBatchSuccess(latencyMs, batch.indices.size)
            checkMarkerOnce(p.marker)
            var created = 0
            val ids = ArrayList<Long>()
            for (k in batch.indices.indices) {
                val pos = batch.rawPos[k]
                val id = if (pos < results.size) results[pos]?.uri?.lastPathSegment?.toLongOrNull() else null
                if (id != null) {
                    created++
                    ids.add(id)
                    seen.add(batch.keys[k])
                }
            }
            return BatchOutcome(created, batch.indices.size - created, ids, null)
        } catch (e: Exception) {
            onBatchFailure()
            if (batch.indices.size > 1 && depth < 8) {
                val mid = batch.indices.size / 2
                val leftIdx = batch.indices.copyOfRange(0, mid)
                val rightIdx = batch.indices.copyOfRange(mid, batch.indices.size)
                val (lOps, lPos, lKeys) = buildOps(leftIdx, p)
                val (rOps, rPos, rKeys) = buildOps(rightIdx, p)
                val l = execute(WriteBatch(batch.engineId, leftIdx, lOps, lPos, lKeys, CompletableFuture()), p, depth + 1)
                val r = execute(WriteBatch(batch.engineId, rightIdx, rOps, rPos, rKeys, CompletableFuture()), p, depth + 1)
                val err = l.error ?: r.error
                return BatchOutcome(l.created + r.created, l.failed + r.failed, l.rawIds + r.rawIds, err)
            }
            return BatchOutcome(0, batch.indices.size, emptyList(), e.message ?: e.javaClass.simpleName)
        }
    }

    private fun writerLoop(queue: LinkedBlockingQueue<WriteBatch>, p: RunParams) {
        while (true) {
            val batch = queue.poll(200, TimeUnit.MILLISECONDS)
            if (batch == null) {
                if (enginesDone.get()) return
                continue
            }
            acquireSlot()
            try {
                batch.future.complete(execute(batch, p, 0))
            } catch (e: Exception) {
                batch.future.complete(BatchOutcome(0, batch.indices.size, emptyList(), e.message))
            } finally {
                releaseSlot()
            }
        }
    }

    // ------------------------------------------------------------ engine side
    private fun waitIfPaused(state: EngineState): Boolean {
        while (paused.get() && !cancelRequested.get()) {
            state.status = Status.PAUSED
            pauseLock.withLock { pauseCond.await(200, TimeUnit.MILLISECONDS) }
        }
        if (!cancelRequested.get()) state.status = Status.RUNNING
        return !cancelRequested.get()
    }

    private fun engineLoop(
        state: EngineState,
        p: RunParams,
        queue: LinkedBlockingQueue<WriteBatch>,
        readyLatch: CountDownLatch,
        startLatch: CountDownLatch,
        allStates: List<EngineState>
    ) {
        state.status = Status.READY
        readyLatch.countDown()
        try {
            startLatch.await()
        } catch (_: InterruptedException) {
            state.status = Status.STOPPED
            return
        }
        state.status = Status.RUNNING
        state.startNanos = System.nanoTime()
        try {
            while (state.cursor < state.end) {
                if (cancelRequested.get()) break
                if (!waitIfPaused(state)) break
                val batchEnd = minOf(state.cursor + currentBatchSize.get(), state.end)
                val span = IntArray(batchEnd - state.cursor) { state.cursor + it }
                // Duplicate filtering against the central pre-scan set.
                val keep = ArrayList<Int>(span.size)
                var skippedHere = 0
                if (p.allowDuplicates) {
                    keep.addAll(span.toList())
                } else {
                    for (gi in span) {
                        if (seen.contains(numberKey(phoneFor(p, gi)))) skippedHere++ else keep.add(gi)
                    }
                }
                if (skippedHere > 0) {
                    state.skipped.addAndGet(skippedHere.toLong())
                    gSkipped.addAndGet(skippedHere.toLong())
                }
                if (keep.isNotEmpty()) {
                    val idx = IntArray(keep.size) { keep[it] }
                    val (ops, rawPos, keys) = buildOps(idx, p)
                    val batch = WriteBatch(state.id, idx, ops, rawPos, keys, CompletableFuture())
                    var submitted = false
                    while (!submitted && !cancelRequested.get()) {
                        try {
                            if (queue.offer(batch, 200, TimeUnit.MILLISECONDS)) submitted = true
                        } catch (_: InterruptedException) {
                            break
                        }
                    }
                    if (!submitted) {
                        // Cancelled while waiting for queue space: count as failed, stop.
                        state.failed.addAndGet(idx.size.toLong())
                        gFailed.addAndGet(idx.size.toLong())
                        state.processed.addAndGet(idx.size.toLong())
                        gProcessed.addAndGet(idx.size.toLong())
                        state.cursor = batchEnd
                        break
                    }
                    val outcome = try {
                        batch.future.get()
                    } catch (e: Exception) {
                        BatchOutcome(0, idx.size, emptyList(), e.message)
                    }
                    if (outcome.error != null) state.lastError = outcome.error
                    state.created.addAndGet(outcome.created.toLong())
                    state.failed.addAndGet(outcome.failed.toLong())
                    gCreated.addAndGet(outcome.created.toLong())
                    gFailed.addAndGet(outcome.failed.toLong())
                    appendIds(outcome.rawIds)
                }
                val doneHere = batchEnd - state.cursor
                state.processed.addAndGet(doneHere.toLong())
                gProcessed.addAndGet(doneHere.toLong())
                state.cursor = batchEnd
                emitProgress(p, allStates, false)
                maybePersist(p, allStates)
            }
        } catch (e: Exception) {
            state.lastError = e.message ?: e.javaClass.simpleName
            state.status = Status.ERROR
        }
        state.endNanos = System.nanoTime()
        if (state.status != Status.ERROR) {
            state.status = if (cancelRequested.get()) Status.STOPPED else Status.DONE
        }
        emitProgress(p, allStates, true)
    }

    // ------------------------------------------------------------ progress + persistence
    private fun engineSnapshot(state: EngineState, now: Long): Map<String, Any?> = mapOf(
        "id" to state.id,
        "start" to state.start,
        "end" to state.end,
        "created" to state.created.get(),
        "skipped" to state.skipped.get(),
        "failed" to state.failed.get(),
        "processed" to state.processed.get(),
        "status" to state.status.name,
        "rate" to state.rate(now),
        "elapsedMs" to if (state.startNanos == 0L) 0L else ((if (state.endNanos != 0L) state.endNanos else now) - state.startNanos) / 1_000_000L
    )

    private fun emitProgress(p: RunParams, states: List<EngineState>, force: Boolean) {
        val now = System.nanoTime()
        synchronized(emitLock) {
            if (!force && now - lastEmitNanos < PROGRESS_INTERVAL_NS) return
            lastEmitNanos = now
        }
        val elapsedMs = if (commonStartNanos == 0L) 0.0 else (now - commonStartNanos) / 1e6
        val created = gCreated.get()
        onProgress(
            mapOf(
                "created" to created,
                "skipped" to gSkipped.get(),
                "failed" to gFailed.get(),
                "processed" to gProcessed.get(),
                "rate" to if (elapsedMs > 0) created * 1000.0 / elapsedMs else 0.0,
                "elapsedMs" to elapsedMs.toLong(),
                "paused" to paused.get(),
                "writers" to activeWriters,
                "batchSize" to currentBatchSize.get(),
                "engines" to states.map { engineSnapshot(it, now) }
            )
        )
    }

    private fun maybePersist(p: RunParams, states: List<EngineState>) {
        val now = System.nanoTime()
        synchronized(persistLock) {
            if (now - lastPersistNanos < PERSIST_INTERVAL_NS) return
            lastPersistNanos = now
        }
        persistState(p, states)
    }

    private fun persistState(p: RunParams, states: List<EngineState>) {
        synchronized(persistLock) {
            try {
                val sb = StringBuilder()
                sb.append("batchId=").append(p.batchId).append('\n')
                sb.append("startPhone=").append(p.startPhone).append('\n')
                sb.append("baseName=").append(p.baseName).append('\n')
                sb.append("count=").append(p.count).append('\n')
                sb.append("allowDup=").append(if (p.allowDuplicates) "1" else "0").append('\n')
                for (s in states) sb.append("cursor.").append(s.id).append('=').append(s.cursor).append('\n')
                sb.append("created=").append(gCreated.get()).append('\n')
                sb.append("updated=").append(System.currentTimeMillis()).append('\n')
                val tmp = File(stateFile.parentFile, stateFile.name + ".tmp")
                tmp.writeText(sb.toString())
                if (!tmp.renameTo(stateFile)) stateFile.writeText(sb.toString())
            } catch (_: Exception) {
            }
        }
    }

    fun readRunState(): Map<String, Any?> {
        if (!stateFile.exists()) return emptyMap()
        return try {
            val m = LinkedHashMap<String, String>()
            stateFile.readLines().forEach { line ->
                val i = line.indexOf('=')
                if (i > 0) m[line.substring(0, i)] = line.substring(i + 1)
            }
            if (m.isEmpty()) emptyMap() else m
        } catch (_: Exception) {
            emptyMap()
        }
    }

    fun clearRunState() {
        try {
            stateFile.delete()
        } catch (_: Exception) {
        }
    }

    // ------------------------------------------------------------ main run
    fun run(
        startPhone: String,
        baseName: String,
        count: Int,
        batchId: String,
        allowDuplicates: Boolean,
        engines: Int,
        writers: Int,
        batchSize: Int,
        resume: Boolean
    ): Map<String, Any?> {
        cancelRequested.set(false)
        paused.set(false)
        enginesDone.set(false)
        markerChecked.set(false)
        useNote = false
        gCreated.set(0); gSkipped.set(0); gFailed.set(0); gProcessed.set(0)
        synchronized(runRawIds) { runRawIds.clear() }
        statsLock.withLock {
            latenciesPerContact.clear()
            completions = 0
            successStreak = 0
        }
        val engineCount = engines.coerceIn(1, 64)
        val maxW = MAX_WRITERS
        val startWriters = if (writers in 1..maxW) writers else 4
        activeWriters = startWriters
        maxBatchSize = batchSize.coerceIn(MIN_BATCH_SIZE, MAX_BATCH_SIZE)
        currentBatchSize.set(maxBatchSize)

        val t0 = System.nanoTime()
        val firstNumber = startPhone.toLongOrNull() ?: throw IllegalArgumentException("Phone number is out of range")
        val p = RunParams(
            startPhone, baseName, count, batchId, allowDuplicates,
            firstNumber, startPhone.length, "$MARKER_PREFIX$batchId"
        )

        // 1) Partition (pure integer math, microseconds).
        val partT0 = System.nanoTime()
        val ranges = EnginePartition.partition(count, engineCount)
        val partitionMs = (System.nanoTime() - partT0) / 1e6

        // 2) Prepare: central duplicate pre-scan.
        val prepT0 = System.nanoTime()
        seen.clear()
        seen.addAll(existingKeys())
        val prepMs = (System.nanoTime() - prepT0) / 1e6

        // 3) Engine states (+ resume cursors).
        val states = ranges.map { EngineState(it.id, it.start, it.end) }
        var resumedFrom: Long = 0
        if (resume) {
            val saved = readRunState()
            val ok = saved["startPhone"] == startPhone && saved["baseName"] == baseName &&
                saved["count"] == count.toString() &&
                saved["allowDup"] == (if (allowDuplicates) "1" else "0")
            if (!ok) throw IllegalArgumentException("Saved run does not match these parameters")
            for (s in states) {
                val c = saved["cursor.${s.id}"]?.toIntOrNull()
                if (c != null && c > s.start) {
                    s.cursor = minOf(c, s.end)
                    resumedFrom += (s.cursor - s.start).toLong()
                }
            }
        }
        persistState(p, states)

        // 4) Start writers + engines; release all engines from one common gate.
        val queue = LinkedBlockingQueue<WriteBatch>(QUEUE_CAPACITY)
        val readyLatch = CountDownLatch(states.size)
        val startLatch = CountDownLatch(1)
        val writerPool = Executors.newFixedThreadPool(maxW)
        val enginePool = Executors.newFixedThreadPool(states.size.coerceAtLeast(1))
        repeat(maxW) { writerPool.execute { writerLoop(queue, p) } }
        for (s in states) {
            enginePool.execute { engineLoop(s, p, queue, readyLatch, startLatch, states) }
        }
        readyLatch.await(15, TimeUnit.SECONDS)
        val gateT0 = System.nanoTime()
        startLatch.countDown()
        val gateMs = (System.nanoTime() - gateT0) / 1e6
        commonStartNanos = System.nanoTime()

        enginePool.shutdown()
        enginePool.awaitTermination(Long.MAX_VALUE, TimeUnit.MILLISECONDS)
        enginesDone.set(true)
        writerPool.shutdown()
        writerPool.awaitTermination(60, TimeUnit.SECONDS)

        val totalMs = (System.nanoTime() - t0) / 1e6
        val created = gCreated.get()
        val verified = try {
            countAlive(runRawIds.toList())
        } catch (_: Exception) {
            -1
        }
        val complete = !cancelRequested.get() && states.all { it.status == Status.DONE }
        if (complete) clearRunState() else persistState(p, states)
        emitProgress(p, states, true)

        val firstError = states.firstNotNullOfOrNull { it.lastError }
        return mapOf(
            "requested" to count,
            "created" to created,
            "skipped" to gSkipped.get(),
            "failed" to gFailed.get(),
            "processed" to gProcessed.get(),
            "remaining" to (count - gProcessed.get()).coerceAtLeast(0),
            "elapsedMs" to totalMs.toLong(),
            "rate" to if (totalMs > 0) created * 1000.0 / totalMs else 0.0,
            "stopped" to cancelRequested.get(),
            "error" to firstError,
            "verified" to verified,
            "partitionMs" to partitionMs,
            "prepMs" to prepMs,
            "gateMs" to gateMs,
            "totalMs" to totalMs,
            "avgRate" to if (totalMs > 0) created * 1000.0 / totalMs else 0.0,
            "resumedFrom" to resumedFrom,
            "writers" to activeWriters,
            "writersMax" to maxW,
            "batchSize" to currentBatchSize.get(),
            "engines" to states.map { engineSnapshot(it, System.nanoTime()) }
        )
    }

    // ------------------------------------------------------------ benchmark
    private fun deleteRawIds(ids: List<Long>): Pair<Int, Int> {
        if (ids.isEmpty()) return Pair(0, 0)
        val raw = ContactsContract.RawContacts.CONTENT_URI
        val rawSync = raw.buildUpon().appendQueryParameter(ContactsContract.CALLER_IS_SYNCADAPTER, "true").build()
        fun batchDelete(uri: android.net.Uri, chunk: List<Long>) {
            try {
                val ops = ArrayList<ContentProviderOperation>()
                ops.add(ContentProviderOperation.newDelete(uri).withSelection("${ContactsContract.RawContacts._ID} IN (${chunk.joinToString(",")})", null).build())
                resolver.applyBatch(ContactsContract.AUTHORITY, ops)
            } catch (_: Exception) {
            }
        }
        ids.chunked(400).forEach { batchDelete(rawSync, it) }
        val remaining1 = ids.filter { countAlive(listOf(it)) > 0 }
        remaining1.chunked(400).forEach { batchDelete(raw, it) }
        val remaining = countAlive(ids)
        return Pair(ids.size - remaining, remaining)
    }

    fun benchmark(
        sizes: List<Int>,
        startPhone: String,
        baseName: String,
        allowDuplicates: Boolean,
        writers: Int,
        batchSize: Int
    ): Map<String, Any?> {
        val rows = ArrayList<Map<String, Any?>>()
        val sb = StringBuilder()
        sb.append("xArt Contacts benchmark\n")
        sb.append("time=").append(System.currentTimeMillis()).append('\n')
        sb.append("startPhone=").append(startPhone).append('\n')
        sb.append("writers=").append(writers).append(" batchSize=").append(batchSize).append('\n')
        for (n in sizes) {
            if (cancelRequested.get()) break
            val r = run(startPhone, baseName, n, "bench_${System.currentTimeMillis()}_$n", allowDuplicates, DEFAULT_ENGINES, writers, batchSize, false)
            val ids = synchronized(runRawIds) { ArrayList(runRawIds) }
            val (deleted, remaining) = deleteRawIds(ids)
            val row = mapOf(
                "count" to n,
                "created" to r["created"],
                "verified" to r["verified"],
                "failed" to r["failed"],
                "skipped" to r["skipped"],
                "totalMs" to r["totalMs"],
                "partitionMs" to r["partitionMs"],
                "prepMs" to r["prepMs"],
                "rate" to r["rate"],
                "writers" to r["writers"],
                "batchSize" to r["batchSize"],
                "deleted" to deleted,
                "remaining" to remaining,
                "engines" to r["engines"]
            )
            rows.add(row)
            sb.append(
                "count=$n created=${r["created"]} verified=${r["verified"]} failed=${r["failed"]} " +
                    "totalMs=${r["totalMs"]} rate=${r["rate"]} deleted=$deleted remaining=$remaining\n"
            )
            val engines = r["engines"] as? List<*> ?: emptyList<Any>()
            for (e in engines) {
                if (e is Map<*, *>) {
                    sb.append("  engine ${e["id"]}: created=${e["created"]} failed=${e["failed"]} rate=${e["rate"]} status=${e["status"]}\n")
                }
            }
        }
        clearRunState()
        try {
            File(idsFile.parentFile, "benchmark_report.txt").writeText(sb.toString())
        } catch (_: Exception) {
        }
        return mapOf("rows" to rows, "report" to sb.toString())
    }
}
