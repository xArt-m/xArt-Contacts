package com.xart.contacts

import android.Manifest
import android.app.Activity
import android.content.ContentProviderOperation
import android.content.ContentUris
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Process
import android.provider.ContactsContract
import android.provider.Settings
import android.view.WindowManager
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.File
import java.util.UUID
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Offline contact tool. Speed notes:
 *  - inserts: configurable groups (default 200) per applyBatch, aggregation disabled (no per-contact matching),
 *    one lightweight marker (RawContacts.SOURCE_ID) instead of an extra Note row, raw ids recorded from results
 *  - deletes: by exact raw ids, many ids per statement, several statements per applyBatch (= one transaction)
 */
class MainActivity : FlutterActivity() {
    private data class ContactInput(val index: Int, val phone: String, val name: String, val key: String)
    private val channelName = "com.xart.contacts/native"
    private val executor = Executors.newSingleThreadExecutor()
    private var methodChannel: MethodChannel? = null
    private var permissionResult: MethodChannel.Result? = null
    private var pendingFileResult: MethodChannel.Result? = null
    private val permissionCode = 7401
    private val importFileRequest = 7402
    private val cancelRequested = AtomicBoolean(false)
    private val pauseRequested = AtomicBoolean(false)
    private val maxContactsPerRequest = 10000
    private val maxRangeDelete = 100000
    private val contactsPerBatch = 400
    private val deleteIdsPerStatement = 400
    private val deleteStatementsPerBatch = 6
    private val markerPrefix = "xArtContacts:"
    private val idsFile by lazy { File(filesDir, "created_raw_ids.txt") }
    // Keep normalized numbers even after deletion so duplicate previews can recognize prior creations.
    private val phoneHistoryFile by lazy { File(filesDir, "created_phone_keys.txt") }
    private val creationHistoryDb by lazy { CreationHistoryDb(this) }
    private var legacyHistoryChecked = false
    private data class CreatedPhoneRow(val dataId: Long, val rawId: Long, val number: String, val name: String)
    // Page requests reuse one sorted snapshot; invalidate it after writes/deletes or a fresh first-page request.
    private var createdRowsCache: List<CreatedPhoneRow>? = null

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
                    val historicalRanges = call.argument<List<Map<String, Any?>>>("historicalRanges") ?: emptyList()
                    if (!phone.matches(Regex("\\d{7,15}")) || name.length > 60 || count !in 1..maxContactsPerRequest) {
                        result.error("invalid_args", "Invalid contact generation arguments", null); return@setMethodCallHandler
                    }
                    val batchSize = call.argument<Int>("batchSize") ?: contactsPerBatch
                    if (batchSize !in 1..500) { result.error("invalid_args", "Batch size must be between 1 and 500", null); return@setMethodCallHandler }
                    runJob(result) { createJob(phone, name, count, batchId, allowDup, historicalRanges, batchSize) }
                }
                "createContactList" -> {
                    if (!hasPermission()) { result.error("permission", "Contacts permission is required", null); return@setMethodCallHandler }
                    val operationStarted = System.nanoTime()
                    val rawItems = call.argument<List<Map<String, Any?>>>("contacts") ?: emptyList()
                    if (rawItems.isEmpty() || rawItems.size > maxContactsPerRequest) { result.error("invalid_args", "Contact list must contain 1..$maxContactsPerRequest items", null); return@setMethodCallHandler }
                    val allowDup = call.argument<Boolean>("allowDuplicates") ?: false
                    val ranges = call.argument<List<Map<String, Any?>>>("historicalRanges") ?: emptyList()
                    val batchId = call.argument<String>("batchId") ?: UUID.randomUUID().toString()
                    val batchSize = call.argument<Int>("batchSize") ?: contactsPerBatch
                    if (batchSize !in 1..500) { result.error("invalid_args", "Batch size must be between 1 and 500", null); return@setMethodCallHandler }
                    runJob(result) {
                        val inputs = ArrayList<ContactInput>(rawItems.size)
                        for ((index, item) in rawItems.withIndex()) {
                            val phone = item["phone"] as? String ?: ""
                            val name = item["name"] as? String ?: ""
                            if (!phone.matches(Regex("\\d{7,15}")) || name.length > 60) throw IllegalArgumentException("Invalid imported contact at row ${index + 1}")
                            inputs.add(ContactInput(index, phone, name.ifBlank { "Imported contact ${index + 1}" }, numberKey(phone)))
                        }
                        createInputsJob(inputs, batchId, allowDup, ranges, batchSize, operationStarted)
                    }
                }
                "previewCreateList" -> {
                    if (!hasPermission()) { result.error("permission", "Contacts permission is required", null); return@setMethodCallHandler }
                    val rawItems = call.argument<List<Map<String, Any?>>>("contacts") ?: emptyList()
                    if (rawItems.isEmpty() || rawItems.size > maxContactsPerRequest) { result.error("invalid_args", "Contact list must contain 1..$maxContactsPerRequest items", null); return@setMethodCallHandler }
                    val ranges = call.argument<List<Map<String, Any?>>>("historicalRanges") ?: emptyList()
                    runJob(result) {
                        val inputs = ArrayList<ContactInput>(rawItems.size)
                        for ((index, item) in rawItems.withIndex()) {
                            val phone = item["phone"] as? String ?: ""
                            val name = item["name"] as? String ?: ""
                            if (!phone.matches(Regex("\\d{7,15}")) || name.length > 60) throw IllegalArgumentException("Invalid imported contact at row ${index + 1}")
                            inputs.add(ContactInput(index, phone, name, numberKey(phone)))
                        }
                        previewContacts(inputs, ranges)
                    }
                }
                "pickContactFile" -> {
                    if (pendingFileResult != null) { result.error("file_picker_busy", "A file request is already active", null); return@setMethodCallHandler }
                    pendingFileResult = result
                    val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                        addCategory(Intent.CATEGORY_OPENABLE)
                        type = "*/*"
                        putExtra(Intent.EXTRA_MIME_TYPES, arrayOf("text/plain", "text/csv", "text/vcard", "text/x-vcard", "application/octet-stream"))
                    }
                    try { startActivityForResult(intent, importFileRequest) }
                    catch (e: Exception) { pendingFileResult = null; result.error("file_picker_failed", e.message, null) }
                }
                "pauseCreation" -> { pauseRequested.set(true); result.success(true) }
                "resumeCreation" -> { pauseRequested.set(false); result.success(true) }
                "stopCreation" -> { cancelRequested.set(true); pauseRequested.set(false); result.success(true) }
                "previewCreate" -> {
                    if (!hasPermission()) { result.error("permission", "Contacts permission is required", null); return@setMethodCallHandler }
                    val phone = call.argument<String>("startPhone") ?: ""
                    val count = call.argument<Int>("count") ?: 0
                    val historicalRanges = call.argument<List<Map<String, Any?>>>("historicalRanges") ?: emptyList()
                    if (!phone.matches(Regex("\\d{7,15}")) || count !in 1..maxContactsPerRequest) { result.error("invalid_args", "Invalid range", null); return@setMethodCallHandler }
                    runJob(result) { previewCreate(phone, count, historicalRanges) }
                }
                "listCreated" -> {
                    if (!hasPermission()) { result.error("permission", "Contacts permission is required", null); return@setMethodCallHandler }
                    val offset = call.argument<Int>("offset") ?: 0
                    val limit = call.argument<Int>("limit") ?: 1000
                    if (offset < 0 || limit !in 1..5000) { result.error("invalid_args", "Invalid list page", null); return@setMethodCallHandler }
                    runJob(result) { listCreated(offset, limit) }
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
                "listPhoneHistory" -> {
                    val offset = call.argument<Int>("offset") ?: 0
                    val limit = call.argument<Int>("limit") ?: 500
                    val filter = call.argument<String>("filter") ?: "all"
                    if (offset < 0 || limit !in 1..5000 || filter !in setOf("all", "active", "deleted", "historical")) {
                        result.error("invalid_args", "Invalid phone history page", null); return@setMethodCallHandler
                    }
                    runJob(result) {
                        ensureLegacyHistoryImported()
                        mapOf("total" to creationHistoryDb.historyCount(filter), "items" to creationHistoryDb.listHistory(filter, offset, limit))
                    }
                }
                "deleteCreated" -> {
                    if (!hasPermission()) { result.error("permission", "Contacts permission is required", null); return@setMethodCallHandler }
                    runJob(result) { deleteJob(collectCreatedIds().toList(), true) }
                }
                "deleteSelectedPhoneRows" -> {
                    if (!hasPermission()) { result.error("permission", "Contacts permission is required", null); return@setMethodCallHandler }
                    val ids = (call.argument<List<Number>>("dataIds") ?: emptyList()).map { it.toLong() }.distinct()
                    if (ids.isEmpty() || ids.size > maxContactsPerRequest || ids.any { it <= 0 }) { result.error("invalid_args", "Invalid selected phone row ids", null); return@setMethodCallHandler }
                    runJob(result) { deleteSelectedPhoneRows(ids) }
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
                        val rows = phoneRowsForRange(phone, count)
                        if (del) deletePhoneRows(rows) else mapOf("count" to rows.size)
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

    @Deprecated("Deprecated in Android, retained for the FlutterActivity result bridge")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != importFileRequest) return
        val callback = pendingFileResult
        pendingFileResult = null
        if (resultCode != Activity.RESULT_OK || data?.data == null) {
            callback?.success(null)
            return
        }
        val fileUri = data.data!!
        val displayName = contentResolver.query(fileUri, arrayOf(android.provider.OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c ->
            if (c.moveToFirst()) c.getString(0) else null
        } ?: "contacts.txt"
        executor.execute {
            try {
                val input = contentResolver.openInputStream(fileUri) ?: throw IllegalStateException("Could not open selected file")
                val out = ByteArrayOutputStream()
                input.use { stream ->
                    val buffer = ByteArray(8192)
                    var totalBytes = 0
                    while (true) {
                        val size = stream.read(buffer)
                        if (size < 0) break
                        totalBytes += size
                        if (totalBytes > 10 * 1024 * 1024) throw IllegalArgumentException("Import file exceeds 10 MB")
                        out.write(buffer, 0, size)
                    }
                }
                val content = out.toString(Charsets.UTF_8.name()).removePrefix("\uFEFF")
                runOnUiThread { callback?.success(mapOf("name" to displayName, "content" to content)) }
            } catch (e: Exception) {
                runOnUiThread { callback?.error("file_read_failed", e.message ?: "Could not read selected file", null) }
            }
        }
    }

    // ------------------------------------------------------------------ helpers
    private fun numberKey(raw: String): String = PhoneNumberKey.normalize(raw)

    /** Approximate managed-heap use; samples omit native/provider allocations. */
    private fun usedHeapBytes(): Long {
        val runtime = Runtime.getRuntime()
        return runtime.totalMemory() - runtime.freeMemory()
    }

    private fun existingKeys(): HashSet<String> {
        val keys = HashSet<String>()
        val cursor = contentResolver.query(ContactsContract.CommonDataKinds.Phone.CONTENT_URI, arrayOf(ContactsContract.CommonDataKinds.Phone.NUMBER), null, null, null)
            ?: throw IllegalStateException("Contacts provider could not read phone numbers")
        cursor.use { c ->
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

    private fun readPhoneHistory(): HashSet<String> = try {
        if (phoneHistoryFile.exists()) phoneHistoryFile.readLines().map { numberKey(it.trim()) }.filter { it.isNotEmpty() }.toHashSet() else hashSetOf()
    } catch (_: Exception) { hashSetOf() }

    private fun ensureLegacyHistoryImported() {
        if (legacyHistoryChecked) return
        if (!creationHistoryDb.isLegacyHistoryImported()) {
            creationHistoryDb.importLegacyHistoryOnce(readPhoneHistory())
        }
        legacyHistoryChecked = true
    }

    private fun writeIds(ids: Collection<Long>) {
        try {
            if (ids.isEmpty()) { idsFile.delete(); return }
            idsFile.writeText(ids.joinToString("\n", postfix = "\n"))
        } catch (_: Exception) { }
    }

    private fun aliveRawIds(ids: Collection<Long>): List<Long> {
        val out = ArrayList<Long>()
        ids.toList().chunked(500).forEach { chunk ->
            val cursor = contentResolver.query(
                ContactsContract.RawContacts.CONTENT_URI, arrayOf(ContactsContract.RawContacts._ID),
                "${ContactsContract.RawContacts._ID} IN (${chunk.joinToString(",")}) AND ${ContactsContract.RawContacts.DELETED}=0", null, null
            ) ?: throw IllegalStateException("Contacts provider could not verify raw contact state")
            cursor.use { c -> while (c.moveToNext()) out.add(c.getLong(0)) }
        }
        return out
    }

    /** Find app-owned rows without scanning the whole provider; bare stale IDs are never deletion authority. */
    private fun collectCreatedIds(): LinkedHashSet<Long> {
        val out = LinkedHashSet<Long>()
        val activeHistory = creationHistoryDb.activeRawContacts()
        val recorded = readIds().distinct()
        var markerQueriesSucceeded = 0
        for (chunk in recorded.chunked(500)) {
            val placeholders = chunk.joinToString(",") { "?" }
            try {
                val sourceCursor = contentResolver.query(
                    ContactsContract.RawContacts.CONTENT_URI,
                    arrayOf(ContactsContract.RawContacts._ID),
                    "${ContactsContract.RawContacts._ID} IN ($placeholders) AND ${ContactsContract.RawContacts.SOURCE_ID} LIKE ? AND ${ContactsContract.RawContacts.DELETED}=0",
                    chunk.map { it.toString() }.toTypedArray() + arrayOf("$markerPrefix%"), null
                )
                if (sourceCursor != null) {
                    sourceCursor.use { c -> while (c.moveToNext()) out.add(c.getLong(0)) }
                    markerQueriesSucceeded++
                }
            } catch (_: Exception) {
                // Fall through to the legacy Note marker query and private history ledger.
            }
            try {
                val noteCursor = contentResolver.query(
                    ContactsContract.Data.CONTENT_URI,
                    arrayOf(ContactsContract.Data.RAW_CONTACT_ID),
                    "${ContactsContract.Data.RAW_CONTACT_ID} IN ($placeholders) AND ${ContactsContract.Data.MIMETYPE}=? AND ${ContactsContract.CommonDataKinds.Note.NOTE} LIKE ?",
                    chunk.map { it.toString() }.toTypedArray() + arrayOf(ContactsContract.CommonDataKinds.Note.CONTENT_ITEM_TYPE, "$markerPrefix%"), null
                )
                if (noteCursor != null) {
                    noteCursor.use { c -> while (c.moveToNext()) out.add(c.getLong(0)) }
                    markerQueriesSucceeded++
                }
            } catch (_: Exception) {
                // A provider with no legacy Note support can still be verified through SQLite.
            }
        }

        if (activeHistory.isNotEmpty()) {
            activeHistory.keys.toList().chunked(500).forEach { chunk ->
                val cursor = contentResolver.query(
                    ContactsContract.CommonDataKinds.Phone.CONTENT_URI,
                    arrayOf(ContactsContract.CommonDataKinds.Phone.RAW_CONTACT_ID, ContactsContract.CommonDataKinds.Phone.NUMBER),
                    "${ContactsContract.CommonDataKinds.Phone.RAW_CONTACT_ID} IN (${chunk.joinToString(",")})", null, null
                ) ?: throw IllegalStateException("Contacts provider could not verify app-owned phone records")
                cursor.use { c ->
                    while (c.moveToNext()) {
                        val rawId = c.getLong(0)
                        if (activeHistory[rawId] == numberKey(c.getString(1) ?: "")) out.add(rawId)
                    }
                }
            }
        }
        if (out.isEmpty() && markerQueriesSucceeded == 0 && activeHistory.isEmpty() && recorded.isNotEmpty()) {
            throw IllegalStateException("Contacts provider could not verify ownership of recorded contact ids")
        }
        return LinkedHashSet(aliveRawIds(out))
    }

    private fun deleteSelectedPhoneRows(dataIds: List<Long>): Map<String, Any?> {
        val rows = ArrayList<Triple<Long, Long, String>>()
        dataIds.chunked(500).forEach { chunk ->
            val cursor = contentResolver.query(
                ContactsContract.Data.CONTENT_URI,
                arrayOf(ContactsContract.Data._ID, ContactsContract.Data.RAW_CONTACT_ID, ContactsContract.CommonDataKinds.Phone.NUMBER),
                "${ContactsContract.Data._ID} IN (${chunk.joinToString(",")}) AND ${ContactsContract.Data.MIMETYPE}=?",
                arrayOf(ContactsContract.CommonDataKinds.Phone.CONTENT_ITEM_TYPE), null
            ) ?: throw IllegalStateException("Contacts provider could not verify selected phone rows")
            cursor.use { c -> while (c.moveToNext()) rows.add(Triple(c.getLong(0), c.getLong(1), numberKey(c.getString(2) ?: ""))) }
        }
        val found = rows.map { it.first }.toSet()
        if (found != dataIds.toSet()) throw IllegalArgumentException("One or more selected phone rows no longer exist; refresh and retry")
        return deletePhoneRows(rows)
    }

    /** Match phone data rows, not whole raw contacts: a multi-number contact must keep its other numbers. */
    private fun phoneRowsForRange(startPhone: String, count: Int): List<Triple<Long, Long, String>> {
        val first = startPhone.toLongOrNull() ?: throw IllegalArgumentException("Phone number is out of range")
        val max = "9".repeat(startPhone.length).toLong()
        if (first + count - 1 > max) throw IllegalArgumentException("Generated phone number exceeds input length")
        val targets = HashSet<String>()
        for (i in 0 until count) targets.add(numberKey((first + i).toString().padStart(startPhone.length, '0')))
        val rows = ArrayList<Triple<Long, Long, String>>()
        val cursor = contentResolver.query(
            ContactsContract.CommonDataKinds.Phone.CONTENT_URI,
            arrayOf(ContactsContract.CommonDataKinds.Phone._ID, ContactsContract.CommonDataKinds.Phone.RAW_CONTACT_ID, ContactsContract.CommonDataKinds.Phone.NUMBER), null, null, null
        ) ?: throw IllegalStateException("Contacts provider could not scan phone numbers for the requested range")
        cursor.use { c ->
            while (c.moveToNext()) {
                val key = numberKey(c.getString(2) ?: "")
                if (targets.contains(key)) rows.add(Triple(c.getLong(0), c.getLong(1), key))
            }
        }
        return rows.distinctBy { it.first }
    }

    /** Remove selected phone Data rows, verify each result, and preserve sibling numbers. */
    private fun deletePhoneRows(rows: List<Triple<Long, Long, String>>): Map<String, Any?> {
        val started = System.nanoTime()
        val cpuStartedMs = Process.getElapsedCpuTime()
        val heapStartBytes = usedHeapBytes()
        var peakHeapBytes = heapStartBytes
        val requestedIds = rows.map { it.first }.distinct()
        val total = requestedIds.size
        if (total == 0) return mapOf("requested" to 0, "deleted" to 0, "failed" to 0, "unknown" to 0, "pending" to 0, "deletedDataIds" to emptyList<Long>(), "remaining" to 0, "stopped" to false, "error" to null, "method" to "no matches")
        var error: String? = null
        var currentRate = 0.0
        val rawByDataId = rows.associate { it.first to it.second }
        val numberByDataId = rows.associate { it.first to it.third }
        val uri = ContactsContract.Data.CONTENT_URI
        val verifiedDeleted = LinkedHashSet<Long>()
        val failedIds = LinkedHashSet<Long>()
        val unknownIds = LinkedHashSet<Long>()
        val pendingIds = LinkedHashSet<Long>()
        val deleteChunks = requestedIds.chunked(deleteIdsPerStatement)
        var failed = 0
        var unknown = 0
        var progressDeleted = 0

        fun emitOutcome(outcome: String, dataId: Long) {
            val done = progressDeleted
            val processed = done + failed + unknown
            val pending = (total - processed).coerceAtLeast(0)
            val elapsed = (System.nanoTime() - started) / 1_000_000.0
            progress("deleteProgress", mapOf(
                "outcome" to outcome, "dataId" to dataId, "phone" to numberByDataId[dataId],
                "itemError" to if (outcome == "failed" || outcome == "unknown") error else null,
                "done" to done, "failed" to failed, "unknown" to unknown,
                "processed" to processed, "total" to total, "pending" to pending, "remaining" to (total - done).coerceAtLeast(0),
                "elapsedMs" to elapsed.toLong(), "currentRate" to currentRate,
                "rate" to if (elapsed > 0) done * 1000.0 / elapsed else 0.0
            ))
        }

        for ((chunkIndex, chunk) in deleteChunks.withIndex()) {
            waitIfPaused()
            if (cancelRequested.get()) {
                deleteChunks.drop(chunkIndex).flatten().forEach { pendingIds.add(it) }
                break
            }
            val chunkStarted = System.nanoTime()
            try {
                contentResolver.delete(
                    uri,
                    "${ContactsContract.Data._ID} IN (${chunk.joinToString(",")}) AND ${ContactsContract.Data.MIMETYPE}=?",
                    arrayOf(ContactsContract.CommonDataKinds.Phone.CONTENT_ITEM_TYPE)
                )
            } catch (e: Exception) {
                error = e.message ?: e.javaClass.simpleName
            }

            val chunkAlive = LinkedHashSet<Long>()
            var verificationSucceeded = false
            try {
                val cursor = contentResolver.query(
                    uri,
                    arrayOf(ContactsContract.Data._ID),
                    "${ContactsContract.Data._ID} IN (${chunk.joinToString(",")}) AND ${ContactsContract.Data.MIMETYPE}=?",
                    arrayOf(ContactsContract.CommonDataKinds.Phone.CONTENT_ITEM_TYPE), null
                ) ?: throw IllegalStateException("Provider could not verify phone-row deletion")
                cursor.use { c -> while (c.moveToNext()) chunkAlive.add(c.getLong(0)) }
                verificationSucceeded = true
            } catch (e: Exception) {
                error = e.message ?: e.javaClass.simpleName
            }

            val deletedThisChunk = if (verificationSucceeded) chunk.filterNot { chunkAlive.contains(it) } else emptyList()
            verifiedDeleted.addAll(deletedThisChunk)
            if (verificationSucceeded) failedIds.addAll(chunkAlive) else unknownIds.addAll(chunk)
            peakHeapBytes = maxOf(peakHeapBytes, usedHeapBytes())
            val chunkElapsed = (System.nanoTime() - chunkStarted).coerceAtLeast(1L)
            currentRate = deletedThisChunk.size * 1_000_000_000.0 / chunkElapsed
            // Emit exactly one terminal result event for every item whose result was verified.
            for (id in chunk) {
                when {
                    verifiedDeleted.contains(id) -> { progressDeleted++; emitOutcome("deleted", id) }
                    failedIds.contains(id) -> { failed++; emitOutcome("failed", id) }
                    else -> { unknown++; emitOutcome("unknown", id) }
                }
            }
        }

        // Pending items are not failures; report their state without moving the processed counter.
        pendingIds.forEach { emitOutcome("pending", it) }
        if (verifiedDeleted.isNotEmpty()) {
            try {
                creationHistoryDb.markDeleted(verifiedDeleted.mapNotNull { rawByDataId[it] })
            } catch (e: Exception) {
                error = "Phone rows were deleted, but local history could not be updated: ${e.message ?: e.javaClass.simpleName}"
            }
        }

        // Delete an emptied raw contact only if it has no other phone rows. Any sibling number keeps it alive.
        val candidateRawIds = verifiedDeleted.mapNotNull { rawByDataId[it] }.toSet()
        val rawWithPhones = HashSet<Long>()
        candidateRawIds.toList().chunked(500).forEach { chunk ->
            try {
                val cursor = contentResolver.query(
                    ContactsContract.CommonDataKinds.Phone.CONTENT_URI,
                    arrayOf(ContactsContract.CommonDataKinds.Phone.RAW_CONTACT_ID),
                    "${ContactsContract.CommonDataKinds.Phone.RAW_CONTACT_ID} IN (${chunk.joinToString(",")})", null, null
                ) ?: throw IllegalStateException("Provider could not verify remaining phone rows")
                cursor.use { c -> while (c.moveToNext()) rawWithPhones.add(c.getLong(0)) }
            } catch (e: Exception) {
                rawWithPhones.addAll(chunk)
                error = e.message ?: e.javaClass.simpleName
            }
        }
        val emptyRawIds = candidateRawIds - rawWithPhones
        if (emptyRawIds.isNotEmpty()) {
            val cleanup = deleteJob(emptyRawIds.toList(), false, emitProgress = false)
            if (cleanup["error"] != null) error = cleanup["error"] as String
        }

        val heapEndBytes = usedHeapBytes()
        peakHeapBytes = maxOf(peakHeapBytes, heapEndBytes)
        val elapsedMs = (System.nanoTime() - started) / 1_000_000.0
        val deleted = verifiedDeleted.size
        val pending = pendingIds.size
        val remaining = failed + unknown + pending
        if (deleted > 0) createdRowsCache = null
        val problem = when {
            unknown > 0 -> "blocked: could not verify $unknown selected phone row(s)"
            failed > 0 -> "blocked: provider left $failed selected phone row(s)"
            else -> error
        }
        return mapOf(
            "requested" to total, "deleted" to deleted, "failed" to failed, "unknown" to unknown, "pending" to pending,
            "deletedDataIds" to verifiedDeleted.toList(), "remaining" to remaining, "elapsedMs" to elapsedMs.toLong(),
            "rate" to if (elapsedMs > 0) deleted * 1000.0 / elapsedMs else 0.0, "currentRate" to currentRate, "stopped" to cancelRequested.get(),
            "heapStartBytes" to heapStartBytes, "heapPeakBytes" to peakHeapBytes, "heapEndBytes" to heapEndBytes,
            "heapPeakDeltaBytes" to (peakHeapBytes - heapStartBytes).coerceAtLeast(0), "cpuMs" to (Process.getElapsedCpuTime() - cpuStartedMs).coerceAtLeast(0),
            "error" to problem, "method" to "verified phone-row deletion; sibling numbers preserved"
        )
    }

    private fun waitIfPaused() {
        while (pauseRequested.get() && !cancelRequested.get()) {
            try { Thread.sleep(100) } catch (_: InterruptedException) { Thread.currentThread().interrupt(); cancelRequested.set(true) }
        }
    }

    private fun progress(event: String, data: Map<String, Any?>) {
        runOnUiThread { methodChannel?.invokeMethod(event, data) }
    }

    private fun parseHistoricalRanges(ranges: List<Map<String, Any?>>): List<Pair<String, Int>> = ranges.mapNotNull { range ->
        val start = range["startPhone"] as? String ?: return@mapNotNull null
        val count = (range["count"] as? Number)?.toInt() ?: return@mapNotNull null
        if (!start.matches(Regex("\\d{7,15}")) || count !in 1..maxContactsPerRequest) null else start to count
    }

    // ------------------------------------------------------------------ create
    private fun createJob(startPhone: String, baseName: String, count: Int, batchId: String, allowDuplicates: Boolean, historicalRanges: List<Map<String, Any?>>, batchSize: Int): Map<String, Any?> {
        val operationStarted = System.nanoTime()
        val first = startPhone.toLongOrNull() ?: throw IllegalArgumentException("Phone number is out of range")
        val max = "9".repeat(startPhone.length).toLong()
        if (first + count - 1 > max) throw IllegalArgumentException("Generated phone number exceeds input length")
        val inputs = (0 until count).map { index ->
            val phone = (first + index).toString().padStart(startPhone.length, '0')
            val name = if (baseName.isBlank()) "xArt Contact ${index + 1}" else if (baseName.contains("{n}")) baseName.trim().replace("{n}", "${index + 1}") else if (index == 0) baseName.trim() else "${baseName.trim()} ${index + 1}"
            ContactInput(index, phone, name, numberKey(phone))
        }
        return createInputsJob(inputs, batchId, allowDuplicates, historicalRanges, batchSize, operationStarted)
    }

    private fun createInputsJob(inputs: List<ContactInput>, batchId: String, allowDuplicates: Boolean, historicalRanges: List<Map<String, Any?>>, batchSize: Int, operationStarted: Long = System.nanoTime()): Map<String, Any?> {
        val count = inputs.size
        val started = operationStarted
        val cpuStartedMs = Process.getElapsedCpuTime()
        val prepareStarted = operationStarted
        val heapStartBytes = usedHeapBytes()
        var peakHeapBytes = heapStartBytes
        var prepareNanos = 0L
        var providerNanos = 0L
        var operationBuildNanos = 0L
        var providerMarkerCheckNanos = 0L
        var historyNanos = 0L
        var progressEvents = 0
        var progressEnqueueNanos = 0L
        var legacyHistoryImportNanos = 0L
        var localHistoryLookupNanos = 0L
        var providerDuplicateScanNanos = 0L
        var currentRate = 0.0
        var batchCount = 0
        var maxBatchNanos = 0L
        val batchTimesNanos = ArrayList<Long>()
        var created = 0
        var skipped = 0
        var failed = 0
        var unknown = 0
        val unknownIndexes = HashSet<Int>()
        var duplicate = 0
        var processed = 0
        var error: String? = null
        val marker = "$markerPrefix$batchId"
        val legacyImportStarted = System.nanoTime()
        ensureLegacyHistoryImported()
        legacyHistoryImportNanos = System.nanoTime() - legacyImportStarted
        val requestedKeys = inputs.map { it.key }.toSet()
        val historyLookupStarted = System.nanoTime()
        val historicalKeys = HashSet(creationHistoryDb.matchingPhoneKeys(requestedKeys))
        historicalKeys.addAll(PhoneNumberKey.historicalKeysForCandidates(requestedKeys, parseHistoricalRanges(historicalRanges)))
        localHistoryLookupNanos = System.nanoTime() - historyLookupStarted
        val providerScanStarted = System.nanoTime()
        val seen = existingKeys().apply { addAll(historicalKeys) }
        providerDuplicateScanNanos = System.nanoTime() - providerScanStarted
        prepareNanos = System.nanoTime() - prepareStarted
        var useNote = false
        var markerChecked = false
        var sourceIdConfirmed = false
        var noteMarkerConfirmed = false

        fun persistCreatedRows(rows: List<Pair<String, Long>>) {
            if (rows.isEmpty()) return
            val historyStarted = System.nanoTime()
            try {
                creationHistoryDb.recordCreated(rows)
            } catch (e: Exception) {
                // Provider inserts are already committed; never retry because local bookkeeping failed.
                error = "Contacts were inserted, but local duplicate history could not be saved: ${e.message ?: e.javaClass.simpleName}"
            } finally {
                historyNanos += System.nanoTime() - historyStarted
            }
            createdRowsCache = null
            seen.addAll(rows.map { it.first })
        }

        /** Returns marker-confirmed raw ids and verifies the expected phone row for each one. */
        fun recoverMarked(items: List<ContactInput>, legacyNote: Boolean): Map<Int, Pair<Long, Boolean>>? {
            val markerByIndex = items.associate { it.index to "$marker:${it.index}" }
            val markers = markerByIndex.values.toList()
            val placeholders = markers.joinToString(",") { "?" }
            val found = LinkedHashMap<Int, Long>()
            try {
                val cursor = if (legacyNote) {
                    contentResolver.query(
                        ContactsContract.Data.CONTENT_URI,
                        arrayOf(ContactsContract.Data.RAW_CONTACT_ID, ContactsContract.CommonDataKinds.Note.NOTE),
                        "${ContactsContract.Data.MIMETYPE}=? AND ${ContactsContract.CommonDataKinds.Note.NOTE} IN ($placeholders)",
                        arrayOf(ContactsContract.CommonDataKinds.Note.CONTENT_ITEM_TYPE, *markers.toTypedArray()), null
                    )
                } else {
                    contentResolver.query(
                        ContactsContract.RawContacts.CONTENT_URI,
                        arrayOf(ContactsContract.RawContacts._ID, ContactsContract.RawContacts.SOURCE_ID),
                        "${ContactsContract.RawContacts.SOURCE_ID} IN ($placeholders) AND ${ContactsContract.RawContacts.DELETED}=0",
                        markers.toTypedArray(), null
                    )
                } ?: return null
                cursor.use { c ->
                    while (c.moveToNext()) {
                        val rawId: Long
                        val markerValue: String
                        if (legacyNote) {
                            rawId = c.getLong(0)
                            markerValue = c.getString(1) ?: continue
                        } else {
                            rawId = c.getLong(0)
                            markerValue = c.getString(1) ?: continue
                        }
                        val index = markerByIndex.entries.firstOrNull { it.value == markerValue }?.key ?: continue
                        found[index] = rawId
                    }
                }
                if (found.isEmpty()) return emptyMap()
                val ids = found.values.distinct()
                val idPlaceholders = ids.joinToString(",") { "?" }
                val phoneByRawId = HashMap<Long, HashSet<String>>()
                val phoneCursor = contentResolver.query(
                    ContactsContract.CommonDataKinds.Phone.CONTENT_URI,
                    arrayOf(ContactsContract.CommonDataKinds.Phone.RAW_CONTACT_ID, ContactsContract.CommonDataKinds.Phone.NUMBER),
                    "${ContactsContract.CommonDataKinds.Phone.RAW_CONTACT_ID} IN ($idPlaceholders)", ids.map { it.toString() }.toTypedArray(), null
                ) ?: return null
                phoneCursor.use { c ->
                    while (c.moveToNext()) phoneByRawId.getOrPut(c.getLong(0)) { hashSetOf() }.add(numberKey(c.getString(1) ?: ""))
                }
                return found.mapValues { (index, rawId) -> rawId to (phoneByRawId[rawId]?.contains(items.first { it.index == index }.key) == true) }
            } catch (_: Exception) {
                return null
            }
        }

        fun recordProviderBatch(durationNanos: Long) {
            batchCount++
            providerNanos += durationNanos
            batchTimesNanos.add(durationNanos)
            maxBatchNanos = maxOf(maxBatchNanos, durationNanos)
        }

        fun emitProgress(item: ContactInput, outcome: String, rawContactId: Long?) {
            val dispatchStarted = System.nanoTime()
            val elapsedMs = (System.nanoTime() - started) / 1_000_000.0
            val pending = (count - processed).coerceAtLeast(0)
            progress("creationProgress", mapOf(
                "itemIndex" to item.index, "phone" to item.phone, "outcome" to outcome, "rawContactId" to rawContactId,
                "itemError" to if (outcome == "failed" || outcome == "unknown") error else null,
                "total" to count, "created" to created, "failed" to failed, "unknown" to unknown, "skipped" to skipped,
                "duplicate" to duplicate, "processed" to processed, "pending" to pending,
                "remaining" to pending, "elapsedMs" to elapsedMs.toLong(),
                "currentRate" to currentRate,
                "rate" to if (elapsedMs > 0) created * 1000.0 / elapsedMs else 0.0
            ))
            progressEvents++
            progressEnqueueNanos += System.nanoTime() - dispatchStarted
        }

        // Batching is only a provider optimization. Each result is resolved against the actual
        // ContentProviderResult entries and produces its own progress event after commit.
        fun insertGroup(items: List<ContactInput>, outcomes: MutableMap<Int, Long?>) {
            if (items.isEmpty()) return
            val operationBuildStarted = System.nanoTime()
            val ops = ArrayList<ContentProviderOperation>(items.size * 4)
            val rawIndexes = ArrayList<Int>(items.size)
            val operationCounts = ArrayList<Int>(items.size)
            for (item in items) {
                val rawIndex = ops.size
                rawIndexes.add(rawIndex)
                ops.add(ContentProviderOperation.newInsert(ContactsContract.RawContacts.CONTENT_URI)
                    .withValue(ContactsContract.RawContacts.ACCOUNT_TYPE, null)
                    .withValue(ContactsContract.RawContacts.ACCOUNT_NAME, null)
                    .withValue(ContactsContract.RawContacts.AGGREGATION_MODE, ContactsContract.RawContacts.AGGREGATION_MODE_DISABLED)
                    .withValue(ContactsContract.RawContacts.SOURCE_ID, "$marker:${item.index}").build())
                ops.add(ContentProviderOperation.newInsert(ContactsContract.Data.CONTENT_URI)
                    .withValueBackReference(ContactsContract.Data.RAW_CONTACT_ID, rawIndex)
                    .withValue(ContactsContract.Data.MIMETYPE, ContactsContract.CommonDataKinds.StructuredName.CONTENT_ITEM_TYPE)
                    .withValue(ContactsContract.CommonDataKinds.StructuredName.DISPLAY_NAME, item.name).build())
                ops.add(ContentProviderOperation.newInsert(ContactsContract.Data.CONTENT_URI)
                    .withValueBackReference(ContactsContract.Data.RAW_CONTACT_ID, rawIndex)
                    .withValue(ContactsContract.Data.MIMETYPE, ContactsContract.CommonDataKinds.Phone.CONTENT_ITEM_TYPE)
                    .withValue(ContactsContract.CommonDataKinds.Phone.NUMBER, item.phone)
                    .withValue(ContactsContract.CommonDataKinds.Phone.TYPE, ContactsContract.CommonDataKinds.Phone.TYPE_MOBILE).build())
                var operationCount = 3
                if (useNote) {
                    ops.add(ContentProviderOperation.newInsert(ContactsContract.Data.CONTENT_URI)
                        .withValueBackReference(ContactsContract.Data.RAW_CONTACT_ID, rawIndex)
                        .withValue(ContactsContract.Data.MIMETYPE, ContactsContract.CommonDataKinds.Note.CONTENT_ITEM_TYPE)
                        .withValue(ContactsContract.CommonDataKinds.Note.NOTE, "$marker:${item.index}").build())
                    operationCount++
                }
                operationCounts.add(operationCount)
            }
            operationBuildNanos += System.nanoTime() - operationBuildStarted
            val providerStarted = System.nanoTime()
            val results = try {
                contentResolver.applyBatch(ContactsContract.AUTHORITY, ops)
            } catch (e: Exception) {
                recordProviderBatch(System.nanoTime() - providerStarted)
                // Before retrying a failed transaction, first prove which rows reached the provider.
                // If no previously validated marker path is available, do not risk duplicate inserts.
                val recovered = when {
                    sourceIdConfirmed -> recoverMarked(items, legacyNote = false)
                    noteMarkerConfirmed -> recoverMarked(items, legacyNote = true)
                    else -> null
                }
                if (recovered == null) {
                    items.forEach { outcomes[it.index] = null; unknownIndexes.add(it.index) }
                    error = "Provider transaction outcome is ambiguous; chunk was not retried to prevent duplicate contacts (${e.message ?: e.javaClass.simpleName})"
                    return
                }
                val recoveredRows = ArrayList<Pair<String, Long>>()
                for (item in items) {
                    val state = recovered[item.index]
                    if (state != null) {
                        val (rawId, hasExpectedPhone) = state
                        if (hasExpectedPhone) {
                            outcomes[item.index] = rawId
                            recoveredRows.add(item.key to rawId)
                        } else {
                            outcomes[item.index] = null
                            error = "Provider created an incomplete contact for ${item.phone}; it was not retried"
                        }
                    }
                }
                persistCreatedRows(recoveredRows)
                val notFound = items.filter { !recovered.containsKey(it.index) }
                if (notFound.isNotEmpty()) {
                    if (notFound.size > 1) {
                        val middle = notFound.size / 2
                        insertGroup(notFound.subList(0, middle), outcomes)
                        insertGroup(notFound.subList(middle, notFound.size), outcomes)
                    } else if (recovered.isNotEmpty()) {
                        // This item had no provider marker, so it is safe to isolate and retry once.
                        insertGroup(notFound, outcomes)
                    } else {
                        outcomes[notFound.single().index] = null
                        error = e.message ?: "Contact provider error"
                    }
                }
                return
            }
            recordProviderBatch(System.nanoTime() - providerStarted)

            val createdRows = ArrayList<Pair<String, Long>>()
            for (i in items.indices) {
                val item = items[i]
                val rawIndex = rawIndexes[i]
                val rawId = results.getOrNull(rawIndex)?.uri?.lastPathSegment?.toLongOrNull()
                val completeResult = rawId != null && (0 until operationCounts[i]).all { offset -> results.getOrNull(rawIndex + offset)?.uri != null }
                if (completeResult && rawId != null) {
                    outcomes[item.index] = rawId
                    createdRows.add(item.key to rawId)
                } else {
                    outcomes[item.index] = null
                    unknownIndexes.add(item.index)
                    error = "Provider returned an incomplete insert result for ${item.phone}"
                }
            }
            persistCreatedRows(createdRows)
            if (!markerChecked || (useNote && !noteMarkerConfirmed)) {
                val markerCheckStarted = System.nanoTime()
                markerChecked = true
                val itemMarkers = items.map { "$marker:${it.index}" }
                val placeholders = itemMarkers.joinToString(",") { "?" }
                try {
                    val markerCursor = contentResolver.query(
                        ContactsContract.RawContacts.CONTENT_URI,
                        arrayOf(ContactsContract.RawContacts._ID),
                        "${ContactsContract.RawContacts.SOURCE_ID} IN ($placeholders)", itemMarkers.toTypedArray(), null
                    )
                    if (markerCursor == null) {
                        useNote = true
                    } else {
                        markerCursor.use {
                            if (it.count == itemMarkers.size) sourceIdConfirmed = true else useNote = true
                        }
                    }
                } catch (_: Exception) {
                    useNote = true
                }
                if (useNote) {
                    try {
                        val noteCursor = contentResolver.query(
                            ContactsContract.Data.CONTENT_URI,
                            arrayOf(ContactsContract.Data._ID),
                            "${ContactsContract.Data.MIMETYPE}=? AND ${ContactsContract.CommonDataKinds.Note.NOTE} IN ($placeholders)",
                            arrayOf(ContactsContract.CommonDataKinds.Note.CONTENT_ITEM_TYPE, *itemMarkers.toTypedArray()), null
                        )
                        if (noteCursor != null) noteCursor.use { if (it.count == itemMarkers.size) noteMarkerConfirmed = true }
                    } catch (_: Exception) {
                        // If both marker paths fail, no failed transaction is retried blindly.
                    }
                }
                providerMarkerCheckNanos += System.nanoTime() - markerCheckStarted
            }
        }

        var start = 0
        while (start < count) {
            val batchStarted = System.nanoTime()
            if (cancelRequested.get()) break
            waitIfPaused()
            if (cancelRequested.get()) break
            val end = minOf(start + batchSize, count)
            val batch = ArrayList<ContactInput>(end - start)
            val duplicates = HashSet<Int>()
            for (index in start until end) {
                val item = inputs[index]
                if (seen.contains(item.key)) {
                    duplicates.add(index)
                    if (allowDuplicates) batch.add(item)
                } else {
                    batch.add(item)
                }
                // Detect repeated numbers inside an imported list as well as numbers already on-device.
                seen.add(item.key)
            }
            val outcomes = HashMap<Int, Long?>()
            insertGroup(batch, outcomes)
            val createdInRange = outcomes.values.count { it != null }
            val batchElapsedNanos = (System.nanoTime() - batchStarted).coerceAtLeast(1L)
            currentRate = createdInRange * 1_000_000_000.0 / batchElapsedNanos
            var lastOutcome = "pending"
            var lastRawContactId: Long? = null
            for (index in start until end) {
                val item = inputs[index]
                val isDuplicate = duplicates.contains(index)
                var outcome = "duplicate"
                var rawContactId: Long? = null
                if (isDuplicate) {
                    duplicate++
                    if (!allowDuplicates) skipped++
                }
                if (!isDuplicate || allowDuplicates) {
                    rawContactId = outcomes[index]
                    when {
                        outcomes.containsKey(index) && rawContactId != null -> { created++; outcome = "created" }
                        unknownIndexes.contains(index) -> { unknown++; outcome = "unknown" }
                        else -> { failed++; outcome = "failed" }
                    }
                }
                processed++
                lastOutcome = outcome
                lastRawContactId = rawContactId
            }
            // One UI update per committed provider batch is enough for responsive progress and
            // avoids sending thousands of platform-channel events for a 10,000-contact run.
            emitProgress(inputs[end - 1], lastOutcome, lastRawContactId)
            peakHeapBytes = maxOf(peakHeapBytes, usedHeapBytes())
            start = end
        }
        if (processed < count) emitProgress(inputs.last(), "pending", null)
        val heapEndBytes = usedHeapBytes()
        peakHeapBytes = maxOf(peakHeapBytes, heapEndBytes)
        val elapsedMs = (System.nanoTime() - started) / 1_000_000.0
        val providerMs = providerNanos / 1_000_000.0
        val historyMs = historyNanos / 1_000_000.0
        val prepareMs = prepareNanos / 1_000_000.0
        return mapOf(
            "requested" to count, "created" to created, "skipped" to skipped, "failed" to failed, "unknown" to unknown, "duplicate" to duplicate,
            "processed" to processed, "pending" to (count - processed).coerceAtLeast(0), "remaining" to (count - processed).coerceAtLeast(0),
            "elapsedMs" to elapsedMs.toLong(), "rate" to if (elapsedMs > 0) created * 1000.0 / elapsedMs else 0.0,
            "currentRate" to currentRate, "preparationMs" to prepareMs, "providerMs" to providerMs, "historyMs" to historyMs,
            "legacyHistoryImportMs" to legacyHistoryImportNanos / 1_000_000.0,
            "localDuplicateHistoryLookupMs" to localHistoryLookupNanos / 1_000_000.0,
            "contactsProviderDuplicateScanMs" to providerDuplicateScanNanos / 1_000_000.0,
            "operationBuildMs" to operationBuildNanos / 1_000_000.0,
            "providerMarkerCheckMs" to providerMarkerCheckNanos / 1_000_000.0,
            "progressEnqueueMs" to progressEnqueueNanos / 1_000_000.0,
            "preparationRate" to if (prepareMs > 0) count * 1000.0 / prepareMs else 0.0,
            "providerRate" to if (providerMs > 0) created * 1000.0 / providerMs else 0.0,
            "historyRate" to if (historyMs > 0) created * 1000.0 / historyMs else 0.0,
            "batches" to batchCount, "avgBatchMs" to if (batchTimesNanos.isNotEmpty()) batchTimesNanos.average() / 1_000_000.0 else 0.0,
            "maxBatchMs" to maxBatchNanos / 1_000_000.0,
            "progressEvents" to progressEvents, "heapStartBytes" to heapStartBytes, "heapPeakBytes" to peakHeapBytes,
            "heapEndBytes" to heapEndBytes, "heapPeakDeltaBytes" to (peakHeapBytes - heapStartBytes).coerceAtLeast(0),
            "cpuMs" to (Process.getElapsedCpuTime() - cpuStartedMs).coerceAtLeast(0),
            "environment" to mapOf(
                "manufacturer" to Build.MANUFACTURER,
                "model" to Build.MODEL,
                "device" to Build.DEVICE,
                "product" to Build.PRODUCT,
                "androidRelease" to Build.VERSION.RELEASE,
                "apiLevel" to Build.VERSION.SDK_INT
            ),
            "stopped" to cancelRequested.get(), "error" to error
        )
    }

    // ------------------------------------------------------------------ preview / list
    private fun previewCreate(startPhone: String, count: Int, historicalRanges: List<Map<String, Any?>>): Map<String, Any?> {
        val first = startPhone.toLongOrNull() ?: throw IllegalArgumentException("Phone number is out of range")
        val max = "9".repeat(startPhone.length).toLong()
        if (first + count - 1 > max) throw IllegalArgumentException("Generated phone number exceeds input length")
        val inputs = (0 until count).map { index ->
            val phone = (first + index).toString().padStart(startPhone.length, '0')
            ContactInput(index, phone, "", numberKey(phone))
        }
        return previewContacts(inputs, historicalRanges)
    }

    private fun previewContacts(inputs: List<ContactInput>, historicalRanges: List<Map<String, Any?>>): Map<String, Any?> {
        ensureLegacyHistoryImported()
        val inputKeys = inputs.map { it.key }.toSet()
        val providerKeys = existingKeys()
        val appHistoryKeys = HashSet(creationHistoryDb.matchingPhoneKeys(inputKeys)).apply {
            addAll(PhoneNumberKey.historicalKeysForCandidates(inputKeys, parseHistoricalRanges(historicalRanges)))
        }
        val deletedHistory = runCatching { creationHistoryDb.previouslyDeletedKeys(inputKeys) }.getOrDefault(emptySet())
        val seen = HashSet<String>().apply { addAll(providerKeys); addAll(appHistoryKeys) }
        val targetKeys = HashSet<String>()
        val samples = ArrayList<String>()
        var duplicates = 0
        var onDevice = 0
        var previouslyCreated = 0
        for (item in inputs) {
            val deviceMatch = providerKeys.contains(item.key)
            val historyMatch = appHistoryKeys.contains(item.key)
            if (deviceMatch) onDevice++
            if (historyMatch) previouslyCreated++
            if (seen.contains(item.key)) {
                duplicates++
                if (samples.size < 5) samples.add(item.phone)
            }
            targetKeys.add(item.key)
            seen.add(item.key)
        }
        return mapOf(
            "requested" to inputs.size, "duplicates" to duplicates,
            "alreadyOnDevice" to onDevice, "previouslyCreated" to previouslyCreated,
            "previouslyCreatedAndDeleted" to deletedHistory.intersect(targetKeys).size, "samples" to samples
        )
    }

    private fun listCreated(offset: Int, pageSize: Int): Map<String, Any?> {
        if (offset == 0) createdRowsCache = null
        var rows = createdRowsCache
        if (rows == null) {
            val ids = collectCreatedIds()
            val loaded = ArrayList<CreatedPhoneRow>()
            if (ids.isNotEmpty()) {
                val cursor = contentResolver.query(
                    ContactsContract.CommonDataKinds.Phone.CONTENT_URI,
                    arrayOf(ContactsContract.CommonDataKinds.Phone._ID, ContactsContract.CommonDataKinds.Phone.RAW_CONTACT_ID, ContactsContract.CommonDataKinds.Phone.NUMBER, ContactsContract.CommonDataKinds.Phone.DISPLAY_NAME),
                    null, null, null
                ) ?: throw IllegalStateException("Contacts provider could not list xArt phone numbers")
                cursor.use { c ->
                    while (c.moveToNext()) {
                        val rawId = c.getLong(1)
                        if (ids.contains(rawId)) loaded.add(CreatedPhoneRow(c.getLong(0), rawId, c.getString(2) ?: "", c.getString(3) ?: ""))
                    }
                }
            }
            loaded.sortBy { it.number }
            rows = loaded
            createdRowsCache = rows
        }
        val snapshot = rows ?: emptyList()
        val items = snapshot.drop(offset).take(pageSize).map { mapOf("id" to it.dataId, "rawId" to it.rawId, "n" to it.number, "d" to it.name) }
        return mapOf("total" to snapshot.size, "items" to items)
    }

    // ------------------------------------------------------------------ delete
    /**
     * Deletes exact target raw-contact IDs, verifying after every pass. Last-resort aggregate deletion is
     * permitted only when every live raw contact in that aggregate is explicitly in the target set.
     */
    private fun deleteJob(ids: List<Long>, clearRecorded: Boolean, emitProgress: Boolean = true): Map<String, Any?> {
        val started = System.nanoTime()
        val cpuStartedMs = Process.getElapsedCpuTime()
        val heapStartBytes = usedHeapBytes()
        var peakHeapBytes = heapStartBytes
        val targetIds = ids.distinct()
        val total = targetIds.size
        val raw = ContactsContract.RawContacts.CONTENT_URI
        val rawSync = raw.buildUpon().appendQueryParameter(ContactsContract.CALLER_IS_SYNCADAPTER, "true").build()
        val contactsUri = ContactsContract.Contacts.CONTENT_URI
        var pending: List<Long> = targetIds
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

        /** Only allow aggregate deletion when every raw contact in it is an explicit target. */
        fun safeContactIdsOf(rawIds: List<Long>): List<Long> {
            val candidates = contactIdsOf(rawIds)
            if (candidates.isEmpty()) return emptyList()
            val liveMembers = ArrayList<Pair<Long, Long>>()
            candidates.chunked(500).forEach { chunk ->
                contentResolver.query(raw, arrayOf(ContactsContract.RawContacts._ID, ContactsContract.RawContacts.CONTACT_ID), "${ContactsContract.RawContacts.CONTACT_ID} IN (${chunk.joinToString(",")}) AND ${ContactsContract.RawContacts.DELETED}=0", null, null)?.use { c ->
                    while (c.moveToNext()) liveMembers.add(Pair(c.getLong(0), c.getLong(1)))
                } ?: return emptyList()
            }
            return ContactSafety.safeAggregateIds(rawIds.toSet(), candidates, liveMembers)
        }

        var currentRate = 0.0
        var progressDeleted = 0
        var progressFailed = 0
        var progressUnknown = 0
        val reportedDeleted = HashSet<Long>()
        fun report(outcome: String, batchRate: Double, rawContactId: Long? = null) {
            when (outcome) {
                "deleted" -> progressDeleted++
                "failed" -> progressFailed++
                "unknown" -> progressUnknown++
            }
            val processed = progressDeleted + progressFailed + progressUnknown
            val elapsed = (System.nanoTime() - started) / 1_000_000.0
            if (emitProgress) progress("deleteProgress", mapOf(
                "outcome" to outcome, "rawContactId" to rawContactId,
                "itemError" to if (outcome == "failed" || outcome == "unknown") error else null,
                "done" to progressDeleted, "failed" to progressFailed, "unknown" to progressUnknown,
                "processed" to processed, "total" to total, "pending" to (total - processed).coerceAtLeast(0), "remaining" to (total - progressDeleted).coerceAtLeast(0),
                "elapsedMs" to elapsed.toLong(), "currentRate" to batchRate,
                "rate" to if (elapsed > 0) progressDeleted * 1000.0 / elapsed else 0.0
            ))
        }

        val stages = listOf("selection+sync", "selection", "per-id+sync", "per-id", "direct-selection", "direct-id", "contact", "direct-contact")
        for (stage in stages) {
            if (pending.isEmpty() || cancelRequested.get()) break
            val before = pending.size
            val survivors = ArrayList<Long>()
            val groupsOfIds = pending.chunked(deleteIdsPerStatement * deleteStatementsPerBatch)
            for ((batchIndex, batch) in groupsOfIds.withIndex()) {
                waitIfPaused()
                if (cancelRequested.get()) {
                    survivors.addAll(groupsOfIds.drop(batchIndex).flatten())
                    break
                }
                val batchStarted = System.nanoTime()
                when (stage) {
                    "selection+sync" -> runBatch(selectionOps(rawSync, ContactsContract.RawContacts._ID, batch.chunked(deleteIdsPerStatement)))
                    "selection" -> runBatch(selectionOps(raw, ContactsContract.RawContacts._ID, batch.chunked(deleteIdsPerStatement)))
                    "per-id+sync" -> batch.chunked(deleteIdsPerStatement).forEach { runBatch(perIdOps(rawSync, it)) }
                    "per-id" -> batch.chunked(deleteIdsPerStatement).forEach { runBatch(perIdOps(raw, it)) }
                    "direct-selection" -> batch.chunked(deleteIdsPerStatement).forEach { chunk ->
                        try {
                            val removed = contentResolver.delete(raw, "${ContactsContract.RawContacts._ID} IN (${chunk.joinToString(",")}) AND ${ContactsContract.RawContacts.DELETED}=0", null)
                            if (removed == 0) error = "provider refused raw-contact selection delete"
                        } catch (e: Exception) {
                            error = e.message ?: e.javaClass.simpleName
                        }
                    }
                    "direct-id" -> batch.forEach { id ->
                        try {
                            val removed = contentResolver.delete(ContentUris.withAppendedId(raw, id), null, null)
                            if (removed == 0) error = "provider refused raw-contact delete for id $id"
                        } catch (e: Exception) {
                            error = e.message ?: e.javaClass.simpleName
                        }
                    }
                    "contact" -> {
                        // Never delete an aggregate that also contains raw contacts outside this explicit target set.
                        val cids = safeContactIdsOf(batch)
                        if (cids.isNotEmpty()) runBatch(selectionOps(contactsUri, ContactsContract.Contacts._ID, cids.chunked(deleteIdsPerStatement)))
                    }
                    else -> {
                        // Direct URI fallback remains safe only for aggregates whose every raw row is targeted.
                        val cids = safeContactIdsOf(batch)
                        cids.forEach { id ->
                            try {
                                val removed = contentResolver.delete(ContentUris.withAppendedId(contactsUri, id), null, null)
                                if (removed == 0) error = "provider refused aggregate-contact delete for id $id"
                            } catch (e: Exception) {
                                error = e.message ?: e.javaClass.simpleName
                            }
                        }
                    }
                }
                val alive = aliveRawIds(batch)
                peakHeapBytes = maxOf(peakHeapBytes, usedHeapBytes())
                survivors.addAll(alive)
                val deletedInBatch = batch.filterNot { alive.contains(it) }
                val batchDuration = (System.nanoTime() - batchStarted).coerceAtLeast(1L)
                currentRate = deletedInBatch.size * 1_000_000_000.0 / batchDuration
                deletedInBatch.forEach { rawId -> if (reportedDeleted.add(rawId)) report("deleted", currentRate, rawId) }
            }
            // Per-raw-contact events have already been emitted from provider-verified survivors.
            pending = survivors
            val removed = before - pending.size
            if (removed > 0) { used.add("$stage:$removed"); error = null }
        }

        var finalVerificationError: String? = null
        val stillAlive = if (targetIds.isEmpty()) emptyList() else try {
            aliveRawIds(targetIds)
        } catch (e: Exception) {
            finalVerificationError = e.message ?: e.javaClass.simpleName
            targetIds.filterNot { reportedDeleted.contains(it) }
        }
        val deletedRawIds = targetIds.filterNot { stillAlive.contains(it) }
        deletedRawIds.forEach { rawId -> if (reportedDeleted.add(rawId)) report("deleted", currentRate, rawId) }
        val unknownCount = if (finalVerificationError != null) stillAlive.size else 0
        val pendingCount = if (finalVerificationError == null && cancelRequested.get()) stillAlive.size else 0
        val failedCount = stillAlive.size - pendingCount - unknownCount
        stillAlive.forEach { rawId ->
            val outcome = when {
                finalVerificationError != null -> "unknown"
                cancelRequested.get() -> "pending"
                else -> "failed"
            }
            report(outcome, currentRate, rawId)
        }
        val deleted = deletedRawIds.size
        var historyError: String? = null
        if (deletedRawIds.isNotEmpty()) {
            try { creationHistoryDb.markDeleted(deletedRawIds) }
            catch (e: Exception) { historyError = "Contacts were deleted, but local history could not be updated: ${e.message ?: e.javaClass.simpleName}" }
        }
        val rec = readIds()
        if (rec.isNotEmpty()) writeIds(if (clearRecorded) rec.filter { stillAlive.contains(it) } else rec.filter { stillAlive.contains(it) || !targetIds.contains(it) })
        if (deleted > 0) createdRowsCache = null
        val heapEndBytes = usedHeapBytes()
        peakHeapBytes = maxOf(peakHeapBytes, heapEndBytes)
        val elapsedMs = (System.nanoTime() - started) / 1_000_000.0
        val finalError = when {
            finalVerificationError != null -> "blocked: could not verify deletion results (${finalVerificationError})"
            stillAlive.isNotEmpty() && !cancelRequested.get() -> "blocked: ${error ?: "provider left ${stillAlive.size} target contact(s) undeleted"}"
            else -> historyError
        }
        return mapOf(
            "requested" to total, "deleted" to deleted, "failed" to failedCount, "unknown" to unknownCount, "pending" to pendingCount,
            "remaining" to stillAlive.size, "elapsedMs" to elapsedMs.toLong(),
            "rate" to if (elapsedMs > 0) deleted * 1000.0 / elapsedMs else 0.0, "currentRate" to currentRate, "stopped" to cancelRequested.get(),
            "heapStartBytes" to heapStartBytes, "heapPeakBytes" to peakHeapBytes, "heapEndBytes" to heapEndBytes,
            "heapPeakDeltaBytes" to (peakHeapBytes - heapStartBytes).coerceAtLeast(0),
            "cpuMs" to (Process.getElapsedCpuTime() - cpuStartedMs).coerceAtLeast(0),
            "error" to finalError, "method" to used.joinToString(", ")
        )
    }

    override fun onDestroy() {
        cancelRequested.set(true)
        pauseRequested.set(false)
        executor.shutdown()
        super.onDestroy()
    }
}
