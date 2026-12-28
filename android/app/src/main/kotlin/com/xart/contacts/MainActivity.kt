package com.xart.contacts

import android.Manifest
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
class MainActivity : FlutterActivity() {
    private val channelName = "com.xart.contacts/native"
    private val executor = Executors.newSingleThreadExecutor()
    private var methodChannel: MethodChannel? = null
    private var permissionResult: MethodChannel.Result? = null
    private val permissionCode = 7401
    private val cancelRequested = AtomicBoolean(false)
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
                    if (!phone.matches(Regex("\\d{7,15}")) || name.length > 60 || count !in 1..maxContactsPerRequest) {
                        result.error("invalid_args", "Invalid contact generation arguments", null); return@setMethodCallHandler
                    }
                    runJob(result) { createJob(phone, name, count, batchId, allowDup) }
                }
                "stopCreation" -> { cancelRequested.set(true); result.success(true) }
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
                        if (del) deleteJob(found.map { it.first }, false, found.map { it.second })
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

    /** Keys of [targets] present in the permanent local history ( survives deletion). */
    private fun historyTargetKeys(targets: HashSet<Long>): HashSet<Long> {
        val found = HashSet<Long>()
        if (targets.isEmpty() || !historyFile.exists()) return found
        try {
            historyFile.forEachLine { line ->
                val k = numberKeyLong(line.trim())
                if (k != null && targets.contains(k)) found.add(k)
            }
        } catch (_: Exception) { }
        return found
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
    private data class Entry(val index: Int, val phone: String, val key: Long)

    private fun createJob(startPhone: String, baseName: String, count: Int, batchId: String, allowDuplicates: Boolean): Map<String, Any?> {
        val startedNs = System.nanoTime()
        val first = startPhone.toLongOrNull() ?: throw IllegalArgumentException("Phone number is out of range")
        val max = "9".repeat(startPhone.length).toLong()
        if (first + count - 1 > max) throw IllegalArgumentException("Generated phone number exceeds input length")
        val marker = "$markerPrefix$batchId"
        val trimmedName = baseName.trim()

        // ---- prep phase (measured separately): target keys + device scan + history scan
        val prepStartNs = System.nanoTime()
        val targets = HashSet<Long>()
        for (i in 0 until count) targets.add((first + i) % 10000000000L)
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
        val rate = RateTracker()
        val rawSyncUri = syncUri(ContactsContract.RawContacts.CONTENT_URI)
        val dataSyncUri = syncUri(ContactsContract.Data.CONTENT_URI)

        fun snapshot(): Map<String, Any?> {
            val elapsed = (System.nanoTime() - startedNs) / 1_000_000.0
            val now = nowMs()
            return mapOf(
                "created" to created, "skipped" to skipped, "failed" to failed,
                "processed" to processed, "total" to count,
                "pending" to (count - processed).coerceAtLeast(0),
                "rate" to if (elapsed > 0) created * 1000.0 / elapsed else 0.0,
                "instantRate" to rate.instant(now),
                "elapsedMs" to elapsed.toLong()
            )
        }

        val idsWriter = openAppendWriter(idsFile)
        val histWriter = openAppendWriter(historyFile)
        try {
            fun buildOps(entries: List<Entry>): Pair<ArrayList<ContentProviderOperation>, IntArray> {
                val ops = ArrayList<ContentProviderOperation>(entries.size * if (useNote) 4 else 3)
                val rawIndexes = IntArray(entries.size)
                for (j in entries.indices) {
                    val e = entries[j]
                    val name = if (trimmedName.isEmpty()) "xArt Contact ${e.index + 1}" else if (e.index == 0) trimmedName else "$trimmedName ${e.index + 1}"
                    val rawIndex = ops.size
                    rawIndexes[j] = rawIndex
                    ops.add(
                        ContentProviderOperation.newInsert(rawSyncUri)
                            .withValue(ContactsContract.RawContacts.ACCOUNT_TYPE, null)
                            .withValue(ContactsContract.RawContacts.ACCOUNT_NAME, null)
                            .withValue(ContactsContract.RawContacts.AGGREGATION_MODE, ContactsContract.RawContacts.AGGREGATION_MODE_DISABLED)
                            .withValue(ContactsContract.RawContacts.SOURCE_ID, marker)
                            .build()
                    )
                    ops.add(
                        ContentProviderOperation.newInsert(dataSyncUri)
                            .withValueBackReference(ContactsContract.Data.RAW_CONTACT_ID, rawIndex)
                            .withValue(ContactsContract.Data.MIMETYPE, ContactsContract.CommonDataKinds.StructuredName.CONTENT_ITEM_TYPE)
                            .withValue(ContactsContract.CommonDataKinds.StructuredName.DISPLAY_NAME, name)
                            .build()
                    )
                    ops.add(
                        ContentProviderOperation.newInsert(dataSyncUri)
                            .withValueBackReference(ContactsContract.Data.RAW_CONTACT_ID, rawIndex)
                            .withValue(ContactsContract.Data.MIMETYPE, ContactsContract.CommonDataKinds.Phone.CONTENT_ITEM_TYPE)
                            .withValue(ContactsContract.CommonDataKinds.Phone.NUMBER, e.phone)
                            .withValue(ContactsContract.CommonDataKinds.Phone.TYPE, ContactsContract.CommonDataKinds.Phone.TYPE_MOBILE)
                            .build()
                    )
                    if (useNote) {
                        ops.add(
                            ContentProviderOperation.newInsert(dataSyncUri)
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
                val (ops, rawIndexes) = buildOps(entries)
                val batchStartNs = System.nanoTime()
                try {
                    val results = contentResolver.applyBatch(ContactsContract.AUTHORITY, ops)
                    val batchMs = (System.nanoTime() - batchStartNs) / 1_000_000L
                    batches++; insertMsTotal += batchMs; if (batchMs > maxBatchMs) maxBatchMs = batchMs
                    val events = ArrayList<Map<String, Any?>>(entries.size)
                    val newIds = ArrayList<String>()
                    val newHistory = ArrayList<String>()
                    for (j in entries.indices) {
                        val e = entries[j]
                        val uri = results.getOrNull(rawIndexes[j])?.uri
                        if (uri != null) {
                            created++; processed++
                            seen.add(e.key)
                            rate.add(nowMs())
                            uri.lastPathSegment?.let { newIds.add(it) }
                            newHistory.add(e.phone)
                        } else {
                            failed++; processed++; providerErrors++
                        }
                        events.add(snapshot())
                    }
                    // ids + history are flushed per confirmed batch (never per contact file opens)
                    writeLines(idsWriter, newIds)
                    writeLines(histWriter, newHistory)
                    postProgressEvents("creationProgress", events)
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
                        postProgressEvents("creationProgress", listOf(snapshot()))
                        return
                    }
                    val mid = entries.size / 2
                    process(entries.subList(0, mid))
                    process(entries.subList(mid, entries.size))
                }
            }

            var cursor = 0
            var batchSize = 10
            var emaPerContactMs = 0.0
            while (cursor < count && !cancelRequested.get()) {
                // assemble the next adaptive batch; duplicate outcomes are known right here, emit them now (+1 each)
                val entries = ArrayList<Entry>()
                val skipEvents = ArrayList<Map<String, Any?>>()
                while (entries.size < batchSize && cursor < count && !cancelRequested.get()) {
                    val index = cursor++
                    val phone = (first + index).toString().padStart(startPhone.length, '0')
                    val key = (first + index) % 10000000000L
                    if (!allowDuplicates && seen.contains(key)) {
                        skipped++; processed++
                        skipEvents.add(snapshot())
                        continue
                    }
                    entries.add(Entry(index, phone, key))
                }
                if (skipEvents.isNotEmpty()) postProgressEvents("creationProgress", skipEvents)
                if (entries.isEmpty()) break
                if (cancelRequested.get()) break
                val batchStartNs = System.nanoTime()
                process(entries)
                val batchMs = (System.nanoTime() - batchStartNs) / 1_000_000.0
                // adapt: aim for ~targetMs confirmation latency, clamp 5..100
                val perContact = batchMs / entries.size.coerceAtLeast(1)
                emaPerContactMs = if (emaPerContactMs == 0.0) perContact else 0.65 * emaPerContactMs + 0.35 * perContact
                if (emaPerContactMs > 0) {
                    val target = (createBatchTargetMs / emaPerContactMs).roundToInt()
                    batchSize = target.coerceIn(createBatchMin, createBatchMax)
                }
            }
        } finally {
            try { idsWriter?.close() } catch (_: Exception) { }
            try { histWriter?.close() } catch (_: Exception) { }
        }
        val elapsedMs = (System.nanoTime() - startedNs) / 1_000_000.0
        val insertRate = if (insertMsTotal > 0) created * 1000.0 / insertMsTotal else 0.0
        return mapOf(
            "requested" to count, "created" to created, "skipped" to skipped, "duplicates" to skipped,
            "failed" to failed, "processed" to processed,
            "remaining" to (count - processed).coerceAtLeast(0), "pending" to (count - processed).coerceAtLeast(0),
            "elapsedMs" to elapsedMs.toLong(), "prepMs" to prepMs, "insertMs" to insertMsTotal,
            "insertRate" to insertRate, "batches" to batches, "maxBatchMs" to maxBatchMs,
            "providerErrors" to providerErrors,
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
        val dupKeys = HashSet<Long>()
        dupKeys.addAll(existingTargetKeys(targets))
        dupKeys.addAll(historyTargetKeys(targets))
        val samples = ArrayList<String>()
        var i = 0
        while (i < count && samples.size < 5) {
            val key = (first + i) % 10000000000L
            if (dupKeys.contains(key)) samples.add((first + i).toString().padStart(startPhone.length, '0'))
            i++
        }
        val prepMs = (System.nanoTime() - prepStartNs) / 1_000_000L
        return mapOf("requested" to count, "duplicates" to dupKeys.size, "samples" to samples, "prepMs" to prepMs)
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
     * Deletes the given raw contacts.
     * Fast path: selection delete with caller_is_syncadapter on the raw URI, 500 ids
     * per statement, 2 statements per transaction. Row counts returned by the
     * provider are the confirmation — only partial statements are re-verified.
     * Fallback stages run ONLY for ids that actually survive a stage:
     *  1 selection+sync  2 selection  3 per-id+sync  4 per-id  5 aggregated Contact
     * Every confirmed deletion emits its own +1 progress event, in order.
     */
    private fun deleteJob(ids: List<Long>, clearRecorded: Boolean, knownNumbers: List<String> = emptyList()): Map<String, Any?> {
        val startedNs = System.nanoTime()
        val total = ids.size
        val raw = ContactsContract.RawContacts.CONTENT_URI
        val rawSync = syncUri(raw)
        val contactsSync = syncUri(ContactsContract.Contacts.CONTENT_URI)
        val contactsUri = ContactsContract.Contacts.CONTENT_URI
        var deleted = 0
        var error: String? = null
        var providerErrors = 0
        var batches = 0
        var deleteMsTotal = 0L
        val used = ArrayList<String>()
        val rate = RateTracker()

        // ---- prep: capture numbers into permanent history BEFORE anything is deleted
        val prepStartNs = System.nanoTime()
        val histWriter = openAppendWriter(historyFile)
        try {
            val captured = LinkedHashSet<String>()
            captured.addAll(knownNumbers.filter { it.isNotBlank() })
            if (total > 0) captured.addAll(phoneNumbersOfRawIds(ids).values.filter { it.isNotBlank() })
            writeLines(histWriter, captured.toList())
        } finally {
            try { histWriter?.close() } catch (_: Exception) { }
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
                "elapsedMs" to elapsed.toLong()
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

        fun selectionStage(current: List<Long>, uri: Uri, col: String, label: String): List<Long> {
            val survivors = ArrayList<Long>()
            val groups = current.chunked(deleteIdsPerStatement * deleteStatementsPerBatch)
            var gi = 0
            while (gi < groups.size) {
                val batch = groups[gi++]
                if (cancelRequested.get()) {
                    survivors.addAll(batch)
                    while (gi < groups.size) survivors.addAll(groups[gi++])
                    break
                }
                val chunks = batch.chunked(deleteIdsPerStatement)
                val ops = ArrayList<ContentProviderOperation>(chunks.size)
                for (c in chunks) ops.add(ContentProviderOperation.newDelete(uri).withSelection("$col IN (${c.joinToString(",")})", null).build())
                val batchStartNs = System.nanoTime()
                try {
                    val results = contentResolver.applyBatch(ContactsContract.AUTHORITY, ops)
                    val batchMs = (System.nanoTime() - batchStartNs) / 1_000_000L
                    batches++; deleteMsTotal += batchMs
                    var batchDeleted = 0
                    val partial = ArrayList<List<Long>>()
                    for (j in chunks.indices) {
                        val cnt = results.getOrNull(j)?.count ?: 0
                        if (cnt >= chunks[j].size) batchDeleted += chunks[j].size
                        else { batchDeleted += cnt.coerceAtLeast(0); partial.add(chunks[j]) }
                    }
                    if (partial.isNotEmpty()) {
                        // provider reported fewer rows than requested: verify exactly which survived in those chunks
                        val aliveSomewhere = HashSet<Long>()
                        partial.forEach { aliveSomewhere.addAll(aliveRawIds(it)) }
                        val verifiedDeleted = batch.size - aliveSomewhere.size
                        emitDeleted(verifiedDeleted)
                        // survivors keep original order
                        batch.filter { aliveSomewhere.contains(it) }.forEach { survivors.add(it) }
                    } else {
                        emitDeleted(batchDeleted)
                    }
                } catch (e: Exception) {
                    providerErrors++
                    error = e.message ?: e.javaClass.simpleName
                    val alive = aliveRawIds(batch).toHashSet()
                    emitDeleted(batch.size - alive.size)
                    batch.filter { alive.contains(it) }.forEach { survivors.add(it) }
                }
            }
            if (survivors.size < current.size) used.add("$label:${current.size - survivors.size}")
            return survivors
        }

        fun perIdStage(current: List<Long>, uri: Uri, label: String): List<Long> {
            val survivors = ArrayList<Long>()
            val groups = current.chunked(deletePerIdBatch)
            var gi = 0
            while (gi < groups.size) {
                val batch = groups[gi++]
                if (cancelRequested.get()) {
                    survivors.addAll(batch)
                    while (gi < groups.size) survivors.addAll(groups[gi++])
                    break
                }
                val ops = ArrayList<ContentProviderOperation>(batch.size)
                for (id in batch) ops.add(ContentProviderOperation.newDelete(ContentUris.withAppendedId(uri, id)).build())
                val batchStartNs = System.nanoTime()
                try {
                    val results = contentResolver.applyBatch(ContactsContract.AUTHORITY, ops)
                    val batchMs = (System.nanoTime() - batchStartNs) / 1_000_000L
                    batches++; deleteMsTotal += batchMs
                    var cntDeleted = 0
                    for (j in batch.indices) {
                        val cnt = results.getOrNull(j)?.count ?: 0
                        if (cnt > 0) cntDeleted++ else survivors.add(batch[j])
                    }
                    emitDeleted(cntDeleted)
                } catch (e: Exception) {
                    providerErrors++
                    error = e.message ?: e.javaClass.simpleName
                    val alive = aliveRawIds(batch).toHashSet()
                    emitDeleted(batch.size - alive.size)
                    batch.filter { alive.contains(it) }.forEach { survivors.add(it) }
                }
            }
            if (survivors.size < current.size) used.add("$label:${current.size - survivors.size}")
            return survivors
        }

        fun contactStage(current: List<Long>): List<Long> {
            // Map surviving raw ids -> owning aggregated contact ids, delete those contacts,
            // then verify by raw id (the honest unit) and emit exactly that many +1 events.
            val cids = LinkedHashSet<Long>()
            current.chunked(500).forEach { chunk ->
                contentResolver.query(raw, arrayOf(ContactsContract.RawContacts.CONTACT_ID), "${ContactsContract.RawContacts._ID} IN (${chunk.joinToString(",")})", null, null)
                    ?.use { c -> while (c.moveToNext()) { val v = c.getLong(0); if (v > 0) cids.add(v) } }
            }
            if (cids.isEmpty() || cancelRequested.get()) return current
            val beforeAlive = aliveRawIds(current).toHashSet()
            try {
                cids.chunked(deleteIdsPerStatement * deleteStatementsPerBatch).forEach { batch ->
                    if (!cancelRequested.get()) {
                        val chunks = batch.chunked(deleteIdsPerStatement)
                        val ops = ArrayList<ContentProviderOperation>(chunks.size)
                        for (c in chunks) ops.add(ContentProviderOperation.newDelete(contactsSync).withSelection("${ContactsContract.Contacts._ID} IN (${c.joinToString(",")})", null).build())
                        val batchStartNs = System.nanoTime()
                        try {
                            contentResolver.applyBatch(ContactsContract.AUTHORITY, ops)
                            val batchMs = (System.nanoTime() - batchStartNs) / 1_000_000L
                            batches++; deleteMsTotal += batchMs
                        } catch (e: Exception) {
                            providerErrors++
                            error = e.message ?: e.javaClass.simpleName
                        }
                    }
                }
            } catch (_: Exception) { }
            val aliveAfter = aliveRawIds(current).toHashSet()
            val honestDeleted = beforeAlive.size - aliveAfter.size
            emitDeleted(honestDeleted.coerceAtLeast(0))
            if (honestDeleted > 0) used.add("contact:$honestDeleted")
            return current.filter { aliveAfter.contains(it) }
        }

        var pending: List<Long> = ids
        if (pending.isNotEmpty() && !cancelRequested.get()) pending = selectionStage(pending, rawSync, ContactsContract.RawContacts._ID, "selection+sync")
        if (pending.isNotEmpty() && !cancelRequested.get()) pending = selectionStage(pending, raw, ContactsContract.RawContacts._ID, "selection")
        if (pending.isNotEmpty() && !cancelRequested.get()) pending = perIdStage(pending, rawSync, "per-id+sync")
        if (pending.isNotEmpty() && !cancelRequested.get()) pending = perIdStage(pending, raw, "per-id")
        if (pending.isNotEmpty() && !cancelRequested.get()) pending = contactStage(pending)

        val stillAlive = pending
        val actuallyDeleted = total - stillAlive.size
        val stillSet = stillAlive.toHashSet()
        val idSet = ids.toHashSet()
        val rec = readIds()
        if (rec.isNotEmpty()) writeIds(if (clearRecorded) rec.filter { stillSet.contains(it) } else rec.filter { stillSet.contains(it) || !idSet.contains(it) })
        val elapsedMs = (System.nanoTime() - startedNs) / 1_000_000.0
        val deleteRate = if (deleteMsTotal > 0) actuallyDeleted * 1000.0 / deleteMsTotal else 0.0
        return mapOf(
            "requested" to total, "deleted" to actuallyDeleted, "failed" to stillAlive.size,
            "remaining" to stillAlive.size, "pending" to stillAlive.size, "processed" to total,
            "elapsedMs" to elapsedMs.toLong(), "prepMs" to prepMs, "deleteMs" to deleteMsTotal,
            "deleteRate" to deleteRate, "batches" to batches, "providerErrors" to providerErrors,
            "rate" to if (elapsedMs > 0) actuallyDeleted * 1000.0 / elapsedMs else 0.0,
            "instantRate" to rate.instant(nowMs()), "stopped" to cancelRequested.get(),
            "error" to (if (stillAlive.isNotEmpty() && actuallyDeleted == 0 && !cancelRequested.get()) "blocked: ${error ?: "provider refused"}" else null),
            "method" to used.joinToString(", ")
        )
    }

    override fun onDestroy() {
        cancelRequested.set(true)
        executor.shutdown()
        super.onDestroy()
    }
}
