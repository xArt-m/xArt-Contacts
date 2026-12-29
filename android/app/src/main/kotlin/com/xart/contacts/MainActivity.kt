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
import java.io.File
import java.util.UUID
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Offline contact tool.
 *
 * Creation runs on the 20-engine coordinator ([CreateEngine]): deterministic
 * partition → central duplicate pre-scan → common start gate → 20 logical
 * engines feeding one bounded write queue drained by an adaptive writer pool.
 * Deletes keep the proven multi-stage verified delete below.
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
    private val deleteIdsPerStatement = 400
    private val deleteStatementsPerBatch = 6
    private val markerPrefix = "xArtContacts:"
    private val idsFile by lazy { File(filesDir, "created_raw_ids.txt") }
    private val engine by lazy {
        CreateEngine(contentResolver, idsFile, File(filesDir, "run_state.txt")) { event, data ->
            progress(event, data)
        }
    }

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
                    // Acceptance contract: exactly 20 logical engines on every run.
                    val engines = CreateEngine.DEFAULT_ENGINES
                    val detailedEvents = call.argument<Boolean>("detailedEvents") ?: false
                    val writers = call.argument<Int>("writers") ?: CreateEngine.AUTO_WRITERS
                    // The interactive create path is deliberately fixed at 50.
                    // Benchmark-only sizes are passed directly to engine.run.
                    val batchSize = CreateEngine.DEFAULT_BATCH_SIZE
                    val resume = call.argument<Boolean>("resume") ?: false
                    if (!phone.matches(Regex("\\d{7,15}")) || name.length > 60 || count !in 1..maxContactsPerRequest) {
                        result.error("invalid_args", "Invalid contact generation arguments", null); return@setMethodCallHandler
                    }
                    val first = phone.toLongOrNull()
                    val max = "9".repeat(phone.length).toLongOrNull()
                    if (first == null || max == null || first + count - 1 > max) {
                        result.error("invalid_args", "Generated phone number exceeds input length", null); return@setMethodCallHandler
                    }
                    runJob(result) { engine.run(phone, name, count, batchId, allowDup, engines, writers, batchSize, resume, detailedEvents) }
                }
                "pauseCreation" -> { engine.pause(); result.success(true) }
                "resumeCreation" -> { engine.resume(); result.success(true) }
                "stopCreation" -> { cancelRequested.set(true); engine.cancel(); result.success(true) }
                "getRunState" -> {
                    if (!hasPermission()) { result.error("permission", "Contacts permission is required", null); return@setMethodCallHandler }
                    runJob(result) { engine.readRunState() }
                }
                "clearRunState" -> { engine.clearRunState(); result.success(true) }
                "benchmark" -> {
                    if (!hasPermission()) { result.error("permission", "Contacts permission is required", null); return@setMethodCallHandler }
                    val phone = call.argument<String>("startPhone") ?: ""
                    val name = call.argument<String>("baseName") ?: ""
                    val allowDup = call.argument<Boolean>("allowDuplicates") ?: false
                    val writers = call.argument<Int>("writers") ?: CreateEngine.AUTO_WRITERS
                    val batchSize = (call.argument<Int>("batchSize") ?: CreateEngine.DEFAULT_BATCH_SIZE)
                        .coerceIn(CreateEngine.MIN_BATCH_SIZE, CreateEngine.MAX_BATCH_SIZE)
                    val sizes = (call.argument<List<*>>("sizes") ?: emptyList<Any>())
                        .mapNotNull { (it as? Number)?.toInt() }
                        .filter { it in 1..maxContactsPerRequest }
                        .take(10)
                    val writerCounts = (call.argument<List<*>>("writerCounts") ?: emptyList<Any>())
                        .mapNotNull { (it as? Number)?.toInt() }
                        .filter { it in 0..CreateEngine.MAX_WRITERS }
                        .take(8)
                    val batchSizes = (call.argument<List<*>>("batchSizes") ?: emptyList<Any>())
                        .mapNotNull { (it as? Number)?.toInt() }
                        .filter { it in CreateEngine.MIN_BATCH_SIZE..CreateEngine.MAX_BATCH_SIZE }
                        .take(8)
                    if (!phone.matches(Regex("\\d{7,15}")) || name.length > 60 || sizes.isEmpty()) {
                        result.error("invalid_args", "Invalid benchmark arguments", null); return@setMethodCallHandler
                    }
                    val first = phone.toLongOrNull()
                    val max = "9".repeat(phone.length).toLongOrNull()
                    val biggest = sizes.maxOrNull() ?: 0
                    if (first == null || max == null || first + biggest - 1 > max) {
                        result.error("invalid_args", "Generated phone number exceeds input length", null); return@setMethodCallHandler
                    }
                    runJob(result) { engine.benchmark(sizes, phone, name, allowDup, writers, batchSize, writerCounts, batchSizes) }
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
                        val ids = idsForRange(phone, count)
                        if (del) deleteJob(ids, false) else mapOf("count" to ids.size)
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
    /** Comparable key of a phone number: last 10 digits (so 0930... equals +98930...). */
    private fun numberKey(raw: String): String {
        val d = raw.filter { it.isDigit() }
        return if (d.length > 10) d.takeLast(10) else d
    }

    private fun existingKeys(): HashSet<String> {
        val keys = HashSet<String>()
        contentResolver.query(ContactsContract.CommonDataKinds.Phone.CONTENT_URI, arrayOf(ContactsContract.CommonDataKinds.Phone.NUMBER), null, null, null)?.use { c ->
            val col = c.getColumnIndexOrThrow(ContactsContract.CommonDataKinds.Phone.NUMBER)
            while (c.moveToNext()) {
                val k = numberKey(c.getString(col) ?: "")
                if (k.isNotEmpty()) keys.add(k)
            }
        }
        return keys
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

    private fun idsForRange(startPhone: String, count: Int): List<Long> {
        val first = startPhone.toLong()
        val targets = HashSet<String>()
        for (i in 0 until count) targets.add(numberKey((first + i).toString().padStart(startPhone.length, '0')))
        val ids = LinkedHashSet<Long>()
        contentResolver.query(
            ContactsContract.CommonDataKinds.Phone.CONTENT_URI,
            arrayOf(ContactsContract.CommonDataKinds.Phone.RAW_CONTACT_ID, ContactsContract.CommonDataKinds.Phone.NUMBER), null, null, null
        )?.use { c ->
            while (c.moveToNext()) if (targets.contains(numberKey(c.getString(1) ?: ""))) ids.add(c.getLong(0))
        }
        return ids.toList()
    }

    private fun progress(event: String, data: Map<String, Any?>) {
        runOnUiThread { methodChannel?.invokeMethod(event, data) }
    }

    // ------------------------------------------------------------------ preview / list
    private fun previewCreate(startPhone: String, count: Int): Map<String, Any?> {
        val first = startPhone.toLongOrNull() ?: throw IllegalArgumentException("Phone number is out of range")
        val max = "9".repeat(startPhone.length).toLong()
        if (first + count - 1 > max) throw IllegalArgumentException("Generated phone number exceeds input length")
        val seen = existingKeys()
        var dup = 0
        val samples = ArrayList<String>()
        for (i in 0 until count) {
            val phone = (first + i).toString().padStart(startPhone.length, '0')
            if (seen.contains(numberKey(phone))) {
                dup++
                if (samples.size < 5) samples.add(phone)
            }
        }
        return mapOf("requested" to count, "duplicates" to dup, "samples" to samples)
    }

    private fun listCreated(): Map<String, Any?> {
        val ids = collectCreatedIds()
        val rows = ArrayList<Pair<String, String>>()
        if (ids.isNotEmpty()) {
            contentResolver.query(
                ContactsContract.CommonDataKinds.Phone.CONTENT_URI,
                arrayOf(ContactsContract.CommonDataKinds.Phone.RAW_CONTACT_ID, ContactsContract.CommonDataKinds.Phone.NUMBER, ContactsContract.CommonDataKinds.Phone.DISPLAY_NAME),
                null, null, null
            )?.use { c ->
                while (c.moveToNext()) {
                    if (ids.contains(c.getLong(0))) rows.add(Pair(c.getString(1) ?: "", c.getString(2) ?: ""))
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
     * Deletes the given raw contacts, trying progressively more compatible methods and verifying after each group:
     *  1 sync-adapter style selection delete (hard delete)   2 normal selection delete
     *  3 per-id URI delete (sync flag)                         4 per-id URI delete (normal)
     *  5 delete the aggregated Contact that owns the raw contact
     */
    private fun deleteJob(ids: List<Long>, clearRecorded: Boolean): Map<String, Any?> {
        val started = System.nanoTime()
        val total = ids.size
        val raw = ContactsContract.RawContacts.CONTENT_URI
        val rawSync = raw.buildUpon().appendQueryParameter(ContactsContract.CALLER_IS_SYNCADAPTER, "true").build()
        val contactsUri = ContactsContract.Contacts.CONTENT_URI
        var pending: List<Long> = ids
        var error: String? = null
        val used = ArrayList<String>()

        fun runBatch(ops: ArrayList<ContentProviderOperation>): Boolean = try {
            contentResolver.applyBatch(ContactsContract.AUTHORITY, ops); true
        } catch (e: Exception) { error = e.message ?: e.javaClass.simpleName; false }

        fun selectionOps(uri: Uri, col: String, group: List<List<Long>>): ArrayList<ContentProviderOperation> {
            val ops = ArrayList<ContentProviderOperation>()
            for (c in group) ops.add(ContentProviderOperation.newDelete(uri).withSelection("$col IN (${c.joinToString(",")})", null).build())
            return ops
        }

        fun perIdOps(uri: Uri, group: List<Long>): ArrayList<ContentProviderOperation> {
            val ops = ArrayList<ContentProviderOperation>()
            for (id in group) ops.add(ContentProviderOperation.newDelete(ContentUris.withAppendedId(uri, id)).build())
            return ops
        }

        fun contactIdsOf(rawIds: List<Long>): List<Long> {
            val out = LinkedHashSet<Long>()
            rawIds.chunked(500).forEach { chunk ->
                contentResolver.query(raw, arrayOf(ContactsContract.RawContacts.CONTACT_ID), "${ContactsContract.RawContacts._ID} IN (${chunk.joinToString(",")})", null, null)
                    ?.use { c -> while (c.moveToNext()) { val v = c.getLong(0); if (v > 0) out.add(v) } }
            }
            return out.toList()
        }

        fun report(done: Int) {
            val elapsed = (System.nanoTime() - started) / 1_000_000.0
            progress("deleteProgress", mapOf("done" to done, "total" to total, "rate" to if (elapsed > 0) done * 1000.0 / elapsed else 0.0))
        }

        val stages = listOf("selection+sync", "selection", "per-id+sync", "per-id", "contact")
        for (stage in stages) {
            if (pending.isEmpty() || cancelRequested.get()) break
            val before = pending.size
            val goneBefore = total - pending.size
            var goneInStage = 0
            val groupsOfIds = pending.chunked(deleteIdsPerStatement * deleteStatementsPerBatch)
            for (batch in groupsOfIds) {
                if (cancelRequested.get()) break
                when (stage) {
                    "selection+sync" -> runBatch(selectionOps(rawSync, ContactsContract.RawContacts._ID, batch.chunked(deleteIdsPerStatement)))
                    "selection" -> runBatch(selectionOps(raw, ContactsContract.RawContacts._ID, batch.chunked(deleteIdsPerStatement)))
                    "per-id+sync" -> batch.chunked(deleteIdsPerStatement).forEach { runBatch(perIdOps(rawSync, it)) }
                    "per-id" -> batch.chunked(deleteIdsPerStatement).forEach { runBatch(perIdOps(raw, it)) }
                    else -> {
                        val cids = contactIdsOf(batch)
                        if (cids.isNotEmpty()) runBatch(selectionOps(contactsUri, ContactsContract.Contacts._ID, cids.chunked(deleteIdsPerStatement)))
                    }
                }
                goneInStage += batch.size - aliveRawIds(batch).size
                report(goneBefore + goneInStage)
            }
            pending = aliveRawIds(pending)
            val removed = before - pending.size
            if (removed > 0) { used.add("$stage:$removed"); error = null }
            report(total - pending.size)
        }

        val stillAlive = if (ids.isEmpty()) emptyList() else aliveRawIds(ids)
        val deleted = total - stillAlive.size
        val rec = readIds()
        if (rec.isNotEmpty()) writeIds(if (clearRecorded) rec.filter { stillAlive.contains(it) } else rec.filter { stillAlive.contains(it) || !ids.contains(it) })
        val elapsedMs = (System.nanoTime() - started) / 1_000_000.0
        return mapOf(
            "requested" to total, "deleted" to deleted, "remaining" to stillAlive.size, "elapsedMs" to elapsedMs.toLong(),
            "rate" to if (elapsedMs > 0) deleted * 1000.0 / elapsedMs else 0.0, "stopped" to cancelRequested.get(),
            "error" to (if (stillAlive.isNotEmpty() && deleted == 0) "blocked: ${error ?: "provider refused"}" else null),
            "method" to used.joinToString(", ")
        )
    }

    override fun onDestroy() {
        cancelRequested.set(true)
        engine.cancel()
        executor.shutdown()
        super.onDestroy()
    }
}
