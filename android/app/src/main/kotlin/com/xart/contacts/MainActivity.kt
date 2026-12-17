package com.xart.contacts

import android.Manifest
import android.content.ContentProviderOperation
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.provider.ContactsContract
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
 * Offline contact tool. Speed notes:
 *  - inserts: 120 contacts (360 ops) per applyBatch, aggregation disabled (no per-contact matching),
 *    one lightweight marker (RawContacts.SOURCE_ID) instead of an extra Note row, raw ids recorded from results
 *  - deletes: by exact raw ids, many ids per statement, several statements per applyBatch (= one transaction)
 */
class MainActivity : FlutterActivity() {
    private val channelName = "com.xart.contacts/native"
    private val executor = Executors.newSingleThreadExecutor()
    private var methodChannel: MethodChannel? = null
    private var permissionResult: MethodChannel.Result? = null
    private val permissionCode = 7401
    private val cancelRequested = AtomicBoolean(false)
    private val maxContactsPerRequest = 500
    private val maxRangeDelete = 5000
    private val contactsPerBatch = 120
    private val deleteIdsPerStatement = 400
    private val deleteStatementsPerBatch = 6
    private val markerPrefix = "xArtContacts:"
    private val idsFile by lazy { File(filesDir, "created_raw_ids.txt") }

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
                    if (!phone.matches(Regex("\\d{7,15}")) || name.length > 60 || count !in 1..maxContactsPerRequest) {
                        result.error("invalid_args", "Invalid contact generation arguments", null); return@setMethodCallHandler
                    }
                    runJob(result) { createJob(phone, name, count, batchId) }
                }
                "stopCreation" -> { cancelRequested.set(true); result.success(true) }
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
        executor.execute {
            try {
                val map = job()
                runOnUiThread { result.success(map) }
            } catch (e: Exception) {
                runOnUiThread { result.error("failed", e.message ?: "Contact provider error", null) }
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

    private fun appendIds(ids: List<Long>) {
        if (ids.isEmpty()) return
        try { idsFile.appendText(ids.joinToString("\n", postfix = "\n")) } catch (_: Exception) { }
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

    // ------------------------------------------------------------------ create
    private fun createJob(startPhone: String, baseName: String, count: Int, batchId: String): Map<String, Any?> {
        val started = System.nanoTime()
        var created = 0; var skipped = 0; var failed = 0; var processed = 0
        var error: String? = null
        val first = startPhone.toLongOrNull() ?: throw IllegalArgumentException("Phone number is out of range")
        val max = "9".repeat(startPhone.length).toLong()
        if (first + count - 1 > max) throw IllegalArgumentException("Generated phone number exceeds input length")

        val marker = "$markerPrefix$batchId"
        val seen = existingKeys()
        var useNote = false
        var markerChecked = false

        var start = 0
        while (start < count) {
            if (cancelRequested.get()) break
            val end = minOf(start + contactsPerBatch, count)
            val ops = ArrayList<ContentProviderOperation>((end - start) * 4)
            val rawIndexes = ArrayList<Int>()
            val keys = ArrayList<String>()
            for (index in start until end) {
                val phone = (first + index).toString().padStart(startPhone.length, '0')
                val key = numberKey(phone)
                if (seen.contains(key)) { skipped++; continue }
                val name = if (baseName.isBlank()) "xArt Contact ${index + 1}" else if (index == 0) baseName.trim() else "${baseName.trim()} ${index + 1}"
                val rawIndex = ops.size
                rawIndexes.add(rawIndex)
                ops.add(
                    ContentProviderOperation.newInsert(ContactsContract.RawContacts.CONTENT_URI)
                        .withValue(ContactsContract.RawContacts.ACCOUNT_TYPE, null)
                        .withValue(ContactsContract.RawContacts.ACCOUNT_NAME, null)
                        .withValue(ContactsContract.RawContacts.AGGREGATION_MODE, ContactsContract.RawContacts.AGGREGATION_MODE_DISABLED)
                        .withValue(ContactsContract.RawContacts.SOURCE_ID, marker)
                        .build()
                )
                ops.add(
                    ContentProviderOperation.newInsert(ContactsContract.Data.CONTENT_URI)
                        .withValueBackReference(ContactsContract.Data.RAW_CONTACT_ID, rawIndex)
                        .withValue(ContactsContract.Data.MIMETYPE, ContactsContract.CommonDataKinds.StructuredName.CONTENT_ITEM_TYPE)
                        .withValue(ContactsContract.CommonDataKinds.StructuredName.DISPLAY_NAME, name)
                        .build()
                )
                ops.add(
                    ContentProviderOperation.newInsert(ContactsContract.Data.CONTENT_URI)
                        .withValueBackReference(ContactsContract.Data.RAW_CONTACT_ID, rawIndex)
                        .withValue(ContactsContract.Data.MIMETYPE, ContactsContract.CommonDataKinds.Phone.CONTENT_ITEM_TYPE)
                        .withValue(ContactsContract.CommonDataKinds.Phone.NUMBER, phone)
                        .withValue(ContactsContract.CommonDataKinds.Phone.TYPE, ContactsContract.CommonDataKinds.Phone.TYPE_MOBILE)
                        .build()
                )
                if (useNote) {
                    ops.add(
                        ContentProviderOperation.newInsert(ContactsContract.Data.CONTENT_URI)
                            .withValueBackReference(ContactsContract.Data.RAW_CONTACT_ID, rawIndex)
                            .withValue(ContactsContract.Data.MIMETYPE, ContactsContract.CommonDataKinds.Note.CONTENT_ITEM_TYPE)
                            .withValue(ContactsContract.CommonDataKinds.Note.NOTE, marker)
                            .build()
                    )
                }
                keys.add(key)
            }

            if (ops.isNotEmpty()) {
                try {
                    val results = contentResolver.applyBatch(ContactsContract.AUTHORITY, ops)
                    appendIds(rawIndexes.mapNotNull { results.getOrNull(it)?.uri?.lastPathSegment?.toLongOrNull() })
                    created += keys.size
                    seen.addAll(keys)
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
                } catch (e: Exception) {
                    failed += keys.size
                    error = e.message ?: "Contact provider error"
                    processed += (end - start)
                    break
                }
            }
            processed += (end - start)
            val elapsedMs = (System.nanoTime() - started) / 1_000_000.0
            progress("creationProgress", mapOf("created" to created, "skipped" to skipped, "failed" to failed, "processed" to processed, "rate" to if (elapsedMs > 0) created * 1000.0 / elapsedMs else 0.0))
            start = end
        }
        val elapsedMs = (System.nanoTime() - started) / 1_000_000.0
        return mapOf(
            "requested" to count, "created" to created, "skipped" to skipped, "failed" to failed, "processed" to processed,
            "remaining" to (count - processed).coerceAtLeast(0), "elapsedMs" to elapsedMs.toLong(),
            "rate" to if (elapsedMs > 0) created * 1000.0 / elapsedMs else 0.0, "stopped" to cancelRequested.get(), "error" to error
        )
    }

    // ------------------------------------------------------------------ delete
    private fun deleteJob(ids: List<Long>, clearRecorded: Boolean): Map<String, Any?> {
        val started = System.nanoTime()
        val total = ids.size
        var done = 0
        var error: String? = null
        val fast = ContactsContract.RawContacts.CONTENT_URI.buildUpon().appendQueryParameter(ContactsContract.CALLER_IS_SYNCADAPTER, "true").build()
        val normal = ContactsContract.RawContacts.CONTENT_URI

        fun statements(uri: Uri, group: List<List<Long>>): ArrayList<ContentProviderOperation> {
            val ops = ArrayList<ContentProviderOperation>()
            for (c in group) ops.add(ContentProviderOperation.newDelete(uri).withSelection("${ContactsContract.RawContacts._ID} IN (${c.joinToString(",")})", null).build())
            return ops
        }

        val groups = ids.chunked(deleteIdsPerStatement).chunked(deleteStatementsPerBatch)
        for (group in groups) {
            if (cancelRequested.get()) break
            try {
                contentResolver.applyBatch(ContactsContract.AUTHORITY, statements(fast, group))
            } catch (e: Exception) {
                try { contentResolver.applyBatch(ContactsContract.AUTHORITY, statements(normal, group)) } catch (e2: Exception) { error = e2.message ?: "Delete failed" }
            }
            done += group.sumOf { it.size }
            val elapsed = (System.nanoTime() - started) / 1_000_000.0
            progress("deleteProgress", mapOf("done" to done, "total" to total, "rate" to if (elapsed > 0) done * 1000.0 / elapsed else 0.0))
        }

        // Verify what is really gone (a deleted/soft-deleted row no longer counts).
        val stillAlive = if (ids.isEmpty()) emptyList() else aliveRawIds(ids)
        val deleted = total - stillAlive.size
        if (clearRecorded) writeIds(stillAlive.toSet().intersect(readIds().toSet())) else {
            val rec = readIds()
            if (rec.isNotEmpty()) writeIds(rec.filter { stillAlive.contains(it) || !ids.contains(it) })
        }
        val elapsedMs = (System.nanoTime() - started) / 1_000_000.0
        return mapOf(
            "requested" to total, "deleted" to deleted, "remaining" to stillAlive.size, "elapsedMs" to elapsedMs.toLong(),
            "rate" to if (elapsedMs > 0) deleted * 1000.0 / elapsedMs else 0.0, "stopped" to cancelRequested.get(), "error" to error
        )
    }

    override fun onDestroy() {
        cancelRequested.set(true)
        executor.shutdown()
        super.onDestroy()
    }
}
