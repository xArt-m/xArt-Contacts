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
import java.util.concurrent.Semaphore
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong
import java.util.concurrent.locks.ReentrantLock
import kotlin.concurrent.withLock

/**
 * Native 20-logical-engine contact creator.
 *
 * Architecture:
 *  - [EnginePartition] splits `[0, count)` into exactly 20 deterministic,
 *    balanced, non-overlapping ranges before execution. Names and phones are
 *    derived from the global index, so pairing cannot drift between engines.
 *  - 20 logical engine threads wait on one common start gate. They feed one
 *    bounded queue drained by a bounded pool of physical writers. The active
 *    writer count is adaptive (or fixed for benchmarks); 20 logical engines
 *    never means 20 blind Provider writers.
 *  - Every contact is resolved independently. A contact is CREATED only after
 *    a fresh Provider query finds its raw contact, its exact name and its
 *    phone number. Counters are updated one contact at a time, never by batch.
 *  - Pause/resume/cancel are safe at batch boundaries. A per-index persistent
 *    ledger plus unique ownership markers let resume/retry skip successful
 *    contacts and retry only failed/unknown ones without recreating successes.
 */
class CreateEngine(
    private val resolver: ContentResolver,
    private val idsFile: File,
    private val stateFile: File,
    private val onEvent: (String, Map<String, Any?>) -> Unit,
) {
    companion object {
        const val DEFAULT_ENGINES = 20
        const val MAX_WRITERS = 8
        const val AUTO_WRITERS = 0
        const val DEFAULT_BATCH_SIZE = 50
        const val MIN_BATCH_SIZE = 10
        const val MAX_BATCH_SIZE = 250
        const val MAX_CONTACTS = 100000
        private const val QUEUE_CAPACITY = 32
        private const val PROGRESS_INTERVAL_NS = 100_000_000L
        private const val PERSIST_INTERVAL_NS = 2_000_000_000L
        private const val MARKER_PREFIX = EnginePrimitives.MARKER_PREFIX
    }

    enum class Status { IDLE, READY, RUNNING, PAUSED, DONE, STOPPED, ERROR }

    class EngineState(val id: Int, val start: Int, val end: Int) {
        val accounting = EnginePrimitives.Accounting()
        val rateMeter = EnginePrimitives.RateMeter()
        @Volatile var status: Status = Status.IDLE
        @Volatile var startNanos: Long = 0L
        @Volatile var endNanos: Long = 0L
        @Volatile var lastError: String? = null
        @Volatile var baseCreated: Long = 0L
        val size: Int get() = end - start

        fun rate(nowNanos: Long): Double = rateMeter.instantRate(nowNanos)

        fun averageRate(nowNanos: Long): Double {
            if (startNanos == 0L) return 0.0
            val elapsed = (nowNanos - startNanos) / 1e9
            if (elapsed <= 0) return 0.0
            val made = accounting.snapshot().created - baseCreated
            return if (made > 0) made / elapsed else 0.0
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
        val detailedEvents: Boolean,
    )

    private data class LedgerEntry(val status: EnginePrimitives.Status, val rawId: Long?)

    private data class WriteBatch(
        val engineId: Int,
        val contacts: List<EnginePrimitives.Contact>,
        val ops: ArrayList<ContentProviderOperation>,
        val rawPositions: IntArray,
        val future: CompletableFuture<BatchResult>,
    )

    private data class BatchResult(
        val items: List<EnginePrimitives.ResolvedContact>,
        val rawIds: List<Long>,
        val error: String? = null,
        val cancelled: Boolean = false,
        /** Time spent in Provider verification queries, in nanoseconds. */
        val verifyNanos: Long = 0L,
    )

    /** A unit of work prepared before any writer starts. */
    private data class PreparedBatch(val contacts: List<EnginePrimitives.Contact>)

    private data class ContactRows(val name: String?, val phone: String?)

    // ------------------------------------------------------------ shared state
    private val cancelRequested = AtomicBoolean(false)
    private val paused = AtomicBoolean(false)
    private val enginesDone = AtomicBoolean(false)
    private val pauseLock = ReentrantLock()
    private val pauseCond = pauseLock.newCondition()
    private val runLock = Any()
    private var running = false

    private val recordLock = Any()
    private val seen: MutableSet<String> = ConcurrentHashMap.newKeySet()
    private val globalAccounting = EnginePrimitives.Accounting()
    private val globalRate = EnginePrimitives.RateMeter()
    private var activeStates: List<EngineState> = emptyList()
    private var globalBaseCreated = 0L

    private val ledger = ConcurrentHashMap<Int, LedgerEntry>()
    private val ledgerFile by lazy { File(stateFile.parentFile, "engine_ledger.txt") }

    private val idsLock = Any()
    private val pendingIds = ArrayList<Long>()
    private val persistLock = Any()
    private val emitLock = Any()
    private var lastEmitNanos = 0L
    private var lastPersistNanos = 0L
    @Volatile private var commonStartNanos = 0L

    // Adaptive physical writer control (logical engines are not writers).
    private val slotLock = ReentrantLock()
    private val slotCond = slotLock.newCondition()
    @Volatile private var activeWriters = 4
    private var runningWriters = 0
    private val adaptive = AtomicBoolean(true)

    private val currentBatchSize = AtomicInteger(DEFAULT_BATCH_SIZE)
    private var maxBatchSize = DEFAULT_BATCH_SIZE

    private val statsLock = ReentrantLock()
    private val latenciesPerContact = ArrayDeque<Double>()
    private var completions = 0
    private var successStreak = 0

    // Fixed-size batch pipeline metrics. These are measured, not estimated.
    private val completedBatches = AtomicInteger(0)
    private val totalBatches = AtomicInteger(0)
    private val nativeNanos = AtomicLong(0L)
    private val verificationNanos = AtomicLong(0L)
    private val batchPrepareNanos = AtomicLong(0L)

    private val errors = Collections.synchronizedList(ArrayList<String>())

    // ------------------------------------------------------------ public control
    fun pause() {
        paused.set(true)
        emitSnapshot(force = true)
    }

    fun resume() {
        paused.set(false)
        pauseLock.withLock { pauseCond.signalAll() }
        emitSnapshot(force = true)
    }

    fun cancel() {
        cancelRequested.set(true)
        paused.set(false)
        pauseLock.withLock { pauseCond.signalAll() }
        slotLock.withLock { slotCond.signalAll() }
    }

    fun isPaused(): Boolean = paused.get()

    // ------------------------------------------------------------ identity helpers
    private fun contactFor(p: RunParams, engineId: Int, index: Int): EnginePrimitives.Contact =
        EnginePrimitives.contact(p.batchId, engineId, p.firstNumber, p.phoneLen, p.baseName, index)

    private fun existingKeys(): HashSet<String> {
        val keys = HashSet<String>()
        resolver.query(
            ContactsContract.CommonDataKinds.Phone.CONTENT_URI,
            arrayOf(ContactsContract.CommonDataKinds.Phone.NUMBER), null, null, null,
        )?.use { c ->
            val col = c.getColumnIndexOrThrow(ContactsContract.CommonDataKinds.Phone.NUMBER)
            while (c.moveToNext()) {
                val key = EnginePrimitives.phoneKey(c.getString(col) ?: "")
                if (key.isNotEmpty()) keys.add(key)
            }
        }
        return keys
    }

    private fun rawUri() = ContactsContract.RawContacts.CONTENT_URI
        .buildUpon().appendQueryParameter(ContactsContract.CALLER_IS_SYNCADAPTER, "true").build()

    private fun dataUri() = ContactsContract.Data.CONTENT_URI
        .buildUpon().appendQueryParameter(ContactsContract.CALLER_IS_SYNCADAPTER, "true").build()

    /** Four ops per contact: raw row, exact name, phone, unique ownership note. */
    private fun buildOps(contacts: List<EnginePrimitives.Contact>): Pair<ArrayList<ContentProviderOperation>, IntArray> {
        val ops = ArrayList<ContentProviderOperation>(contacts.size * 4)
        val rawPositions = IntArray(contacts.size)
        val raw = rawUri()
        val data = dataUri()
        for (k in contacts.indices) {
            // Contacts are validated once during run preparation. Rebuilding an
            // operation list must not repeat validation for every batch/retry.
            val contact = contacts[k]
            val rawIndex = ops.size
            rawPositions[k] = rawIndex
            ops.add(
                ContentProviderOperation.newInsert(raw)
                    .withValue(ContactsContract.RawContacts.ACCOUNT_TYPE, null)
                    .withValue(ContactsContract.RawContacts.ACCOUNT_NAME, null)
                    .withValue(ContactsContract.RawContacts.AGGREGATION_MODE, ContactsContract.RawContacts.AGGREGATION_MODE_DISABLED)
                    .withValue(ContactsContract.RawContacts.SOURCE_ID, contact.operationId)
                    .withYieldAllowed(false)
                    .build(),
            )
            ops.add(
                ContentProviderOperation.newInsert(data)
                    .withValueBackReference(ContactsContract.Data.RAW_CONTACT_ID, rawIndex)
                    .withValue(ContactsContract.Data.MIMETYPE, ContactsContract.CommonDataKinds.StructuredName.CONTENT_ITEM_TYPE)
                    .withValue(ContactsContract.CommonDataKinds.StructuredName.DISPLAY_NAME, contact.name)
                    .build(),
            )
            ops.add(
                ContentProviderOperation.newInsert(data)
                    .withValueBackReference(ContactsContract.Data.RAW_CONTACT_ID, rawIndex)
                    .withValue(ContactsContract.Data.MIMETYPE, ContactsContract.CommonDataKinds.Phone.CONTENT_ITEM_TYPE)
                    .withValue(ContactsContract.CommonDataKinds.Phone.NUMBER, contact.phone)
                    .withValue(ContactsContract.CommonDataKinds.Phone.TYPE, ContactsContract.CommonDataKinds.Phone.TYPE_MOBILE)
                    .build(),
            )
            ops.add(
                ContentProviderOperation.newInsert(data)
                    .withValueBackReference(ContactsContract.Data.RAW_CONTACT_ID, rawIndex)
                    .withValue(ContactsContract.Data.MIMETYPE, ContactsContract.CommonDataKinds.Note.CONTENT_ITEM_TYPE)
                    .withValue(ContactsContract.CommonDataKinds.Note.NOTE, contact.operationId)
                    .build(),
            )
        }
        return ops to rawPositions
    }

    private fun makeBatch(engineId: Int, contacts: List<EnginePrimitives.Contact>): WriteBatch {
        val (ops, positions) = buildOps(contacts)
        return WriteBatch(engineId, contacts, ops, positions, CompletableFuture())
    }

    // ------------------------------------------------------------ writer slots + adaptation
    private fun acquireSlot(): Boolean {
        slotLock.withLock {
            while (runningWriters >= activeWriters && !cancelRequested.get()) {
                slotCond.await(100, TimeUnit.MILLISECONDS)
            }
            if (cancelRequested.get()) return false
            runningWriters++
            return true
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
            if (!adaptive.get()) return@withLock
            if (successStreak >= 15) {
                successStreak = 0
                if (currentBatchSize.get() < maxBatchSize) {
                    currentBatchSize.set(minOf(maxBatchSize, currentBatchSize.get() + 10))
                }
            }
            if (completions % 20 == 0 && latenciesPerContact.size >= 10) {
                val avg = latenciesPerContact.average()
                val old = activeWriters
                if (avg > 7.0 && activeWriters > 1) activeWriters--
                else if (avg < 1.8 && activeWriters < MAX_WRITERS) activeWriters++
                if (old != activeWriters) slotLock.withLock { slotCond.signalAll() }
            }
        }
    }

    private fun onBatchFailure() {
        statsLock.withLock {
            successStreak = 0
            if (!adaptive.get()) return@withLock
            val cur = currentBatchSize.get()
            if (cur > MIN_BATCH_SIZE) currentBatchSize.set(maxOf(MIN_BATCH_SIZE, cur / 2))
        }
    }

    // ------------------------------------------------------------ Provider verification
    private fun queryRawContact(rawId: Long): Boolean {
        resolver.query(
            ContactsContract.RawContacts.CONTENT_URI,
            arrayOf(ContactsContract.RawContacts._ID),
            "${ContactsContract.RawContacts._ID}=? AND ${ContactsContract.RawContacts.DELETED}=0",
            arrayOf(rawId.toString()), null,
        )?.use { return it.moveToFirst() }
        return false
    }

    private fun readRows(rawId: Long): ContactRows {
        var name: String? = null
        var phone: String? = null
        resolver.query(
            ContactsContract.Data.CONTENT_URI,
            arrayOf(
                ContactsContract.Data.MIMETYPE,
                ContactsContract.CommonDataKinds.StructuredName.DISPLAY_NAME,
                ContactsContract.CommonDataKinds.Phone.NUMBER,
            ),
            "${ContactsContract.Data.RAW_CONTACT_ID}=? AND (${ContactsContract.Data.MIMETYPE}=? OR ${ContactsContract.Data.MIMETYPE}=?)",
            arrayOf(
                rawId.toString(),
                ContactsContract.CommonDataKinds.StructuredName.CONTENT_ITEM_TYPE,
                ContactsContract.CommonDataKinds.Phone.CONTENT_ITEM_TYPE,
            ), null,
        )?.use { c ->
            val typeCol = c.getColumnIndexOrThrow(ContactsContract.Data.MIMETYPE)
            val nameCol = c.getColumnIndexOrThrow(ContactsContract.CommonDataKinds.StructuredName.DISPLAY_NAME)
            val phoneCol = c.getColumnIndexOrThrow(ContactsContract.CommonDataKinds.Phone.NUMBER)
            while (c.moveToNext()) {
                when (c.getString(typeCol)) {
                    ContactsContract.CommonDataKinds.StructuredName.CONTENT_ITEM_TYPE -> name = c.getString(nameCol)
                    ContactsContract.CommonDataKinds.Phone.CONTENT_ITEM_TYPE -> phone = c.getString(phoneCol)
                }
            }
        }
        return ContactRows(name, phone)
    }

    private fun verifyContact(contact: EnginePrimitives.Contact, rawId: Long?): EnginePrimitives.ResolvedContact {
        if (rawId == null || rawId <= 0) {
            return EnginePrimitives.ResolvedContact(
                contact, EnginePrimitives.Status.UNKNOWN,
                error = "Provider returned no raw-contact URI",
            )
        }
        return try {
            if (!queryRawContact(rawId)) {
                EnginePrimitives.ResolvedContact(
                    contact, EnginePrimitives.Status.FAILED, rawId,
                    "Raw contact is not alive after insert",
                )
            } else {
                val rows = readRows(rawId)
                val nameOk = !rows.name.isNullOrBlank() && rows.name == contact.name
                val phoneOk = EnginePrimitives.phoneKey(rows.phone.orEmpty()) == EnginePrimitives.phoneKey(contact.phone)
                when {
                    !nameOk || !phoneOk -> EnginePrimitives.ResolvedContact(
                        contact, EnginePrimitives.Status.FAILED, rawId,
                        "Provider verification failed: name=${rows.name ?: "null"}, phone=${rows.phone ?: "null"}",
                    )
                    else -> EnginePrimitives.ResolvedContact(contact, EnginePrimitives.Status.CREATED, rawId)
                }
            }
        } catch (e: Exception) {
            EnginePrimitives.ResolvedContact(
                contact, EnginePrimitives.Status.UNKNOWN, rawId,
                e.message ?: e.javaClass.simpleName,
            )
        }
    }

    private fun findOwnedRawId(contact: EnginePrimitives.Contact): Long? {
        try {
            resolver.query(
                ContactsContract.RawContacts.CONTENT_URI, arrayOf(ContactsContract.RawContacts._ID),
                "${ContactsContract.RawContacts.SOURCE_ID}=? AND ${ContactsContract.RawContacts.DELETED}=0",
                arrayOf(contact.operationId), null,
            )?.use { if (it.moveToFirst()) return it.getLong(0) }
        } catch (_: Exception) {
        }
        try {
            resolver.query(
                ContactsContract.Data.CONTENT_URI, arrayOf(ContactsContract.Data.RAW_CONTACT_ID),
                "${ContactsContract.Data.MIMETYPE}=? AND ${ContactsContract.CommonDataKinds.Note.NOTE}=?",
                arrayOf(ContactsContract.CommonDataKinds.Note.CONTENT_ITEM_TYPE, contact.operationId), null,
            )?.use { if (it.moveToFirst()) return it.getLong(0) }
        } catch (_: Exception) {
        }
        return null
    }

    private fun findPhoneRawIds(contact: EnginePrimitives.Contact): List<Long> {
        val out = ArrayList<Long>()
        val wanted = EnginePrimitives.phoneKey(contact.phone)
        try {
            resolver.query(
                ContactsContract.CommonDataKinds.Phone.CONTENT_URI,
                arrayOf(ContactsContract.CommonDataKinds.Phone.RAW_CONTACT_ID, ContactsContract.CommonDataKinds.Phone.NUMBER),
                null, null, null,
            )?.use { c ->
                val idCol = c.getColumnIndexOrThrow(ContactsContract.CommonDataKinds.Phone.RAW_CONTACT_ID)
                val numberCol = c.getColumnIndexOrThrow(ContactsContract.CommonDataKinds.Phone.NUMBER)
                while (c.moveToNext()) {
                    if (EnginePrimitives.phoneKey(c.getString(numberCol) ?: "") == wanted) {
                        out.add(c.getLong(idCol))
                    }
                }
            }
        } catch (_: Exception) {
        }
        return out.distinct()
    }

    /** Repairs only missing rows from a partial write; never duplicates a present name/phone. */
    private fun repairContact(contact: EnginePrimitives.Contact, rawId: Long): EnginePrimitives.ResolvedContact? {
        return try {
            val rows = readRows(rawId)
            val ops = ArrayList<ContentProviderOperation>()
            val data = dataUri()
            if (rows.name.isNullOrBlank()) {
                ops.add(
                    ContentProviderOperation.newInsert(data)
                        .withValue(ContactsContract.Data.RAW_CONTACT_ID, rawId)
                        .withValue(ContactsContract.Data.MIMETYPE, ContactsContract.CommonDataKinds.StructuredName.CONTENT_ITEM_TYPE)
                        .withValue(ContactsContract.CommonDataKinds.StructuredName.DISPLAY_NAME, contact.name)
                        .build(),
                )
            }
            if (rows.phone.isNullOrBlank()) {
                ops.add(
                    ContentProviderOperation.newInsert(data)
                        .withValue(ContactsContract.Data.RAW_CONTACT_ID, rawId)
                        .withValue(ContactsContract.Data.MIMETYPE, ContactsContract.CommonDataKinds.Phone.CONTENT_ITEM_TYPE)
                        .withValue(ContactsContract.CommonDataKinds.Phone.NUMBER, contact.phone)
                        .withValue(ContactsContract.CommonDataKinds.Phone.TYPE, ContactsContract.CommonDataKinds.Phone.TYPE_MOBILE)
                        .build(),
                )
            }
            if (ops.isEmpty()) null else {
                resolver.applyBatch(ContactsContract.AUTHORITY, ops)
                verifyContact(contact, rawId)
            }
        } catch (_: Exception) {
            null
        }
    }

    /** Reconciles an uncertain transaction before any retry, preventing duplicates. */
    private fun reconcile(contact: EnginePrimitives.Contact): EnginePrimitives.ResolvedContact? {
        val owned = findOwnedRawId(contact)
        if (owned != null) {
            val verified = verifyContact(contact, owned)
            if (verified.status == EnginePrimitives.Status.FAILED && queryRawContact(owned)) {
                val repaired = repairContact(contact, owned)
                if (repaired != null) return repaired
            }
            return verified
        }
        val candidates = findPhoneRawIds(contact)
        if (candidates.isNotEmpty()) {
            return EnginePrimitives.ResolvedContact(contact, EnginePrimitives.Status.SKIPPED, candidates.first())
        }
        return null
    }

    /** Verifies a whole inserted batch with a small number of Provider queries. */
    private fun verifyBatch(
        contacts: List<EnginePrimitives.Contact>,
        rawIds: List<Long?>,
    ): List<EnginePrimitives.ResolvedContact> {
        val alive = HashSet<Long>()
        val rows = HashMap<Long, ContactRows>()
        val ids = rawIds.filterNotNull().distinct()
        if (ids.isNotEmpty()) {
            ids.chunked(200).forEach { chunk ->
                resolver.query(
                    ContactsContract.RawContacts.CONTENT_URI, arrayOf(ContactsContract.RawContacts._ID),
                    "${ContactsContract.RawContacts._ID} IN (${chunk.joinToString(",")}) AND ${ContactsContract.RawContacts.DELETED}=0",
                    null, null,
                )?.use { c -> while (c.moveToNext()) alive.add(c.getLong(0)) }
            }
            ids.chunked(200).forEach { chunk ->
                resolver.query(
                    ContactsContract.Data.CONTENT_URI,
                    arrayOf(
                        ContactsContract.Data.RAW_CONTACT_ID,
                        ContactsContract.Data.MIMETYPE,
                        ContactsContract.CommonDataKinds.StructuredName.DISPLAY_NAME,
                        ContactsContract.CommonDataKinds.Phone.NUMBER,
                    ),
                    "${ContactsContract.Data.RAW_CONTACT_ID} IN (${chunk.joinToString(",")}) AND (${ContactsContract.Data.MIMETYPE}=? OR ${ContactsContract.Data.MIMETYPE}=?)",
                    arrayOf(
                        ContactsContract.CommonDataKinds.StructuredName.CONTENT_ITEM_TYPE,
                        ContactsContract.CommonDataKinds.Phone.CONTENT_ITEM_TYPE,
                    ), null,
                )?.use { c ->
                    val idCol = c.getColumnIndexOrThrow(ContactsContract.Data.RAW_CONTACT_ID)
                    val typeCol = c.getColumnIndexOrThrow(ContactsContract.Data.MIMETYPE)
                    val nameCol = c.getColumnIndexOrThrow(ContactsContract.CommonDataKinds.StructuredName.DISPLAY_NAME)
                    val phoneCol = c.getColumnIndexOrThrow(ContactsContract.CommonDataKinds.Phone.NUMBER)
                    while (c.moveToNext()) {
                        val id = c.getLong(idCol)
                        val old = rows[id]
                        when (c.getString(typeCol)) {
                            ContactsContract.CommonDataKinds.StructuredName.CONTENT_ITEM_TYPE ->
                                rows[id] = ContactRows(c.getString(nameCol), old?.phone)
                            ContactsContract.CommonDataKinds.Phone.CONTENT_ITEM_TYPE ->
                                rows[id] = ContactRows(old?.name, c.getString(phoneCol))
                        }
                    }
                }
            }
        }
        return contacts.mapIndexed { k, contact ->
            val rawId = rawIds.getOrNull(k)
            if (rawId == null) {
                reconcile(contact) ?: EnginePrimitives.ResolvedContact(
                    contact, EnginePrimitives.Status.UNKNOWN,
                    error = "Provider returned no raw-contact URI",
                )
            } else if (!alive.contains(rawId)) {
                EnginePrimitives.ResolvedContact(
                    contact, EnginePrimitives.Status.FAILED, rawId,
                    "Raw contact is not alive after insert",
                )
            } else {
                val row = rows[rawId] ?: ContactRows(null, null)
                val nameOk = !row.name.isNullOrBlank() && row.name == contact.name
                val phoneOk = EnginePrimitives.phoneKey(row.phone.orEmpty()) == EnginePrimitives.phoneKey(contact.phone)
                when {
                    !nameOk || !phoneOk -> EnginePrimitives.ResolvedContact(
                        contact, EnginePrimitives.Status.FAILED, rawId,
                        "Provider verification failed: name=${row.name ?: "null"}, phone=${row.phone ?: "null"}",
                    )
                    else -> EnginePrimitives.ResolvedContact(contact, EnginePrimitives.Status.CREATED, rawId)
                }
            }
        }
    }

    private fun insertAndGetRawIds(batch: WriteBatch): List<Long?> {
        val results = resolver.applyBatch(ContactsContract.AUTHORITY, batch.ops)
        return batch.contacts.mapIndexed { k, _ ->
            val pos = batch.rawPositions[k]
            if (pos < results.size) results[pos]?.uri?.lastPathSegment?.toLongOrNull() else null
        }
    }

    /** Executes one batch; insert failures are split/reconciled, verification failures never re-insert. */
    private fun execute(batch: WriteBatch, p: RunParams, depth: Int): BatchResult {
        if (cancelRequested.get()) return BatchResult(emptyList(), emptyList(), cancelled = true)
        val insertStarted = System.nanoTime()
        val rawIds = try {
            insertAndGetRawIds(batch)
        } catch (e: Exception) {
            onBatchFailure()
            return handleInsertFailure(batch, p, depth, e)
        }
        onBatchSuccess((System.nanoTime() - insertStarted) / 1e6, batch.contacts.size)
        val verifyStarted = System.nanoTime()
        val items = try {
            verifyBatch(batch.contacts, rawIds)
        } catch (e: Exception) {
            // Rows may already exist. Reconcile without inserting again.
            batch.contacts.mapIndexed { k, contact ->
                reconcile(contact) ?: EnginePrimitives.ResolvedContact(
                    contact, EnginePrimitives.Status.UNKNOWN, rawIds.getOrNull(k),
                    "Verification failed: ${e.message ?: e.javaClass.simpleName}",
                )
            }
        }
        val verifyNanos = System.nanoTime() - verifyStarted
        val createdIds = items.filter { it.status == EnginePrimitives.Status.CREATED }.mapNotNull { it.rawId }
        return BatchResult(items, createdIds, verifyNanos = verifyNanos)
    }

    private fun handleInsertFailure(
        batch: WriteBatch,
        p: RunParams,
        depth: Int,
        cause: Exception,
    ): BatchResult {
        if (batch.contacts.size > 1 && depth < 8) {
            val mid = batch.contacts.size / 2
            val left = execute(makeBatch(batch.engineId, batch.contacts.subList(0, mid)), p, depth + 1)
            val right = execute(makeBatch(batch.engineId, batch.contacts.subList(mid, batch.contacts.size)), p, depth + 1)
            return BatchResult(
                left.items + right.items,
                left.rawIds + right.rawIds,
                left.error ?: right.error ?: cause.message,
                cancelled = left.cancelled || right.cancelled,
                verifyNanos = left.verifyNanos + right.verifyNanos,
            )
        }
        val items = ArrayList<EnginePrimitives.ResolvedContact>(batch.contacts.size)
        val ids = ArrayList<Long>()
        var verifyNanos = 0L
        for (contact in batch.contacts) {
            val existing = reconcile(contact)
            if (existing != null) {
                items.add(existing)
                if (existing.status == EnginePrimitives.Status.CREATED) existing.rawId?.let { ids.add(it) }
                continue
            }
            // One final single-contact insert; reconciliation above prevents duplicates.
            try {
                val single = makeBatch(batch.engineId, listOf(contact))
                val singleRaw = insertAndGetRawIds(single)
                val verifyStarted = System.nanoTime()
                val verified = try {
                    verifyBatch(listOf(contact), singleRaw)
                } finally {
                    verifyNanos += System.nanoTime() - verifyStarted
                }
                items.add(verified[0])
                if (verified[0].status == EnginePrimitives.Status.CREATED) verified[0].rawId?.let { ids.add(it) }
            } catch (e: Exception) {
                val after = reconcile(contact)
                items.add(after ?: EnginePrimitives.ResolvedContact(
                    contact, EnginePrimitives.Status.UNKNOWN,
                    error = e.message ?: cause.message ?: e.javaClass.simpleName,
                ))
            }
        }
        return BatchResult(items, ids, cause.message ?: cause.javaClass.simpleName, verifyNanos = verifyNanos)
    }

    // ------------------------------------------------------------ writer + engine threads
    private fun writerLoop(queue: LinkedBlockingQueue<WriteBatch>, p: RunParams) {
        while (true) {
            if (cancelRequested.get()) {
                while (true) {
                    val cancelled = queue.poll() ?: break
                    cancelled.future.complete(BatchResult(emptyList(), emptyList(), cancelled = true))
                }
                return
            }
            val batch = queue.poll(200, TimeUnit.MILLISECONDS)
            if (batch == null) {
                if (enginesDone.get()) return
                continue
            }
            if (!acquireSlot()) {
                batch.future.complete(BatchResult(emptyList(), emptyList(), cancelled = true))
                continue
            }
            try {
                val result = try {
                    execute(batch, p, 0)
                } catch (e: Exception) {
                    BatchResult(
                        batch.contacts.map { EnginePrimitives.ResolvedContact(it, EnginePrimitives.Status.UNKNOWN, error = e.message) },
                        emptyList(), e.message,
                    )
                }
                batch.future.complete(result)
                if (result.rawIds.isNotEmpty()) synchronized(idsLock) { pendingIds.addAll(result.rawIds) }
            } finally {
                releaseSlot()
            }
        }
    }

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
            var cursor = state.start
            while (cursor < state.end) {
                if (cancelRequested.get()) break
                if (!waitIfPaused(state)) break
                val batchEnd = minOf(cursor + currentBatchSize.get(), state.end)
                val toAttempt = ArrayList<EnginePrimitives.Contact>()
                val oldStatuses = HashMap<Int, EnginePrimitives.Status?>()
                for (index in cursor until batchEnd) {
                    val old = globalAccounting.statusOf(index)
                    if (old == EnginePrimitives.Status.CREATED || old == EnginePrimitives.Status.SKIPPED) continue
                    val contact = contactFor(p, state.id, index)
                    oldStatuses[index] = old
                    if (old == null && !p.allowDuplicates && seen.contains(EnginePrimitives.phoneKey(contact.phone))) {
                        resolveOne(state, contact, null, EnginePrimitives.ResolvedContact(contact, EnginePrimitives.Status.SKIPPED), p)
                        continue
                    }
                    toAttempt.add(contact)
                }
                if (toAttempt.isNotEmpty()) {
                    val batch = makeBatch(state.id, toAttempt)
                    var submitted = false
                    while (!submitted && !cancelRequested.get()) {
                        try {
                            if (queue.offer(batch, 200, TimeUnit.MILLISECONDS)) submitted = true
                        } catch (_: InterruptedException) {
                            break
                        }
                    }
                    if (!submitted) break
                    val result = try {
                        batch.future.get()
                    } catch (e: Exception) {
                        state.lastError = e.message ?: e.javaClass.simpleName
                        break
                    }
                    if (result.cancelled) break
                    val byIndex = result.items.associateBy { it.contact.index }
                    for (contact in toAttempt) {
                        val item = byIndex[contact.index] ?: EnginePrimitives.ResolvedContact(
                            contact, EnginePrimitives.Status.UNKNOWN,
                            error = "Missing per-contact Provider result",
                        )
                        resolveOne(state, contact, oldStatuses[contact.index], item, p)
                    }
                }
                cursor = batchEnd
                flushIds()
                maybePersist(p)
                emitSnapshot(force = false)
            }
        } catch (e: Exception) {
            state.lastError = e.message ?: e.javaClass.simpleName
            state.status = Status.ERROR
            errors.add(state.lastError)
        }
        state.endNanos = System.nanoTime()
        if (state.status != Status.ERROR) {
            state.status = if (cancelRequested.get()) Status.STOPPED else Status.DONE
        }
        flushIds()
        emitSnapshot(force = true)
    }

    /** The sole place where global and per-engine counters advance, one contact at a time. */
    private fun resolveOne(
        state: EngineState,
        contact: EnginePrimitives.Contact,
        oldStatus: EnginePrimitives.Status?,
        item: EnginePrimitives.ResolvedContact,
        p: RunParams,
    ) {
        val now = System.nanoTime()
        synchronized(recordLock) {
            globalAccounting.resolve(contact.index, item.status)
            state.accounting.resolve(contact.index, item.status)
            ledger[contact.index] = LedgerEntry(item.status, item.rawId)
            when (item.status) {
                EnginePrimitives.Status.CREATED -> {
                    seen.add(EnginePrimitives.phoneKey(contact.phone))
                    item.rawId?.let { synchronized(idsLock) { pendingIds.add(it) } }
                    globalRate.addCreated(now)
                    state.rateMeter.addCreated(now)
                }
                EnginePrimitives.Status.SKIPPED -> Unit
                EnginePrimitives.Status.FAILED, EnginePrimitives.Status.UNKNOWN -> {
                    val message = item.error ?: "Provider result was ${item.status.name}"
                    if (state.lastError == null) state.lastError = message
                    errors.add(message)
                }
            }
            if (p.detailedEvents) {
                // Emit while holding the same lock as the counters so detailed
                // events are ordered and each processed value advances by one.
                val global = globalAccounting.snapshot()
                val engine = state.accounting.snapshot()
                onEvent("contactResult", mapOf(
                    "engineId" to state.id,
                    "index" to contact.index,
                    "status" to item.status.name,
                    "rawId" to item.rawId,
                    "error" to item.error,
                    "created" to global.created,
                    "skipped" to global.skipped,
                    "failed" to global.failed,
                    "unknown" to global.unknown,
                    "processed" to global.processed,
                    "engine" to engineSnapshot(state, now),
                ))
            }
        }
    }

    private fun flushIds() {
        synchronized(idsLock) {
            if (pendingIds.isEmpty()) return
            try {
                idsFile.appendText(pendingIds.joinToString("\n", postfix = "\n"))
            } catch (_: Exception) {
            }
            pendingIds.clear()
        }
    }

    private fun countAlive(ids: List<Long>): Int {
        if (ids.isEmpty()) return 0
        var alive = 0
        ids.distinct().chunked(500).forEach { chunk ->
            resolver.query(
                ContactsContract.RawContacts.CONTENT_URI, arrayOf(ContactsContract.RawContacts._ID),
                "${ContactsContract.RawContacts._ID} IN (${chunk.joinToString(",")}) AND ${ContactsContract.RawContacts.DELETED}=0",
                null, null,
            )?.use { c -> while (c.moveToNext()) alive++ }
        }
        return alive
    }

    // ------------------------------------------------------------ snapshots + persistence
    private fun engineSnapshot(state: EngineState, now: Long): Map<String, Any?> {
        val c = state.accounting.snapshot()
        return mapOf(
            "id" to state.id,
            "start" to state.start,
            "end" to state.end,
            "created" to c.created,
            "skipped" to c.skipped,
            "failed" to c.failed,
            "unknown" to c.unknown,
            "processed" to c.processed,
            "status" to state.status.name,
            "rate" to state.rate(now),
            "averageRate" to state.averageRate(now),
            "elapsedMs" to if (state.startNanos == 0L) 0L else ((if (state.endNanos != 0L) state.endNanos else now) - state.startNanos) / 1_000_000L,
            "error" to state.lastError,
        )
    }

    private fun snapshotMap(states: List<EngineState>, now: Long): Map<String, Any?> {
        val snap = globalAccounting.snapshot()
        val elapsedMs = if (commonStartNanos == 0L) 0.0 else (now - commonStartNanos) / 1e6
        val made = snap.created - globalBaseCreated
        val average = if (elapsedMs > 0) made * 1000.0 / elapsedMs else 0.0
        return mapOf(
            "created" to snap.created,
            "skipped" to snap.skipped,
            "failed" to snap.failed,
            "unknown" to snap.unknown,
            "processed" to snap.processed,
            "rate" to globalRate.instantRate(now),
            "averageRate" to average,
            "elapsedMs" to elapsedMs.toLong(),
            "paused" to paused.get(),
            "writers" to activeWriters,
            "batchSize" to currentBatchSize.get(),
            "completedBatches" to completedBatches.get(),
            "totalBatches" to totalBatches.get(),
            "nativeMs" to nativeNanos.get() / 1e6,
            "verificationMs" to verificationNanos.get() / 1e6,
            "batchPrepareMs" to batchPrepareNanos.get() / 1e6,
            "engines" to states.map { engineSnapshot(it, now) },
        )
    }

    private fun emitSnapshot(force: Boolean, states: List<EngineState>? = null) {
        val now = System.nanoTime()
        val currentStates = states ?: activeStates
        if (currentStates.isEmpty()) return
        synchronized(emitLock) {
            if (!force && now - lastEmitNanos < PROGRESS_INTERVAL_NS) return
            lastEmitNanos = now
            synchronized(recordLock) {
                onEvent("creationProgress", snapshotMap(currentStates, now))
            }
        }
    }

    private fun maybePersist(p: RunParams) {
        val now = System.nanoTime()
        synchronized(persistLock) {
            if (now - lastPersistNanos < PERSIST_INTERVAL_NS) return
            lastPersistNanos = now
        }
        persistState(p)
        persistLedger()
    }

    private fun persistState(p: RunParams) {
        synchronized(persistLock) {
            try {
                val sb = StringBuilder()
                sb.append("version=2\n")
                sb.append("batchId=").append(p.batchId).append('\n')
                sb.append("startPhone=").append(p.startPhone).append('\n')
                sb.append("baseName=").append(p.baseName).append('\n')
                sb.append("count=").append(p.count).append('\n')
                sb.append("allowDup=").append(if (p.allowDuplicates) "1" else "0").append('\n')
                val snap = globalAccounting.snapshot()
                sb.append("created=").append(snap.created).append('\n')
                sb.append("skipped=").append(snap.skipped).append('\n')
                sb.append("failed=").append(snap.failed).append('\n')
                sb.append("unknown=").append(snap.unknown).append('\n')
                sb.append("processed=").append(snap.processed).append('\n')
                sb.append("updated=").append(System.currentTimeMillis()).append('\n')
                val tmp = File(stateFile.parentFile, stateFile.name + ".tmp")
                tmp.writeText(sb.toString())
                if (!tmp.renameTo(stateFile)) stateFile.writeText(sb.toString())
            } catch (_: Exception) {
            }
        }
    }

    private fun persistLedger() {
        synchronized(persistLock) {
            try {
                val sb = StringBuilder()
                val entries = ledger.toSortedMap()
                for ((index, entry) in entries) {
                    sb.append(index).append('\t').append(entry.status.name).append('\t')
                        .append(entry.rawId ?: -1L).append('\n')
                }
                val tmp = File(ledgerFile.parentFile, ledgerFile.name + ".tmp")
                tmp.writeText(sb.toString())
                if (!tmp.renameTo(ledgerFile)) ledgerFile.writeText(sb.toString())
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

    private fun loadLedger() {
        ledger.clear()
        if (!ledgerFile.exists()) return
        try {
            ledgerFile.readLines().forEach { line ->
                val parts = line.split('\t')
                if (parts.size < 2) return@forEach
                val index = parts[0].toIntOrNull() ?: return@forEach
                val status = try {
                    EnginePrimitives.Status.valueOf(parts[1])
                } catch (_: Exception) {
                    return@forEach
                }
                val rawId = parts.getOrNull(2)?.toLongOrNull()?.takeIf { it > 0 }
                ledger[index] = LedgerEntry(status, rawId)
            }
        } catch (_: Exception) {
        }
    }

    private fun restoreAccounting(states: List<EngineState>) {
        globalAccounting.restore(ledger.mapValues { it.value.status })
        for (state in states) {
            val entries = HashMap<Int, EnginePrimitives.Status>()
            for ((index, entry) in ledger) {
                if (index >= state.start && index < state.end) entries[index] = entry.status
            }
            state.accounting.restore(entries)
            state.baseCreated = state.accounting.snapshot().created
        }
        globalBaseCreated = globalAccounting.snapshot().created
    }

    private fun createdRawIds(): List<Long> = ledger.values
        .filter { it.status == EnginePrimitives.Status.CREATED }
        .mapNotNull { it.rawId }
        .distinct()

    private fun stateForIndex(index: Int, states: List<EngineState>): EngineState {
        var low = 0
        var high = states.lastIndex
        while (low <= high) {
            val mid = (low + high) / 2
            val state = states[mid]
            when {
                index < state.start -> high = mid - 1
                index >= state.end -> low = mid + 1
                else -> return state
            }
        }
        throw IllegalArgumentException("Contact index $index is outside engine ranges")
    }

    /** Waits only for an explicit user pause/cancel, never for a timed delay. */
    private fun awaitBatchGate() {
        if (cancelRequested.get()) return
        pauseLock.withLock {
            while (paused.get() && !cancelRequested.get()) pauseCond.await()
        }
    }

    private fun unknownBatch(
        contacts: List<EnginePrimitives.Contact>,
        error: String,
    ): BatchResult = BatchResult(
        contacts.map {
            EnginePrimitives.ResolvedContact(
                it, EnginePrimitives.Status.UNKNOWN, error = error,
            )
        },
        emptyList(),
        error = error,
    )

    /** Applies Provider-confirmed results to each contact, never to a whole batch. */
    private fun resolvePreparedBatch(
        contacts: List<EnginePrimitives.Contact>,
        result: BatchResult,
        states: List<EngineState>,
        p: RunParams,
    ) {
        val byIndex = result.items.associateBy { it.contact.index }
        for (contact in contacts) {
            val state = stateForIndex(contact.index, states)
            val old = globalAccounting.statusOf(contact.index)
            val item = byIndex[contact.index] ?: EnginePrimitives.ResolvedContact(
                contact,
                EnginePrimitives.Status.UNKNOWN,
                error = result.error
                    ?: if (result.cancelled) "Cancelled before Provider result"
                    else "Missing per-contact Provider result",
            )
            resolveOne(state, contact, old, item, p)
        }
    }

    /** Resolves only contacts which have no result yet after an unexpected task failure. */
    private fun resolveUnknownMissing(
        contacts: List<EnginePrimitives.Contact>,
        states: List<EngineState>,
        p: RunParams,
        error: String,
    ) {
        for (contact in contacts) {
            if (globalAccounting.statusOf(contact.index) != null) continue
            val state = stateForIndex(contact.index, states)
            resolveOne(
                state,
                contact,
                null,
                EnginePrimitives.ResolvedContact(
                    contact, EnginePrimitives.Status.UNKNOWN, error = error,
                ),
                p,
            )
        }
    }

    // ------------------------------------------------------------ main run
    /**
     * Fixed-size, bounded native creation pipeline.
     *
     * The MethodChannel call remains one call for the whole run. Inside Kotlin,
     * contacts are generated and validated once, split into real work units
     * (50 by default), and prepared before writers start. A producer on the
     * existing MainActivity worker builds the next operation list while a
     * fixed pool of at most [writers] Provider writers executes bounded work.
     * The default is one writer; other counts are available only for measured
     * benchmark comparisons. No adaptive batch-size changes or per-contact
     * MethodChannel calls are used.
     */
    fun run(
        startPhone: String,
        baseName: String,
        count: Int,
        batchId: String,
        allowDuplicates: Boolean,
        engines: Int,
        writers: Int,
        batchSize: Int,
        resume: Boolean,
        detailedEvents: Boolean = false,
    ): Map<String, Any?> {
        synchronized(runLock) {
            if (running) throw IllegalStateException("Another native operation is already running")
            running = true
            try {
                if (!startPhone.matches(Regex("\\d{7,15}"))) throw IllegalArgumentException("Invalid phone number")
                if (baseName.length > 60) throw IllegalArgumentException("Base name is too long")
                if (count !in 1..MAX_CONTACTS) throw IllegalArgumentException("Contact count is out of range")
                val firstNumber = startPhone.toLongOrNull() ?: throw IllegalArgumentException("Phone number is out of range")
                val maxNumber = "9".repeat(startPhone.length).toLongOrNull() ?: throw IllegalArgumentException("Invalid phone length")
                if (firstNumber + count - 1 > maxNumber) throw IllegalArgumentException("Contact range exceeds phone length")

                val actualBatchSize = batchSize.coerceIn(MIN_BATCH_SIZE, MAX_BATCH_SIZE)
                // AUTO_WRITERS now means the safe, measured default: one writer.
                val actualWriters = if (writers in 1..MAX_WRITERS) writers else 1
                val engineCount = DEFAULT_ENGINES // logical ranges remain exactly 20

                cancelRequested.set(false)
                paused.set(false)
                enginesDone.set(false)
                globalAccounting.reset()
                globalRate.reset()
                seen.clear()
                errors.clear()
                ledger.clear()
                synchronized(idsLock) { pendingIds.clear() }
                statsLock.withLock {
                    latenciesPerContact.clear()
                    completions = 0
                    successStreak = 0
                }
                completedBatches.set(0)
                totalBatches.set(0)
                nativeNanos.set(0L)
                verificationNanos.set(0L)
                batchPrepareNanos.set(0L)
                lastEmitNanos = 0L
                lastPersistNanos = 0L
                commonStartNanos = 0L
                activeWriters = actualWriters
                runningWriters = 0
                adaptive.set(false)
                maxBatchSize = actualBatchSize
                currentBatchSize.set(actualBatchSize)

                val t0 = System.nanoTime()
                val saved = if (resume) readRunState().mapValues { it.value.toString() } else emptyMap<String, String>()
                val matches = saved.isNotEmpty() && saved["startPhone"] == startPhone &&
                    saved["baseName"] == baseName && saved["count"] == count.toString() &&
                    saved["allowDup"] == (if (allowDuplicates) "1" else "0")
                if (resume && saved.isNotEmpty() && !matches) {
                    throw IllegalArgumentException("Saved run does not match these parameters")
                }
                val useResume = resume && matches
                var restoredProcessed = 0L
                val actualBatchId = if (useResume) saved["batchId"] ?: batchId else batchId
                if (!useResume) {
                    try {
                        ledgerFile.delete()
                    } catch (_: Exception) {
                    }
                } else {
                    loadLedger()
                }
                val p = RunParams(
                    startPhone, baseName, count, actualBatchId, allowDuplicates,
                    firstNumber, startPhone.length, detailedEvents,
                )

                // 1) Deterministic logical ranges; physical writers are separate.
                val partT0 = System.nanoTime()
                val ranges = EnginePartition.partition(count, engineCount)
                require(EnginePartition.isExact(ranges, count)) { "Partition is not exact" }
                val partitionMs = (System.nanoTime() - partT0) / 1e6
                val states = ranges.map { EngineState(it.id, it.start, it.end) }
                activeStates = states
                if (useResume) {
                    restoreAccounting(states)
                    restoredProcessed = globalAccounting.snapshot().processed
                }
                globalBaseCreated = globalAccounting.snapshot().created

                // 2) One background preparation pass: Provider duplicate scan,
                // contact generation, validation, and duplicate reconciliation.
                val prepT0 = System.nanoTime()
                seen.addAll(existingKeys())
                val allContacts = ArrayList<EnginePrimitives.Contact>(count)
                for (range in ranges) {
                    for (index in range.start until range.end) {
                        val contact = contactFor(p, range.id, index)
                        val validation = EnginePrimitives.validateContact(contact)
                        if (validation != null) {
                            throw IllegalArgumentException("Contact $index: $validation")
                        }
                        allContacts.add(contact)
                    }
                }
                val units = EnginePrimitives.batchContacts(allContacts, actualBatchSize)
                val prepared = ArrayList<PreparedBatch>(units.size)
                for (unit in units) {
                    val toAttempt = ArrayList<EnginePrimitives.Contact>(unit.size)
                    for (contact in unit) {
                        val old = globalAccounting.statusOf(contact.index)
                        if (old == EnginePrimitives.Status.CREATED || old == EnginePrimitives.Status.SKIPPED) continue
                        val state = stateForIndex(contact.index, states)
                        if (!allowDuplicates && seen.contains(EnginePrimitives.phoneKey(contact.phone))) {
                            // Existing numbers are never inserted again. On a
                            // resume, reconcile an uncertain owned row before
                            // starting any writer thread (no concurrent repair).
                            val item = if (old == null) {
                                EnginePrimitives.ResolvedContact(
                                    contact, EnginePrimitives.Status.SKIPPED,
                                )
                            } else {
                                reconcile(contact) ?: EnginePrimitives.ResolvedContact(
                                    contact, EnginePrimitives.Status.SKIPPED,
                                    error = "Existing phone number; duplicate skipped",
                                )
                            }
                            resolveOne(state, contact, old, item, p)
                        } else {
                            toAttempt.add(contact)
                        }
                    }
                    prepared.add(PreparedBatch(toAttempt))
                }
                val prepMs = (System.nanoTime() - prepT0) / 1e6
                totalBatches.set(prepared.size)
                for (state in states) {
                    state.status = Status.READY
                    state.startNanos = 0L
                    state.endNanos = 0L
                }
                persistState(p)
                persistLedger()
                emitSnapshot(force = true, states)

                // 3) Bounded producer/writer pipeline. The semaphore bounds both
                // running and queued tasks; there are no per-contact threads.
                val writerPool = Executors.newFixedThreadPool(actualWriters)
                val semaphore = Semaphore(QUEUE_CAPACITY)
                val futures = ArrayList<CompletableFuture<Unit>>()
                var producerFailure: Exception? = null
                val gateT0 = System.nanoTime()
                commonStartNanos = System.nanoTime()
                for (state in states) {
                    state.status = Status.RUNNING
                    state.startNanos = commonStartNanos
                }
                val gateMs = (System.nanoTime() - gateT0) / 1e6
                try {
                    try {
                        for (preparedBatch in prepared) {
                            if (cancelRequested.get()) break
                            awaitBatchGate()
                            if (cancelRequested.get()) break
                            if (preparedBatch.contacts.isEmpty()) {
                                // Duplicate/already-resolved unit: no Provider
                                // transaction is needed, but it is still a real
                                // completed work unit for the dashboard.
                                completedBatches.incrementAndGet()
                                emitSnapshot(force = false, states)
                                continue
                            }
                            val prepareStarted = System.nanoTime()
                            val batch = makeBatch(
                                preparedBatch.contacts.first().engineId,
                                preparedBatch.contacts,
                            )
                            batchPrepareNanos.addAndGet(System.nanoTime() - prepareStarted)
                            semaphore.acquire()
                            if (cancelRequested.get()) {
                                semaphore.release()
                                break
                            }
                            val future = CompletableFuture<Unit>()
                            futures.add(future)
                            try {
                                writerPool.execute {
                                    try {
                                        awaitBatchGate()
                                        val nativeStarted = System.nanoTime()
                                        val result = try {
                                            execute(batch, p, 0)
                                        } catch (e: Exception) {
                                            val message = e.message ?: e.javaClass.simpleName
                                            errors.add(message)
                                            unknownBatch(preparedBatch.contacts, message)
                                        }
                                        nativeNanos.addAndGet(System.nanoTime() - nativeStarted)
                                        verificationNanos.addAndGet(result.verifyNanos)
                                        resolvePreparedBatch(preparedBatch.contacts, result, states, p)
                                    } catch (e: Exception) {
                                        val message = e.message ?: e.javaClass.simpleName
                                        errors.add(message)
                                        resolveUnknownMissing(preparedBatch.contacts, states, p, message)
                                    } finally {
                                        completedBatches.incrementAndGet()
                                        try {
                                            maybePersist(p)
                                            emitSnapshot(force = false, states)
                                        } catch (e: Exception) {
                                            errors.add(e.message ?: e.javaClass.simpleName)
                                        }
                                        future.complete(null)
                                        semaphore.release()
                                    }
                                }
                            } catch (e: Exception) {
                                semaphore.release()
                                futures.remove(future)
                                val message = e.message ?: e.javaClass.simpleName
                                errors.add(message)
                                resolveUnknownMissing(preparedBatch.contacts, states, p, message)
                                completedBatches.incrementAndGet()
                                future.complete(null)
                            }
                        }
                    } catch (e: Exception) {
                        producerFailure = e
                    }
                    // Dart is not waiting for intermediate replies. The native
                    // producer waits only for already-submitted native tasks.
                    for (future in futures) {
                        try {
                            future.get()
                        } catch (e: Exception) {
                            errors.add(e.message ?: e.javaClass.simpleName)
                        }
                    }
                } finally {
                    writerPool.shutdown()
                    if (!writerPool.awaitTermination(60, TimeUnit.SECONDS)) writerPool.shutdownNow()
                    enginesDone.set(true)
                }
                producerFailure?.let { throw it }

                flushIds()
                val now = System.nanoTime()
                for (state in states) {
                    state.endNanos = now
                    state.status = when {
                        cancelRequested.get() -> Status.STOPPED
                        state.lastError != null -> Status.ERROR
                        else -> Status.DONE
                    }
                }
                val snap = globalAccounting.snapshot()
                val ids = createdRawIds()
                val verifyStarted = System.nanoTime()
                val verified = try {
                    countAlive(ids)
                } catch (_: Exception) {
                    -1
                } finally {
                    verificationNanos.addAndGet(System.nanoTime() - verifyStarted)
                }
                val complete = !cancelRequested.get() && snap.processed == count.toLong() &&
                    snap.failed == 0L && snap.unknown == 0L
                if (complete) clearRunState() else persistState(p)
                persistLedger()
                emitSnapshot(force = true, states)
                val totalMs = (System.nanoTime() - t0) / 1e6
                val made = snap.created - globalBaseCreated
                val average = if (totalMs > 0) made * 1000.0 / totalMs else 0.0
                val firstError = states.firstNotNullOfOrNull { it.lastError } ?: errors.firstOrNull()
                return mapOf(
                    "requested" to count,
                    "engineCount" to engineCount,
                    "created" to snap.created,
                    "createdThisRun" to made,
                    "skipped" to snap.skipped,
                    "failed" to snap.failed,
                    "unknown" to snap.unknown,
                    "processed" to snap.processed,
                    "remaining" to (count - snap.processed).coerceAtLeast(0),
                    "elapsedMs" to totalMs.toLong(),
                    "rate" to average,
                    "averageRate" to average,
                    "instantRate" to globalRate.instantRate(now),
                    "stopped" to cancelRequested.get(),
                    "error" to firstError,
                    "errorCount" to errors.size,
                    "verified" to verified,
                    "verifiedRawIds" to ids.size,
                    "partitionMs" to partitionMs,
                    "prepMs" to prepMs,
                    "gateMs" to gateMs,
                    "totalMs" to totalMs,
                    "nativeMs" to nativeNanos.get() / 1e6,
                    "verificationMs" to verificationNanos.get() / 1e6,
                    "batchPrepareMs" to batchPrepareNanos.get() / 1e6,
                    "completedBatches" to completedBatches.get(),
                    "totalBatches" to totalBatches.get(),
                    "resumed" to useResume,
                    "resumedFrom" to restoredProcessed,
                    "writers" to actualWriters,
                    "writersMax" to MAX_WRITERS,
                    "batchSize" to actualBatchSize,
                    "engines" to states.map { engineSnapshot(it, now) },
                )
            } finally {
                running = false
                activeStates = emptyList()
            }
        }
        error("unreachable")
    }

    // ------------------------------------------------------------ verified delete + benchmark
    private fun deleteRawIds(ids: List<Long>): Pair<Int, Int> {
        if (ids.isEmpty()) return Pair(0, 0)
        val raw = ContactsContract.RawContacts.CONTENT_URI
        val rawSync = raw.buildUpon().appendQueryParameter(ContactsContract.CALLER_IS_SYNCADAPTER, "true").build()
        fun batchDelete(uri: android.net.Uri, chunk: List<Long>) {
            try {
                val ops = ArrayList<ContentProviderOperation>()
                ops.add(ContentProviderOperation.newDelete(uri)
                    .withSelection("${ContactsContract.RawContacts._ID} IN (${chunk.joinToString(",")})", null)
                    .build())
                resolver.applyBatch(ContactsContract.AUTHORITY, ops)
            } catch (_: Exception) {
            }
        }
        ids.distinct().chunked(400).forEach { batchDelete(rawSync, it) }
        val remaining1 = ids.filter { countAlive(listOf(it)) > 0 }
        remaining1.chunked(400).forEach { batchDelete(raw, it) }
        val remaining = countAlive(ids)
        return Pair(ids.size - remaining, remaining)
    }

    private fun findMarkerRawIds(batchId: String): List<Long> {
        val out = LinkedHashSet<Long>()
        val marker = "$MARKER_PREFIX$batchId"
        try {
            resolver.query(
                ContactsContract.RawContacts.CONTENT_URI, arrayOf(ContactsContract.RawContacts._ID),
                "${ContactsContract.RawContacts.SOURCE_ID} LIKE ? AND ${ContactsContract.RawContacts.DELETED}=0",
                arrayOf("$marker%"), null,
            )?.use { c -> while (c.moveToNext()) out.add(c.getLong(0)) }
        } catch (_: Exception) {
        }
        try {
            resolver.query(
                ContactsContract.Data.CONTENT_URI, arrayOf(ContactsContract.Data.RAW_CONTACT_ID),
                "${ContactsContract.Data.MIMETYPE}=? AND ${ContactsContract.CommonDataKinds.Note.NOTE} LIKE ?",
                arrayOf(ContactsContract.CommonDataKinds.Note.CONTENT_ITEM_TYPE, "$marker%"), null,
            )?.use { c -> while (c.moveToNext()) out.add(c.getLong(0)) }
        } catch (_: Exception) {
        }
        return out.toList()
    }

    /**
     * Runs create → per-contact verify → verified delete for each requested size.
     * Optional writerCounts/batchSizes run a strategy matrix; an empty list means
     * the single requested configuration. A failed delete aborts the matrix so
     * the next measurement can never mistake survivors for new duplicates.
     */
    fun benchmark(
        sizes: List<Int>,
        startPhone: String,
        baseName: String,
        allowDuplicates: Boolean,
        writers: Int,
        batchSize: Int,
        writerCounts: List<Int> = emptyList(),
        batchSizes: List<Int> = emptyList(),
    ): Map<String, Any?> {
        val configs = ArrayList<Pair<Int, Int>>()
        val ws = writerCounts.ifEmpty { listOf(if (writers in 1..MAX_WRITERS) writers else AUTO_WRITERS) }
        val bs = batchSizes.ifEmpty { listOf(batchSize) }
        for (w in ws) for (b in bs) configs.add(w to b.coerceIn(MIN_BATCH_SIZE, MAX_BATCH_SIZE))

        val rows = ArrayList<Map<String, Any?>>()
        val sb = StringBuilder()
        sb.append("xArt Contacts 20-engine benchmark\n")
        sb.append("time=").append(System.currentTimeMillis()).append('\n')
        sb.append("startPhone=").append(startPhone).append('\n')
        sb.append("logicalEngines=").append(DEFAULT_ENGINES).append('\n')
        for ((sizeIndex, n) in sizes.withIndex()) {
            for ((configIndex, config) in configs.withIndex()) {
                if (cancelRequested.get()) break
                val (w, b) = config
                val runBatchId = "bench_${System.currentTimeMillis()}_${sizeIndex}_${configIndex}"
                val r = run(
                    startPhone, baseName, n, runBatchId, allowDuplicates,
                    DEFAULT_ENGINES, w, b, false, false,
                )
                val ids = (createdRawIds() + findMarkerRawIds(runBatchId)).distinct()
                val (deleted, remaining) = deleteRawIds(ids)
                val row = mapOf(
                    "count" to n,
                    "writersRequested" to w,
                    "writers" to r["writers"],
                    "batchSizeRequested" to b,
                    "batchSize" to r["batchSize"],
                    "created" to r["created"],
                    "createdThisRun" to r["createdThisRun"],
                    "verified" to r["verified"],
                    "verifiedRawIds" to r["verifiedRawIds"],
                    "failed" to r["failed"],
                    "unknown" to r["unknown"],
                    "skipped" to r["skipped"],
                    "duplicates" to r["skipped"],
                    "processed" to r["processed"],
                    "remainingContacts" to r["remaining"],
                    "totalMs" to r["totalMs"],
                    "partitionMs" to r["partitionMs"],
                    "prepMs" to r["prepMs"],
                    "gateMs" to r["gateMs"],
                    "nativeMs" to r["nativeMs"],
                    "verificationMs" to r["verificationMs"],
                    "batchPrepareMs" to r["batchPrepareMs"],
                    "completedBatches" to r["completedBatches"],
                    "totalBatches" to r["totalBatches"],
                    "errorCount" to r["errorCount"],
                    "rate" to r["rate"],
                    "averageRate" to r["averageRate"],
                    "instantRate" to r["instantRate"],
                    "deleted" to deleted,
                    "remaining" to remaining,
                    "error" to r["error"],
                    "engines" to r["engines"],
                )
                rows.add(row)
                sb.append(
                    "count=$n writersRequested=$w writers=${r["writers"]} batchSizeRequested=$b batchSize=${r["batchSize"]} " +
                        "created=${r["created"]} verified=${r["verified"]} failed=${r["failed"]} unknown=${r["unknown"]} skipped=${r["skipped"]} " +
                        "partitionMs=${r["partitionMs"]} prepMs=${r["prepMs"]} gateMs=${r["gateMs"]} " +
                        "nativeMs=${r["nativeMs"]} verificationMs=${r["verificationMs"]} batchPrepareMs=${r["batchPrepareMs"]} " +
                        "batches=${r["completedBatches"]}/${r["totalBatches"]} errorCount=${r["errorCount"]} " +
                        "totalMs=${r["totalMs"]} rate=${r["rate"]} deleted=$deleted remaining=$remaining error=${r["error"]}\n"
                )
                val engineRows = r["engines"] as? List<*> ?: emptyList<Any>()
                for (e in engineRows) {
                    if (e is Map<*, *>) {
                        sb.append(
                            "  engine ${e["id"]}: range=${e["start"]}-${e["end"]} created=${e["created"]} skipped=${e["skipped"]} " +
                                "failed=${e["failed"]} unknown=${e["unknown"]} rate=${e["rate"]} status=${e["status"]}\n"
                        )
                    }
                }
                if (remaining > 0) {
                    sb.append("ABORT: $remaining raw contacts could not be deleted; stopping benchmark to avoid duplicate measurements.\n")
                    try {
                        File(idsFile.parentFile, "benchmark_report.txt").writeText(sb.toString())
                    } catch (_: Exception) {
                    }
                    return mapOf("rows" to rows, "report" to sb.toString(), "aborted" to true)
                }
            }
        }
        clearRunState()
        try {
            File(idsFile.parentFile, "benchmark_report.txt").writeText(sb.toString())
        } catch (_: Exception) {
        }
        return mapOf("rows" to rows, "report" to sb.toString(), "aborted" to false)
    }
}
