package com.xart.contacts

import android.Manifest
import android.app.AppOpsManager
import android.os.Build
import android.os.Debug
import android.os.Process
import android.content.ContentProviderOperation
import android.content.ContentUris
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.provider.ContactsContract
import android.provider.Settings
import android.view.WindowManager
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.BufferedWriter
import java.io.File
import java.io.FileWriter
import java.util.ArrayDeque
import java.util.UUID
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.math.roundToInt

/**
 * Offline contact tool — speed engine v4.2.
 *
 * Root causes of the old ~4 contacts/s + frozen counter, fixed here:
 *  1. COUNTER: progress used to be emitted once per 200-contact batch, so at slow
 *     provider speeds the UI froze for tens of seconds then jumped by 200.
 *     Now every *confirmed* contact emits its own progress event (+1) the moment
 *     its result is known to the provider. Nothing is debounced/throttled/coalesced.
 *  2. BATCH SIZE: a fixed 200-contact transaction is terrible when the provider is
 *     slow (huge confirmation latency) and risks the binder-size limit when fast.
 *     Batch size is now adaptive: it targets ~180ms per applyBatch, clamped 5..100.
 *  3. SYNC ADAPTER CHURN: inserts now carry caller_is_syncadapter=true, so the
 *     provider does local-only writes instead of waking sync adapters (Google /
 *     vendor account sync) after every transaction — the classic reason bulk
 *     inserts crawl on Samsung/Xiaomi ROMs. Aggregation stays disabled.
 *  4. FULL PHONE-VIEW SCANS: duplicate checks used to scan the joined Phone view
 *     (contacts+raw+data join). They now scan the raw Data table once, projected
 *     to the number column, filtered by mimetype, keeping only keys inside the
 *     target range.
 *  5. DELETE VERIFICATION STORM: delete used to re-query "which ids are still
 *     alive" after every chunk AND after every one of 5 stages. It now trusts
 *     ContentProviderResult row counts (provider-confirmed), verifies only
 *     partial statements, and runs fallback stages only for actual survivors.
 *  6. HISTORY LOSS: numbers created by this app are appended to a local history
 *     file that survives deletion. A deleted number is still recognised as a
 *     duplicate later (unless the user explicitly chooses "create all"), and
 *     range-deleted legacy numbers are recorded before they are removed.
 *  7. BATCH FAILURE: one bad contact used to fail the whole batch and abort the
 *     run. A failed batch is now split in half recursively until the offending
 *     contact is isolated and counted as failed; the run continues.
 */
/** Standalone last-10-digits key (used by nested TodoSource implementations). */
private fun standalonePhoneKey(raw: String): Long? {
    var value = 0L
    var seenAny = false
    for (i in raw.indices) {
        val c = raw[i]
        if (c in '0'..'9') {
            seenAny = true
            value = (value * 10 + (c - '0')) % 10000000000L
        }
    }
    return if (seenAny) value else null
}

/**
 * Throughput-seeking batch sizer (pure Kotlin, unit-tested in BatchSizerTest).
 *
 * Regression history: v4.2/v4.3 targeted a *latency* per batch (~180-400ms).
 * On providers where each transaction has a large fixed cost F, that shrinks
 * the batch towards the minimum, so throughput = B/(F+B*w) collapses
 * (measured on the reference device: ~40/s at B=200 down to ~4/s at B=10).
 * This sizer instead *probes* several sizes, remembers the size with the best
 * measured contacts/sec, exploits it, and occasionally re-probes a larger size.
 * It never shrinks below the best measured size, so it cannot spiral down.
 */
class BatchSizer {
    var current: Int = 200
        private set
    var bestSize: Int = 200
        private set
    private var bestRate = 0.0
    private var batchNo = 0
    private val probes = ArrayDeque(listOf(200, 100, 500, 200))

    /** Record a finished batch and return the size for the next one. */
    fun onBatchDone(attempted: Int, durationMs: Double): Int {
        val used = current
        // Batch 0 is ineligible (one-off marker-verification query inside it);
        // partial/tail batches are ineligible (fixed cost would poison the rate).
        if (batchNo > 0 && attempted >= used && durationMs > 0) {
            val rate = attempted / (durationMs / 1000.0)
            if (rate > bestRate) {
                bestRate = rate
                bestSize = used
            }
        }
        batchNo++
        current = when {
            probes.isNotEmpty() -> probes.removeFirst()
            batchNo % 40 == 0 -> (bestSize * 3 / 2).coerceIn(50, 500)
            else -> bestSize
        }.coerceIn(10, 500)
        return current
    }
}

class MainActivity : FlutterActivity() {
    private val channelName = "com.xart.contacts/native"
    private val executor = Executors.newSingleThreadExecutor()
    private var methodChannel: MethodChannel? = null
    private var permissionResult: MethodChannel.Result? = null
    private val permissionCode = 7401
    private val cancelRequested = AtomicBoolean(false)
    private val pauseRequested = AtomicBoolean(false)
    private val maxContactsPerRequest = 100000
    private val maxRangeDelete = 100000
    private val markerPrefix = "xArtContacts:"
    private val idsFile by lazy { File(filesDir, "created_raw_ids.txt") }
    private val historyFile by lazy { File(filesDir, "created_number_history.txt") }

    // ---- create engine tuning -------------------------------------------------
    private val createBatchMin = 5
    private val createBatchMax = 100
    private val createBatchTargetMs = 180.0

    // ---- delete engine tuning -------------------------------------------------
    private val deleteIdsPerStatement = 500
    private val deleteStatementsPerBatch = 2
    private val deletePerIdBatch = 200

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        methodChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
        methodChannel?.setMethodCallHandler { call, result ->
            when (call.method) {
                "requestPermissions" -> requestContactsPermission(result)
                "createContacts" -> {
                    if (!hasPermission()) { result.error("permission", "Contacts permission is required", null); return@setMethodCallHandler }
                    val phone = call.argument<String>("startPhone") ?: ""
                    val name = call.argument<String>("baseName") ?: ""
                    val count = call.argument<Int>("count") ?: 0
                    val batchId = call.argument<String>("batchId") ?: UUID.randomUUID().toString()
                    val allowDup = call.argument<Boolean>("allowDuplicates") ?: false
                    val skipName = call.argument<Boolean>("skipNameRow") ?: false
                    if (!phone.matches(Regex("\\d{7,15}")) || name.length > 60 || count !in 1..maxContactsPerRequest) {
                        result.error("invalid_args", "Invalid contact generation arguments", null); return@setMethodCallHandler
                    }
                    runJob(result) { createJob(phone, name, count, batchId, allowDup, skipName) }
                }
                "stopCreation" -> { cancelRequested.set(true); pauseRequested.set(false); result.success(true) }
                "setPaused" -> {
                    val paused = call.argument<Boolean>("paused") ?: false
                    pauseRequested.set(paused)
                    result.success(true)
                }
                "createContactsIdx" -> {
                    if (!hasPermission()) { result.error("permission", "Contacts permission is required", null); return@setMethodCallHandler }
                    val phone = call.argument<String>("startPhone") ?: ""
                    val name = call.argument<String>("baseName") ?: ""
                    val allowDup = call.argument<Boolean>("allowDuplicates") ?: false
                    val skipName = call.argument<Boolean>("skipNameRow") ?: false
                    val batchId = call.argument<String>("batchId") ?: UUID.randomUUID().toString()
                    val rawIdx = call.argument<List<*>>("indexes") ?: emptyList<Any>()
                    val indexes = rawIdx.mapNotNull { (it as? Number)?.toLong() }
                    val seqTotal = call.argument<Int>("seqTotal") ?: 0
                    val baseC = call.argument<Int>("baseCreated") ?: 0
                    val baseS = call.argument<Int>("baseSkipped") ?: 0
                    val baseF = call.argument<Int>("baseFailed") ?: 0
                    if (!phone.matches(Regex("\\d{7,15}")) || name.length > 60 || indexes.isEmpty() || indexes.size > maxContactsPerRequest) {
                        result.error("invalid_args", "Invalid index list", null); return@setMethodCallHandler
                    }
                    runJob(result) {
                        val first = phone.toLongOrNull() ?: throw IllegalArgumentException("Phone number is out of range")
                        createEngine(IndexTodo(first, phone.length, indexes, name.trim()), batchId, allowDup, skipName, false, seqTotal, baseC, baseS, baseF)
                    }
                }
                "createFromList" -> {
                    if (!hasPermission()) { result.error("permission", "Contacts permission is required", null); return@setMethodCallHandler }
                    val allowDup = call.argument<Boolean>("allowDuplicates") ?: false
                    val skipName = call.argument<Boolean>("skipNameRow") ?: false
                    val batchId = call.argument<String>("batchId") ?: UUID.randomUUID().toString()
                    val numbers = (call.argument<List<*>>("numbers") ?: emptyList<Any>()).mapNotNull { (it as? String)?.filter { c -> c.isDigit() } }
                    val names = (call.argument<List<*>>("names") ?: emptyList<Any>()).map { (it as? String) ?: "" }
                    val seqTotal = call.argument<Int>("seqTotal") ?: 0
                    val baseC = call.argument<Int>("baseCreated") ?: 0
                    val baseS = call.argument<Int>("baseSkipped") ?: 0
                    val baseF = call.argument<Int>("baseFailed") ?: 0
                    if (numbers.isEmpty() || numbers.size > 20000 || !numbers.all { it.matches(Regex("\\d{7,15}")) }) {
                        result.error("invalid_args", "Invalid number list", null); return@setMethodCallHandler
                    }
                    runJob(result) { createEngine(ListTodo(numbers, names, ""), batchId, allowDup, skipName, false, seqTotal, baseC, baseS, baseF) }
                }
                "listHistory" -> {
                    if (!hasPermission()) { result.error("permission", "Contacts permission is required", null); return@setMethodCallHandler }
                    runJob(result) { listHistory() }
                }
                "benchmark" -> {
                    if (!hasPermission()) { result.error("permission", "Contacts permission is required", null); return@setMethodCallHandler }
                    val phone = call.argument<String>("startPhone") ?: ""
                    val count = call.argument<Int>("count") ?: 0
                    val skipName = call.argument<Boolean>("skipNameRow") ?: false
                    if (!phone.matches(Regex("\\d{7,15}")) || count !in 1..maxContactsPerRequest) { result.error("invalid_args", "Invalid benchmark range", null); return@setMethodCallHandler }
                    runJob(result) { benchmarkJob(phone, count, skipName) }
                }
                "previewCreate" -> {
                    if (!hasPermission()) { result.error("permission", "Contacts permission is required", null); return@setMethodCallHandler }
                    val phone = call.argument<String>("startPhone") ?: ""
                    val count = call.argument<Int>("count") ?: 0
                    if (!phone.matches(Regex("\\d{7,15}")) || count !in 1..maxContactsPerRequest) { result.error("invalid_args", "Invalid range", null); return@setMethodCallHandler }
                    runJob(result) { previewCreate(phone, count) }
                }
                "listCreated" -> {
                    if (!hasPermission()) { result.error("permission", "Contacts permission is required", null); return@setMethodCallHandler }
                    runJob(result) { listCreated() }
                }
                "openAppSettings" -> {
                    try {
                        startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:$packageName")))
                        result.success(true)
                    } catch (e: Exception) { result.error("open_failed", e.message, null) }
                }
                "countCreated" -> {
                    if (!hasPermission()) { result.error("permission", "Contacts permission is required", null); return@setMethodCallHandler }
                    runJob(result) { mapOf("count" to collectCreatedIds().size) }
                }
                "deleteCreated" -> {
                    if (!hasPermission()) { result.error("permission", "Contacts permission is required", null); return@setMethodCallHandler }
                    runJob(result) { deleteJob(collectCreatedIds().toList(), true) }
                }
                "previewRange", "deleteRange" -> {
                    if (!hasPermission()) { result.error("permission", "Contacts permission is required", null); return@setMethodCallHandler }
                    val phone = call.argument<String>("startPhone") ?: ""
                    val count = call.argument<Int>("count") ?: 0
                    if (!phone.matches(Regex("\\d{7,15}")) || count !in 1..maxRangeDelete) {
                        result.error("invalid_args", "Invalid range", null); return@setMethodCallHandler
                    }
                    val del = call.method == "deleteRange"
                    runJob(result) {
                        val found = idsForRange(phone, count)
                        if (del) deleteJob(found.map { it.first }, false, found.associate { it.first to it.second })
                        else mapOf("count" to found.size)
                    }
                }
                "openSupport" -> {
                    try { startActivity(Intent(Intent.ACTION_VIEW, Uri.parse("https://t.me/idofss"))); result.success(true) }
                    catch (e: Exception) { result.error("open_failed", e.message, null) }
                }
                else -> result.notImplemented()
            }
        }
    }

    /** Runs [job] on the single worker thread and delivers its map (or an error) on the UI thread. */
    private fun runJob(result: MethodChannel.Result, job: () -> Map<String, Any?>) {
        if (executor.isShutdown) { result.error("unavailable", "Worker unavailable", null); return }
        cancelRequested.set(false)
        pauseRequested.set(false)
        runOnUiThread { window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON) }
        executor.execute {
            try {
                val map = job()
                runOnUiThread { window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON); result.success(map) }
            } catch (e: Exception) {
                runOnUiThread { window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON); result.error("failed", e.message ?: "Contact provider error", null) }
            }
        }
    }

    private fun hasPermission(): Boolean =
        ContextCompat.checkSelfPermission(this, Manifest.permission.WRITE_CONTACTS) == PackageManager.PERMISSION_GRANTED &&
            ContextCompat.checkSelfPermission(this, Manifest.permission.READ_CONTACTS) == PackageManager.PERMISSION_GRANTED

    private fun requestContactsPermission(result: MethodChannel.Result) {
        if (hasPermission()) { result.success(true); return }
        if (permissionResult != null) { result.error("permission_pending", "Permission request already active", null); return }
        permissionResult = result
        ActivityCompat.requestPermissions(this, arrayOf(Manifest.permission.READ_CONTACTS, Manifest.permission.WRITE_CONTACTS), permissionCode)
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == permissionCode) { permissionResult?.success(hasPermission()); permissionResult = null }
    }

    // ------------------------------------------------------------------ helpers
    /**
     * Comparable key of a phone number: last 10 digits as a Long (so 0930… equals +98930…).
     * For a generated sequential range this is simply value % 10^10, which lets us
     * test range membership numerically instead of stringifying every device row.
     */
    private fun numberKeyLong(raw: String): Long? {
        var digits = 0
        var value = 0L
        var seenAny = false
        // single pass, no intermediate string allocation
        val len = raw.length
        for (i in 0 until len) {
            val c = raw[i]
            if (c in '0'..'9') {
                seenAny = true
                digits++
                value = (value * 10 + (c - '0')) % 10000000000L
            }
        }
        return if (seenAny) value else null
    }

    private fun syncUri(uri: Uri): Uri =
        uri.buildUpon().appendQueryParameter(ContactsContract.CALLER_IS_SYNCADAPTER, "true").build()

    /** Keys of [targets] that already exist on the device — one narrow Data-table scan (no Phone-view join). */
    private fun existingTargetKeys(targets: HashSet<Long>): HashSet<Long> {
        val found = HashSet<Long>()
        if (targets.isEmpty()) return found
        contentResolver.query(
            ContactsContract.Data.CONTENT_URI,
            arrayOf(ContactsContract.Data.DATA1),
            "${ContactsContract.Data.MIMETYPE}=?",
            arrayOf(ContactsContract.CommonDataKinds.Phone.CONTENT_ITEM_TYPE), null
        )?.use { c ->
            val col = c.getColumnIndexOrThrow(ContactsContract.Data.DATA1)
            while (c.moveToNext()) {
                val s = c.getString(col)
                if (s != null) {
                    val k = numberKeyLong(s)
                    if (k != null && targets.contains(k)) found.add(k)
                }
            }
        }
        return found
    }

    /**
     * History log format (v2): `phone|epochMs|rawId|STATUS` per line, append-only.
     * Legacy v1 lines are a bare phone number (status PREVIOUS). Latest line per
     * number wins. The phone is always field 0, so key parsing never sees the
     * timestamp/id digits. Statuses: CREATED, DELETED, FAILED, PREVIOUS.
     */
    private fun historyPhoneOf(line: String): String = line.substringBefore('|').trim()

    private fun historyTargetKeys(targets: HashSet<Long>): HashSet<Long> {
        val found = HashSet<Long>()
        if (targets.isEmpty() || !historyFile.exists()) return found
        try {
            historyFile.forEachLine { line ->
                val k = numberKeyLong(historyPhoneOf(line))
                if (k != null && targets.contains(k)) found.add(k)
            }
        } catch (_: Exception) { }
        return found
    }

    private data class HistEntry(val phone: String, val status: String, val epochMs: Long)

    /** Latest history entry per key (optionally restricted to [targets]). */
    private fun historyLatest(targets: HashSet<Long>?): HashMap<Long, HistEntry> {
        val out = HashMap<Long, HistEntry>()
        if (!historyFile.exists()) return out
        try {
            historyFile.forEachLine { raw ->
                val line = raw.trim()
                if (line.isEmpty()) return@forEachLine
                val parts = line.split('|')
                val phone = parts[0].trim()
                val k = numberKeyLong(phone) ?: return@forEachLine
                if (targets != null && !targets.contains(k)) return@forEachLine
                val epoch = parts.getOrNull(1)?.toLongOrNull() ?: 0L
                val status = parts.getOrNull(3)?.trim()?.uppercase() ?: "PREVIOUS"
                out[k] = HistEntry(phone, status, epoch)
            }
        } catch (_: Exception) { }
        return out
    }

    private fun histLine(phone: String, rawId: String, status: String, epochMs: Long): String =
        "$phone|$epochMs|$rawId|$status"

    /** Blocks the worker (never the UI) while the user has paused; wakes instantly on stop. */
    private fun waitIfPaused() {
        while (pauseRequested.get() && !cancelRequested.get()) {
            try { Thread.sleep(30) } catch (_: InterruptedException) { break }
        }
    }

    private fun openAppendWriter(file: File): BufferedWriter? = try {
        BufferedWriter(FileWriter(file, true))
    } catch (_: Exception) { null }

    private fun writeLines(writer: BufferedWriter?, lines: List<String>) {
        if (writer == null || lines.isEmpty()) return
        try {
            for (l in lines) { writer.write(l); writer.newLine() }
            writer.flush()
        } catch (_: Exception) { }
    }

    private fun readIds(): List<Long> = try {
        if (idsFile.exists()) idsFile.readLines().mapNotNull { it.trim().toLongOrNull() } else emptyList()
    } catch (e: Exception) { emptyList() }

    private fun writeIds(ids: Collection<Long>) {
        try {
            if (ids.isEmpty()) { idsFile.delete(); return }
            idsFile.writeText(ids.joinToString("\n", postfix = "\n"))
        } catch (_: Exception) { }
    }

    private fun aliveRawIds(ids: Collection<Long>): List<Long> {
        val out = ArrayList<Long>()
        if (ids.isEmpty()) return out
        ids.toList().chunked(500).forEach { chunk ->
            contentResolver.query(
                ContactsContract.RawContacts.CONTENT_URI, arrayOf(ContactsContract.RawContacts._ID),
                "${ContactsContract.RawContacts._ID} IN (${chunk.joinToString(",")}) AND ${ContactsContract.RawContacts.DELETED}=0", null, null
            )?.use { c -> while (c.moveToNext()) out.add(c.getLong(0)) }
        }
        return out
    }

    /** Everything this app created: recorded ids + SOURCE_ID marker + legacy Note marker (v3.0.1). */
    private fun collectCreatedIds(): LinkedHashSet<Long> {
        val out = LinkedHashSet<Long>()
        val recorded = readIds()
        if (recorded.isNotEmpty()) out.addAll(aliveRawIds(recorded))
        contentResolver.query(
            ContactsContract.RawContacts.CONTENT_URI, arrayOf(ContactsContract.RawContacts._ID),
            "${ContactsContract.RawContacts.SOURCE_ID} LIKE ? AND ${ContactsContract.RawContacts.DELETED}=0", arrayOf("$markerPrefix%"), null
        )?.use { c -> while (c.moveToNext()) out.add(c.getLong(0)) }
        contentResolver.query(
            ContactsContract.Data.CONTENT_URI, arrayOf(ContactsContract.Data.RAW_CONTACT_ID),
            "${ContactsContract.Data.MIMETYPE}=? AND ${ContactsContract.CommonDataKinds.Note.NOTE} LIKE ?",
            arrayOf(ContactsContract.CommonDataKinds.Note.CONTENT_ITEM_TYPE, "$markerPrefix%"), null
        )?.use { c -> while (c.moveToNext()) out.add(c.getLong(0)) }
        return out
    }

    /** Raw ids + stored numbers for the sequential range — one narrow Data-table scan. */
    private fun idsForRange(startPhone: String, count: Int): List<Pair<Long, String>> {
        val first = startPhone.toLong()
        val targets = HashSet<Long>()
        for (i in 0 until count) targets.add((first + i) % 10000000000L)
        val ids = LinkedHashMap<Long, String>()
        contentResolver.query(
            ContactsContract.Data.CONTENT_URI,
            arrayOf(ContactsContract.Data.RAW_CONTACT_ID, ContactsContract.Data.DATA1),
            "${ContactsContract.Data.MIMETYPE}=?",
            arrayOf(ContactsContract.CommonDataKinds.Phone.CONTENT_ITEM_TYPE), null
        )?.use { c ->
            while (c.moveToNext()) {
                val s = c.getString(1)
                if (s != null) {
                    val k = numberKeyLong(s)
                    if (k != null && targets.contains(k)) {
                        val rid = c.getLong(0)
                        if (!ids.containsKey(rid)) ids[rid] = s
                    }
                }
            }
        }
        return ids.entries.map { it.key to it.value }
    }

    /** Stored phone number per raw id (first number wins), chunked IN queries on the indexed raw_contact_id. */
    private fun phoneNumbersOfRawIds(ids: List<Long>): Map<Long, String> {
        val out = HashMap<Long, String>()
        if (ids.isEmpty()) return out
        ids.chunked(400).forEach { chunk ->
            contentResolver.query(
                ContactsContract.Data.CONTENT_URI,
                arrayOf(ContactsContract.Data.RAW_CONTACT_ID, ContactsContract.Data.DATA1),
                "${ContactsContract.Data.RAW_CONTACT_ID} IN (${chunk.joinToString(",")}) AND ${ContactsContract.Data.MIMETYPE}=?",
                arrayOf(ContactsContract.CommonDataKinds.Phone.CONTENT_ITEM_TYPE), null
            )?.use { c ->
                while (c.moveToNext()) {
                    val id = c.getLong(0)
                    if (!out.containsKey(id)) out[id] = c.getString(1) ?: ""
                }
            }
        }
        return out
    }

    /**
     * Posts one progress event PER CONTACT, in order, in a single UI-thread hop.
     * Events are never debounced, throttled or coalesced: Dart receives 1,2,3,…+1
     * for every provider-confirmed contact, exactly as confirmed.
     */
    private fun postProgressEvents(event: String, events: List<Map<String, Any?>>) {
        if (events.isEmpty()) return
        val ch = methodChannel ?: return
        runOnUiThread {
            for (e in events) ch.invokeMethod(event, e)
        }
    }

    /** Sliding-window instant rate (items confirmed in the last second). */
    private class RateTracker {
        private val times = ArrayDeque<Long>()
        @Synchronized fun add(nowMs: Long) {
            times.addLast(nowMs)
            while (times.size > 1 && nowMs - times.first() > 1000L) times.removeFirst()
        }
        @Synchronized fun instant(nowMs: Long): Double {
            while (times.size > 1 && nowMs - times.first() > 1000L) times.removeFirst()
            if (times.size < 2) return 0.0
            val span = nowMs - times.first()
            if (span <= 0L) return times.size.toDouble()
            return (times.size - 1) * 1000.0 / span
        }
    }

    private fun nowMs() = System.nanoTime() / 1_000_000L

    // ------------------------------------------------------------------ create
    private data class Entry(val index: Int, val phone: String, val key: Long, val name: String)

    /** A stream of contacts to create. Range mode computes on the fly (no big lists);
     *  index/list modes back Retry-Failed and Import. */
    private abstract class TodoSource {
        abstract val size: Int
        abstract fun phoneAt(pos: Int): String
        abstract fun keyAt(pos: Int): Long
        abstract fun nameAt(pos: Int): String
        abstract fun logicalIndex(pos: Int): Int
    }

    private class RangeTodo(val first: Long, val len: Int, override val size: Int, val baseName: String) : TodoSource() {
        override fun phoneAt(pos: Int) = (first + pos).toString().padStart(len, '0')
        override fun keyAt(pos: Int) = (first + pos) % 10000000000L
        override fun nameAt(pos: Int): String = if (baseName.isEmpty()) "xArt Contact ${pos + 1}" else if (pos == 0) baseName else "$baseName ${pos + 1}"
        override fun logicalIndex(pos: Int) = pos
    }

    private class IndexTodo(val first: Long, val len: Int, val indexes: List<Long>, val baseName: String) : TodoSource() {
        override val size get() = indexes.size
        override fun phoneAt(pos: Int) = (first + indexes[pos]).toString().padStart(len, '0')
        override fun keyAt(pos: Int) = (first + indexes[pos]) % 10000000000L
        override fun nameAt(pos: Int): String {
            val i = indexes[pos].toInt()
            return if (baseName.isEmpty()) "xArt Contact ${i + 1}" else if (i == 0) baseName else "$baseName ${i + 1}"
        }
        override fun logicalIndex(pos: Int) = indexes[pos].toInt()
    }

    private class ListTodo(val numbers: List<String>, val names: List<String>, val baseName: String) : TodoSource() {
        val keys: LongArray = LongArray(numbers.size) { standalonePhoneKey(numbers[it]) ?: -1L }
        override val size get() = numbers.size
        override fun phoneAt(pos: Int) = numbers[pos]
        override fun keyAt(pos: Int) = keys[pos]
        override fun nameAt(pos: Int): String {
            val n = names.getOrNull(pos)?.trim().orEmpty()
            if (n.isNotEmpty()) return n
            return if (baseName.isEmpty()) "xArt Contact ${pos + 1}" else if (pos == 0) baseName else "$baseName ${pos + 1}"
        }
        override fun logicalIndex(pos: Int) = pos
    }

    private fun createJob(startPhone: String, baseName: String, count: Int, batchId: String, allowDuplicates: Boolean, skipNameRow: Boolean = false): Map<String, Any?> {
        val first = startPhone.toLongOrNull() ?: throw IllegalArgumentException("Phone number is out of range")
        val max = "9".repeat(startPhone.length).toLong()
        if (first + count - 1 > max) throw IllegalArgumentException("Generated phone number exceeds input length")
        return createEngine(RangeTodo(first, startPhone.length, count, baseName.trim()), batchId, allowDuplicates, skipNameRow, false, 0, 0, 0, 0)
    }

    /**
     * Unified creation engine (range / indexes / explicit list).
     * [seqTotal]/[base*] let Dart chain several calls (retry chunks, import chunks)
     * into one logical operation with globally consistent counters.
     */
    private fun createEngine(
        source: TodoSource,
        batchId: String,
        allowDuplicates: Boolean,
        skipNameRow: Boolean,
        quiet: Boolean,
        seqTotal: Int,
        baseCreated: Int,
        baseSkipped: Int,
        baseFailed: Int
    ): Map<String, Any?> {
        val startedNs = System.nanoTime()
        val steps = source.size
        val globalTotal = if (seqTotal > 0) seqTotal else steps
        val baseProcessed = baseCreated + baseSkipped + baseFailed
        val marker = "$markerPrefix$batchId"

        // ---- prep phase (measured separately): target keys + device scan + history scan
        val prepStartNs = System.nanoTime()
        val targets = HashSet<Long>()
        for (pos in 0 until steps) targets.add(source.keyAt(pos))
        val seen = HashSet<Long>()
        seen.addAll(existingTargetKeys(targets))
        seen.addAll(historyTargetKeys(targets))
        val prepMs = (System.nanoTime() - prepStartNs) / 1_000_000L

        var created = 0; var skipped = 0; var failed = 0; var processed = 0
        var error: String? = null
        var providerErrors = 0
        var batches = 0
        var insertMsTotal = 0L
        var maxBatchMs = 0L
        var useNote = false
        var markerChecked = false
        val failedIndexes = ArrayList<Int>()
        val rate = RateTracker()
        // Plain insert URIs: the exact path that measured ~40/s on the reference
        // device (v4.1). The syncadapter flag added in v4.2 was never measured
        // there and is reverted for inserts; it remains in delete fallbacks.
        val rawInsertUri = ContactsContract.RawContacts.CONTENT_URI
        val dataInsertUri = ContactsContract.Data.CONTENT_URI

        fun snapshot(): Map<String, Any?> {
            val elapsed = (System.nanoTime() - startedNs) / 1_000_000.0
            val gProcessed = baseProcessed + processed
            return mapOf(
                "created" to (baseCreated + created), "skipped" to (baseSkipped + skipped), "failed" to (baseFailed + failed),
                "processed" to gProcessed, "total" to globalTotal,
                "pending" to (globalTotal - gProcessed).coerceAtLeast(0),
                "rate" to if (elapsed > 0) created * 1000.0 / elapsed else 0.0,
                "instantRate" to rate.instant(nowMs()),
                "elapsedMs" to elapsed.toLong(),
                "paused" to pauseRequested.get()
            )
        }

        fun postEvents(events: List<Map<String, Any?>>) {
            if (!quiet) postProgressEvents("creationProgress", events)
        }

        val idsWriter = openAppendWriter(idsFile)
        val histWriter = openAppendWriter(historyFile)
        val sizer = BatchSizer()
        var batchSize = sizer.current
        try {
            fun buildOps(entries: List<Entry>): Pair<ArrayList<ContentProviderOperation>, IntArray> {
                val perEntry = (if (skipNameRow) 2 else 3) + if (useNote) 1 else 0
                val ops = ArrayList<ContentProviderOperation>(entries.size * perEntry)
                val rawIndexes = IntArray(entries.size)
                for (j in entries.indices) {
                    val e = entries[j]
                    val rawIndex = ops.size
                    rawIndexes[j] = rawIndex
                    ops.add(
                        ContentProviderOperation.newInsert(rawInsertUri)
                            .withValue(ContactsContract.RawContacts.ACCOUNT_TYPE, null)
                            .withValue(ContactsContract.RawContacts.ACCOUNT_NAME, null)
                            .withValue(ContactsContract.RawContacts.AGGREGATION_MODE, ContactsContract.RawContacts.AGGREGATION_MODE_DISABLED)
                            .withValue(ContactsContract.RawContacts.SOURCE_ID, marker)
                            .withYieldAllowed(false)
                            .build()
                    )
                    if (!skipNameRow) {
                        ops.add(
                            ContentProviderOperation.newInsert(dataInsertUri)
                                .withValueBackReference(ContactsContract.Data.RAW_CONTACT_ID, rawIndex)
                                .withValue(ContactsContract.Data.MIMETYPE, ContactsContract.CommonDataKinds.StructuredName.CONTENT_ITEM_TYPE)
                                .withValue(ContactsContract.CommonDataKinds.StructuredName.DISPLAY_NAME, e.name)
                                .build()
                        )
                    }
                    ops.add(
                        ContentProviderOperation.newInsert(dataInsertUri)
                            .withValueBackReference(ContactsContract.Data.RAW_CONTACT_ID, rawIndex)
                            .withValue(ContactsContract.Data.MIMETYPE, ContactsContract.CommonDataKinds.Phone.CONTENT_ITEM_TYPE)
                            .withValue(ContactsContract.CommonDataKinds.Phone.NUMBER, e.phone)
                            .withValue(ContactsContract.CommonDataKinds.Phone.TYPE, ContactsContract.CommonDataKinds.Phone.TYPE_MOBILE)
                            .build()
                    )
                    if (useNote) {
                        ops.add(
                            ContentProviderOperation.newInsert(dataInsertUri)
                                .withValueBackReference(ContactsContract.Data.RAW_CONTACT_ID, rawIndex)
                                .withValue(ContactsContract.Data.MIMETYPE, ContactsContract.CommonDataKinds.Note.CONTENT_ITEM_TYPE)
                                .withValue(ContactsContract.CommonDataKinds.Note.NOTE, marker)
                                .build()
                        )
                    }
                }
                return ops to rawIndexes
            }

            /** Inserts [entries]; on failure splits in half recursively so one bad contact never aborts the run. */
            fun process(entries: List<Entry>) {
                if (entries.isEmpty() || cancelRequested.get()) return
                waitIfPaused()
                if (cancelRequested.get()) return
                val (ops, rawIndexes) = buildOps(entries)
                val batchStartNs = System.nanoTime()
                try {
                    val results = contentResolver.applyBatch(ContactsContract.AUTHORITY, ops)
                    val batchMs = (System.nanoTime() - batchStartNs) / 1_000_000L
                    batches++; insertMsTotal += batchMs; if (batchMs > maxBatchMs) maxBatchMs = batchMs
                    val epoch = System.currentTimeMillis()
                    val events = ArrayList<Map<String, Any?>>(entries.size)
                    val newIds = ArrayList<String>()
                    val histLines = ArrayList<String>()
                    for (j in entries.indices) {
                        val e = entries[j]
                        val uri = results.getOrNull(rawIndexes[j])?.uri
                        if (uri != null) {
                            created++; processed++
                            seen.add(e.key)
                            rate.add(nowMs())
                            val seg = uri.lastPathSegment ?: "0"
                            newIds.add(seg)
                            histLines.add(histLine(e.phone, seg, "CREATED", epoch))
                        } else {
                            failed++; processed++; providerErrors++
                            failedIndexes.add(e.index)
                            histLines.add(histLine(e.phone, "0", "FAILED", epoch))
                        }
                        events.add(snapshot())
                    }
                    // ids + history are flushed per confirmed batch (never per-contact file opens)
                    writeLines(idsWriter, newIds)
                    writeLines(histWriter, histLines)
                    postEvents(events)
                    if (!markerChecked) {
                        // Some ROMs drop SOURCE_ID: verify once and fall back to a Note marker for the rest.
                        markerChecked = true
                        var found = 0
                        contentResolver.query(
                            ContactsContract.RawContacts.CONTENT_URI, arrayOf(ContactsContract.RawContacts._ID),
                            "${ContactsContract.RawContacts.SOURCE_ID}=?", arrayOf(marker), null
                        )?.use { found = it.count }
                        if (found == 0) useNote = true
                    }
                } catch (ex: Exception) {
                    providerErrors++
                    error = ex.message ?: "Contact provider error"
                    if (entries.size == 1) {
                        failed++; processed++
                        failedIndexes.add(entries[0].index)
                        writeLines(histWriter, listOf(histLine(entries[0].phone, "0", "FAILED", System.currentTimeMillis())))
                        postEvents(listOf(snapshot()))
                        return
                    }
                    val mid = entries.size / 2
                    process(entries.subList(0, mid))
                    process(entries.subList(mid, entries.size))
                }
            }

            var cursor = 0
            while (cursor < steps && !cancelRequested.get()) {
                waitIfPaused()
                if (cancelRequested.get()) break
                // assemble the next adaptive batch; duplicate outcomes are known right here, emit them now (+1 each)
                val entries = ArrayList<Entry>()
                val skipEvents = ArrayList<Map<String, Any?>>()
                while (entries.size < batchSize && cursor < steps && !cancelRequested.get()) {
                    val pos = cursor++
                    val phone = source.phoneAt(pos)
                    val key = source.keyAt(pos)
                    if (!allowDuplicates && seen.contains(key)) {
                        skipped++; processed++
                        skipEvents.add(snapshot())
                        continue
                    }
                    entries.add(Entry(source.logicalIndex(pos), phone, key, source.nameAt(pos)))
                }
                if (skipEvents.isNotEmpty()) postEvents(skipEvents)
                if (entries.isEmpty()) break
                if (cancelRequested.get()) break
                val batchStartNs = System.nanoTime()
                process(entries)
                val batchMs = (System.nanoTime() - batchStartNs) / 1_000_000.0
                // throughput-seeking sizing: probe sizes, keep the best measured rate
                batchSize = sizer.onBatchDone(entries.size, batchMs)
            }
        } finally {
            try { idsWriter?.close() } catch (_: Exception) { }
            try { histWriter?.close() } catch (_: Exception) { }
        }
        val elapsedMs = (System.nanoTime() - startedNs) / 1_000_000.0
        val insertRate = if (insertMsTotal > 0) created * 1000.0 / insertMsTotal else 0.0
        val gProcessed = baseProcessed + processed
        return mapOf(
            "requested" to steps, "total" to globalTotal,
            "created" to (baseCreated + created), "skipped" to (baseSkipped + skipped), "duplicates" to (baseSkipped + skipped),
            "failed" to (baseFailed + failed), "processed" to gProcessed,
            "remaining" to (globalTotal - gProcessed).coerceAtLeast(0), "pending" to (globalTotal - gProcessed).coerceAtLeast(0),
            "elapsedMs" to elapsedMs.toLong(), "prepMs" to prepMs, "insertMs" to insertMsTotal,
            "insertRate" to insertRate, "batches" to batches, "maxBatchMs" to maxBatchMs,
            "providerErrors" to providerErrors, "failedIndexes" to failedIndexes.toList(),
            "batchSize" to batchSize, "bestBatchSize" to sizer.bestSize,
            "rate" to if (elapsedMs > 0) created * 1000.0 / elapsedMs else 0.0,
            "instantRate" to rate.instant(nowMs()),
            "stopped" to cancelRequested.get(), "error" to if (failed > 0) error else null
        )
    }

    // ------------------------------------------------------------------ preview / list
    private fun previewCreate(startPhone: String, count: Int): Map<String, Any?> {
        val prepStartNs = System.nanoTime()
        val first = startPhone.toLongOrNull() ?: throw IllegalArgumentException("Phone number is out of range")
        val max = "9".repeat(startPhone.length).toLong()
        if (first + count - 1 > max) throw IllegalArgumentException("Generated phone number exceeds input length")
        val targets = HashSet<Long>()
        for (i in 0 until count) targets.add((first + i) % 10000000000L)
        val deviceKeys = existingTargetKeys(targets)
        val histKeys = historyTargetKeys(targets)
        val dupKeys = HashSet<Long>()
        dupKeys.addAll(deviceKeys)
        dupKeys.addAll(histKeys)
        val historyOnly = histKeys.count { !deviceKeys.contains(it) }
        val samples = ArrayList<String>()
        var i = 0
        while (i < count && samples.size < 5) {
            val key = (first + i) % 10000000000L
            if (dupKeys.contains(key)) samples.add((first + i).toString().padStart(startPhone.length, '0'))
            i++
        }
        val prepMs = (System.nanoTime() - prepStartNs) / 1_000_000L
        return mapOf("requested" to count, "duplicates" to dupKeys.size, "historyDuplicates" to historyOnly, "samples" to samples, "prepMs" to prepMs)
    }

    /** Latest history entry per number (created / deleted / failed / legacy), newest first. */
    private fun listHistory(): Map<String, Any?> {
        val latest = historyLatest(null)
        var cCreated = 0; var cDeleted = 0; var cFailed = 0; var cPrevious = 0
        for (e in latest.values) {
            when (e.status) {
                "CREATED" -> cCreated++
                "DELETED" -> cDeleted++
                "FAILED" -> cFailed++
                else -> cPrevious++
            }
        }
        val items = latest.values.sortedByDescending { it.epochMs }.take(30000)
            .map { mapOf("n" to it.phone, "s" to it.status, "t" to it.epochMs) }
        return mapOf(
            "total" to latest.size, "createdCount" to cCreated, "deletedCount" to cDeleted,
            "failedCount" to cFailed, "previousCount" to cPrevious, "items" to items
        )
    }

    private fun listCreated(): Map<String, Any?> {
        val ids = collectCreatedIds()
        val rows = ArrayList<Pair<String, String>>()
        if (ids.isNotEmpty()) {
            // chunked by raw id instead of scanning the whole Phone view
            ids.chunked(400).forEach { chunk ->
                contentResolver.query(
                    ContactsContract.CommonDataKinds.Phone.CONTENT_URI,
                    arrayOf(
                        ContactsContract.CommonDataKinds.Phone.NUMBER,
                        ContactsContract.CommonDataKinds.Phone.DISPLAY_NAME
                    ),
                    "${ContactsContract.CommonDataKinds.Phone.RAW_CONTACT_ID} IN (${chunk.joinToString(",")})", null, null
                )?.use { c ->
                    while (c.moveToNext()) rows.add(Pair(c.getString(0) ?: "", c.getString(1) ?: ""))
                }
            }
        }
        rows.sortBy { it.first }
        val limit = 30000
        val items = rows.take(limit).map { mapOf("n" to it.first, "d" to it.second) }
        return mapOf("total" to ids.size, "items" to items)
    }

    // ------------------------------------------------------------------ delete
    /**
     * Delete engine v3 — rebuilt from scratch around verification:
     *  stage 1 direct selection delete (normal)      stage 2 direct selection delete (syncadapter)
     *  stage 3 aggregated-Contact delete (normal)    stage 4 aggregated-Contact delete (syncadapter)
     *  stage 5 per-id raw URI                        stage 6 per-id raw+sync URI
     *  stage 7 per-id Lookup URI (contact id + lookup key)
     * A stage runs ONLY for ids that survived the previous one. Provider row-counts
     * are the per-chunk confirmation (re-verified by query whenever a count is
     * partial), and the FINAL result is always a fresh re-query of the original
     * ids: if a contact is still in the provider, it is reported as remaining —
     * never as deleted. Every verified deletion emits its own +1 event.
     */
    private fun deleteJob(ids: List<Long>, clearRecorded: Boolean, knownNumberById: Map<Long, String> = emptyMap()): Map<String, Any?> {
        val startedNs = System.nanoTime()
        val total = ids.size
        val raw = ContactsContract.RawContacts.CONTENT_URI
        val rawSync = syncUri(raw)
        val contactsUri = ContactsContract.Contacts.CONTENT_URI
        val contactsSync = syncUri(contactsUri)
        var deleted = 0
        var error: String? = null
        var providerErrors = 0
        var batches = 0
        var deleteMsTotal = 0L
        val used = ArrayList<String>()
        val rate = RateTracker()

        // ---- prep: capture numbers per id (history DELETED lines are written only for ids verified gone)
        val prepStartNs = System.nanoTime()
        val numberById = HashMap<Long, String>(knownNumberById)
        if (total > 0) {
            for ((k, v) in phoneNumbersOfRawIds(ids)) {
                if (v.isNotBlank() && !numberById.containsKey(k)) numberById[k] = v
            }
        }
        val prepMs = (System.nanoTime() - prepStartNs) / 1_000_000L

        fun snapshot(): Map<String, Any?> {
            val elapsed = (System.nanoTime() - startedNs) / 1_000_000.0
            return mapOf(
                "done" to deleted, "deleted" to deleted, "failed" to 0,
                "processed" to deleted, "total" to total,
                "pending" to (total - deleted).coerceAtLeast(0),
                "rate" to if (elapsed > 0) deleted * 1000.0 / elapsed else 0.0,
                "instantRate" to rate.instant(nowMs()),
                "elapsedMs" to elapsed.toLong(),
                "paused" to pauseRequested.get()
            )
        }

        /** Emits [count] honest +1 events after the provider confirmed that many deletions. */
        fun emitDeleted(count: Int) {
            if (count <= 0) return
            val events = ArrayList<Map<String, Any?>>(count)
            repeat(count) {
                deleted++
                rate.add(nowMs())
                events.add(snapshot())
            }
            postProgressEvents("deleteProgress", events)
        }

        fun aliveSet(coll: Collection<Long>): HashSet<Long> = aliveRawIds(coll).toHashSet()

        /** Direct ContentResolver.delete on RawContacts, 500 ids per statement. */
        fun directRawStage(current: List<Long>, uri: Uri, label: String): List<Long> {
            val survivors = ArrayList<Long>()
            if (current.isEmpty()) return survivors
            val groups = current.chunked(500)
            var gi = 0
            while (gi < groups.size) {
                val chunk = groups[gi++]
                waitIfPaused()
                if (cancelRequested.get()) {
                    survivors.addAll(chunk)
                    while (gi < groups.size) survivors.addAll(groups[gi++])
                    break
                }
                val sel = "${ContactsContract.RawContacts._ID} IN (${chunk.joinToString(",")})"
                val b0 = System.nanoTime()
                try {
                    val cnt = contentResolver.delete(uri, sel, null)
                    batches++; deleteMsTotal += (System.nanoTime() - b0) / 1_000_000L
                    if (cnt >= chunk.size) {
                        emitDeleted(chunk.size)
                    } else {
                        val alive = aliveSet(chunk)
                        emitDeleted(chunk.size - alive.size)
                        chunk.filter { alive.contains(it) }.forEach { survivors.add(it) }
                    }
                } catch (e: Exception) {
                    providerErrors++
                    error = e.message ?: e.javaClass.simpleName
                    val alive = aliveSet(chunk)
                    emitDeleted(chunk.size - alive.size)
                    chunk.filter { alive.contains(it) }.forEach { survivors.add(it) }
                }
            }
            if (survivors.size < current.size) used.add("$label:${current.size - survivors.size}")
            return survivors
        }

        fun rawToContactMap(current: List<Long>): HashMap<Long, Long> {
            val out = HashMap<Long, Long>()
            current.chunked(500).forEach { chunk ->
                contentResolver.query(
                    raw, arrayOf(ContactsContract.RawContacts._ID, ContactsContract.RawContacts.CONTACT_ID),
                    "${ContactsContract.RawContacts._ID} IN (${chunk.joinToString(",")})", null, null
                )?.use { c -> while (c.moveToNext()) { val cid = c.getLong(1); if (cid > 0) out[c.getLong(0)] = cid } }
            }
            return out
        }

        /** Deletes the aggregated Contacts that own the surviving raw contacts, then verifies by raw id. */
        fun contactStage(current: List<Long>, uri: Uri, label: String): List<Long> {
            if (current.isEmpty()) return current
            val cids = rawToContactMap(current).values.toHashSet().toList()
            if (cids.isEmpty()) return current
            val beforeAlive = aliveSet(current)
            val groups = cids.chunked(500)
            var gi = 0
            while (gi < groups.size) {
                val chunk = groups[gi++]
                waitIfPaused()
                if (cancelRequested.get()) break
                val sel = "${ContactsContract.Contacts._ID} IN (${chunk.joinToString(",")})"
                val b0 = System.nanoTime()
                try {
                    contentResolver.delete(uri, sel, null)
                    batches++; deleteMsTotal += (System.nanoTime() - b0) / 1_000_000L
                } catch (e: Exception) {
                    providerErrors++
                    error = e.message ?: e.javaClass.simpleName
                }
            }
            val afterAlive = aliveSet(current)
            val gone = beforeAlive.size - afterAlive.size
            emitDeleted(gone.coerceAtLeast(0))
            if (gone > 0) used.add("$label:$gone")
            return current.filter { afterAlive.contains(it) }
        }

        fun perIdStage(current: List<Long>, label: String, uriOf: (Long) -> Uri): List<Long> {
            val survivors = ArrayList<Long>()
            if (current.isEmpty()) return survivors
            val groups = current.chunked(deletePerIdBatch)
            var gi = 0
            while (gi < groups.size) {
                val batch = groups[gi++]
                waitIfPaused()
                if (cancelRequested.get()) {
                    survivors.addAll(batch)
                    while (gi < groups.size) survivors.addAll(groups[gi++])
                    break
                }
                val ops = ArrayList<ContentProviderOperation>(batch.size)
                for (id in batch) ops.add(ContentProviderOperation.newDelete(uriOf(id)).build())
                val b0 = System.nanoTime()
                try {
                    val results = contentResolver.applyBatch(ContactsContract.AUTHORITY, ops)
                    batches++; deleteMsTotal += (System.nanoTime() - b0) / 1_000_000L
                    var cntDeleted = 0
                    for (j in batch.indices) {
                        val cnt = results.getOrNull(j)?.count ?: 0
                        if (cnt > 0) cntDeleted++ else survivors.add(batch[j])
                    }
                    emitDeleted(cntDeleted)
                } catch (e: Exception) {
                    providerErrors++
                    error = e.message ?: e.javaClass.simpleName
                    val alive = aliveSet(batch)
                    emitDeleted(batch.size - alive.size)
                    batch.filter { alive.contains(it) }.forEach { survivors.add(it) }
                }
            }
            if (survivors.size < current.size) used.add("$label:${current.size - survivors.size}")
            return survivors
        }

        fun lookupStage(current: List<Long>): List<Long> {
            if (current.isEmpty()) return current
            val rawToContact = rawToContactMap(current)
            if (rawToContact.isEmpty()) return current
            val contactLookup = HashMap<Long, String>()
            rawToContact.values.toHashSet().toList().chunked(500).forEach { chunk ->
                contentResolver.query(
                    contactsUri, arrayOf(ContactsContract.Contacts._ID, ContactsContract.Contacts.LOOKUP_KEY),
                    "${ContactsContract.Contacts._ID} IN (${chunk.joinToString(",")})", null, null
                )?.use { c -> while (c.moveToNext()) { val lk = c.getString(1); if (!lk.isNullOrEmpty()) contactLookup[c.getLong(0)] = lk } }
            }
            return perIdStage(current, "per-lookup") { id ->
                val cid = rawToContact[id]
                val lk = cid?.let { contactLookup[it] }
                if (cid != null && lk != null) ContactsContract.Contacts.getLookupUri(cid, lk)
                else ContentUris.withAppendedId(raw, id)
            }
        }

        var pending: List<Long> = ids
        if (pending.isNotEmpty() && !cancelRequested.get()) { waitIfPaused(); pending = directRawStage(pending, raw, "direct-raw") }
        if (pending.isNotEmpty() && !cancelRequested.get()) { waitIfPaused(); pending = directRawStage(pending, rawSync, "direct-raw+sync") }
        if (pending.isNotEmpty() && !cancelRequested.get()) { waitIfPaused(); pending = contactStage(pending, contactsUri, "contact") }
        if (pending.isNotEmpty() && !cancelRequested.get()) { waitIfPaused(); pending = contactStage(pending, contactsSync, "contact+sync") }
        if (pending.isNotEmpty() && !cancelRequested.get()) { waitIfPaused(); pending = perIdStage(pending, "per-id") { ContentUris.withAppendedId(raw, it) } }
        if (pending.isNotEmpty() && !cancelRequested.get()) { waitIfPaused(); pending = perIdStage(pending, "per-id+sync") { ContentUris.withAppendedId(rawSync, it) } }
        if (pending.isNotEmpty() && !cancelRequested.get()) { waitIfPaused(); pending = lookupStage(pending) }

        // ---- definitive verification: one fresh indexed re-query of the ORIGINAL ids.
        // Whatever is still in the provider here is reported as remaining, full stop.
        val stillSet = aliveSet(ids)
        val stillAlive = ids.filter { stillSet.contains(it) }
        val actuallyDeleted = total - stillAlive.size

        // ---- history: DELETED lines only for numbers verified gone (history itself is never erased)
        try {
            val w = openAppendWriter(historyFile)
            if (w != null) {
                try {
                    val epoch = System.currentTimeMillis()
                    val lines = ids.filter { !stillSet.contains(it) }.mapNotNull { numberById[it] }
                        .filter { it.isNotBlank() }.distinct().map { histLine(it, "0", "DELETED", epoch) }
                    writeLines(w, lines)
                } finally {
                    try { w.close() } catch (_: Exception) { }
                }
            }
        } catch (_: Exception) { }

        // ---- diagnostics for survivors (app-op state + owning account types)
        var writeOp = -1
        try {
            val ops = getSystemService(AppOpsManager::class.java)
            writeOp = ops?.checkOpNoThrow(AppOpsManager.OPSTR_WRITE_CONTACTS, Process.myUid(), packageName) ?: -1
        } catch (_: Exception) { }
        var accounts = ""
        if (stillAlive.isNotEmpty()) {
            val acc = LinkedHashSet<String>()
            stillAlive.chunked(500).forEach { chunk ->
                contentResolver.query(
                    raw, arrayOf(ContactsContract.RawContacts.ACCOUNT_TYPE),
                    "${ContactsContract.RawContacts._ID} IN (${chunk.joinToString(",")})", null, null
                )?.use { c -> while (c.moveToNext()) acc.add(c.getString(0) ?: "?") }
            }
            accounts = acc.joinToString(",").take(120)
        }

        val rec = readIds()
        if (rec.isNotEmpty()) writeIds(if (clearRecorded) rec.filter { stillSet.contains(it) } else rec.filter { stillSet.contains(it) || !ids.toHashSet().contains(it) })
        val elapsedMs = (System.nanoTime() - startedNs) / 1_000_000.0
        val deleteRate = if (deleteMsTotal > 0) actuallyDeleted * 1000.0 / deleteMsTotal else 0.0
        return mapOf(
            "requested" to total, "deleted" to actuallyDeleted, "failed" to stillAlive.size,
            "remaining" to stillAlive.size, "pending" to stillAlive.size, "processed" to total,
            "elapsedMs" to elapsedMs.toLong(), "prepMs" to prepMs, "deleteMs" to deleteMsTotal,
            "deleteRate" to deleteRate, "batches" to batches, "providerErrors" to providerErrors,
            "writeOp" to writeOp, "accounts" to accounts, "verified" to true,
            "rate" to if (elapsedMs > 0) actuallyDeleted * 1000.0 / elapsedMs else 0.0,
            "instantRate" to rate.instant(nowMs()), "stopped" to cancelRequested.get(),
            "error" to (if (stillAlive.isNotEmpty() && actuallyDeleted == 0 && !cancelRequested.get()) "blocked: ${error ?: "provider refused"}" else null),
            "method" to used.joinToString(", ")
        )
    }

    // ------------------------------------------------------------------ benchmark
    /**
     * Real on-device benchmark: creates [count] contacts, VERIFIES them by
     * re-querying the provider (verified = present after − present before),
     * deletes them, verifies they are gone, and reports prep/insert/verify/delete
     * times, verified rates, CPU time and PSS memory. Numbers used are recorded
     * in history like any other creation (they were really created + deleted).
     */
    private fun benchmarkJob(startPhone: String, count: Int, skipNameRow: Boolean): Map<String, Any?> {
        val startedNs = System.nanoTime()
        val cpu0 = Process.getElapsedCpuTime()
        val ram0 = try { Debug.getPss() } catch (_: Exception) { 0 }
        val first = startPhone.toLongOrNull() ?: throw IllegalArgumentException("Phone number is out of range")
        val max = "9".repeat(startPhone.length).toLong()
        if (first + count - 1 > max) throw IllegalArgumentException("Generated phone number exceeds input length")
        val targets = HashSet<Long>()
        for (i in 0 until count) targets.add((first + i) % 10000000000L)
        val preDevice = existingTargetKeys(targets)
        val beforeIds = readIds().toHashSet()
        val benchId = "bench${System.currentTimeMillis()}"

        val createRes = createEngine(RangeTodo(first, startPhone.length, count, "Benchmark"), benchId, false, skipNameRow, true, 0, 0, 0, 0)
        val stoppedDuringCreate = cancelRequested.get()

        val verify0Ns = System.nanoTime()
        val postDevice = existingTargetKeys(targets)
        val verifyMs = (System.nanoTime() - verify0Ns) / 1_000_000L
        var verifiedCreated = 0
        for (k in postDevice) if (!preDevice.contains(k)) verifiedCreated++

        // ids created by this benchmark: recorded-diff (append-only during the run) ∪ marker query
        val benchIdSet = HashSet<Long>()
        try {
            contentResolver.query(
                ContactsContract.RawContacts.CONTENT_URI, arrayOf(ContactsContract.RawContacts._ID),
                "${ContactsContract.RawContacts.SOURCE_ID}=?", arrayOf("$markerPrefix$benchId"), null
            )?.use { c -> while (c.moveToNext()) benchIdSet.add(c.getLong(0)) }
        } catch (_: Exception) { }
        for (id in readIds()) if (!beforeIds.contains(id)) benchIdSet.add(id)
        val benchRawIds = benchIdSet.toList()

        // Cleanup must run even if the user stopped mid-create.
        if (cancelRequested.get()) cancelRequested.set(false)
        pauseRequested.set(false)
        var delDeleted = 0; var delRemaining = 0; var delMs = 0L; var delElapsedMs = 0L; var delErrors = 0
        if (benchRawIds.isNotEmpty()) {
            val delRes = deleteJob(benchRawIds, false)
            delDeleted = (delRes["deleted"] as? Number)?.toInt() ?: 0
            delRemaining = (delRes["remaining"] as? Number)?.toInt() ?: 0
            delMs = (delRes["deleteMs"] as? Number)?.toLong() ?: 0L
            delElapsedMs = (delRes["elapsedMs"] as? Number)?.toLong() ?: 0L
            delErrors = (delRes["providerErrors"] as? Number)?.toInt() ?: 0
        }

        val createElapsedMs = (createRes["elapsedMs"] as? Number)?.toLong() ?: 0L
        val insertMs = (createRes["insertMs"] as? Number)?.toLong() ?: 0L
        val totalElapsedMs = (System.nanoTime() - startedNs) / 1_000_000L
        val ramAfter = try { Debug.getPss() } catch (_: Exception) { 0 }
        fun rateOf(n: Int, ms: Long): Double = if (ms > 0) n * 1000.0 / ms else 0.0
        return mapOf(
            "requested" to count,
            "createReported" to ((createRes["created"] as? Number)?.toInt() ?: 0),
            "verifiedCreated" to verifiedCreated,
            "duplicates" to ((createRes["skipped"] as? Number)?.toInt() ?: 0),
            "failed" to ((createRes["failed"] as? Number)?.toInt() ?: 0),
            "prepMs" to ((createRes["prepMs"] as? Number)?.toLong() ?: 0L),
            "insertMs" to insertMs,
            "verifyMs" to verifyMs,
            "createElapsedMs" to createElapsedMs,
            "createRate" to rateOf(verifiedCreated, createElapsedMs),
            "insertRate" to rateOf(verifiedCreated, insertMs),
            "deletedVerified" to delDeleted,
            "remainingAfterDelete" to delRemaining,
            "deleteMs" to delMs,
            "deleteElapsedMs" to delElapsedMs,
            "deleteRate" to rateOf(delDeleted, delElapsedMs),
            "totalElapsedMs" to totalElapsedMs,
            "cpuMs" to (Process.getElapsedCpuTime() - cpu0),
            "ramBeforeKb" to ram0, "ramAfterKb" to ramAfter, "ramDeltaKb" to (ramAfter - ram0),
            "device" to "${Build.MANUFACTURER} ${Build.MODEL} · Android ${Build.VERSION.RELEASE} (API ${Build.VERSION.SDK_INT})",
            "batchSize" to ((createRes["batchSize"] as? Number)?.toInt() ?: 0),
            "bestBatchSize" to ((createRes["bestBatchSize"] as? Number)?.toInt() ?: 0),
            "batches" to ((createRes["batches"] as? Number)?.toInt() ?: 0),
            "maxBatchMs" to ((createRes["maxBatchMs"] as? Number)?.toLong() ?: 0L),
            "providerErrors" to (((createRes["providerErrors"] as? Number)?.toInt() ?: 0) + delErrors),
            "skipNameRow" to skipNameRow,
            "stopped" to stoppedDuringCreate
        )
    }

    override fun onDestroy() {
        cancelRequested.set(true)
        executor.shutdown()
        super.onDestroy()
    }
}
