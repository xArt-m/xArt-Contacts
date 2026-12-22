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
 * Offline contact tool. Speed notes:
 *  - inserts: up to 200 contacts per applyBatch, aggregation disabled (no per-contact matching),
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
    private val maxContactsPerRequest = 100000
    private val maxRangeDelete = 100000
    private val contactsPerBatch = 200
    private val deleteIdsPerStatement = 400
    private val deleteStatementsPerBatch = 6
    private val markerPrefix = "xArtContacts:"
    private val idsFile by lazy { File(filesDir, "created_raw_ids.txt") }
    // Page requests reuse one sorted snapshot; invalidate it after writes/deletes or a fresh first-page request.
    private var createdRowsCache: List<Pair<String, String>>? = null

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
    private fun numberKey(raw: String): String = PhoneNumberKey.normalize(raw)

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
            val cursor = contentResolver.query(
                ContactsContract.RawContacts.CONTENT_URI, arrayOf(ContactsContract.RawContacts._ID),
                "${ContactsContract.RawContacts._ID} IN (${chunk.joinToString(",")}) AND ${ContactsContract.RawContacts.DELETED}=0", null, null
            ) ?: throw IllegalStateException("Contacts provider could not verify raw contact state")
            cursor.use { c -> while (c.moveToNext()) out.add(c.getLong(0)) }
        }
        return out
    }

    /** Everything this app created: recorded ids + SOURCE_ID marker + legacy Note marker (v3.0.1). */
    private fun collectCreatedIds(): LinkedHashSet<Long> {
        val out = LinkedHashSet<Long>()
        val recorded = readIds()
        if (recorded.isNotEmpty()) out.addAll(aliveRawIds(recorded))
        val sourceCursor = contentResolver.query(
            ContactsContract.RawContacts.CONTENT_URI, arrayOf(ContactsContract.RawContacts._ID),
            "${ContactsContract.RawContacts.SOURCE_ID} LIKE ? AND ${ContactsContract.RawContacts.DELETED}=0", arrayOf("$markerPrefix%"), null
        ) ?: throw IllegalStateException("Contacts provider could not search xArt markers")
        sourceCursor.use { c -> while (c.moveToNext()) out.add(c.getLong(0)) }
        val noteCursor = contentResolver.query(
            ContactsContract.Data.CONTENT_URI, arrayOf(ContactsContract.Data.RAW_CONTACT_ID),
            "${ContactsContract.Data.MIMETYPE}=? AND ${ContactsContract.CommonDataKinds.Note.NOTE} LIKE ?",
            arrayOf(ContactsContract.CommonDataKinds.Note.CONTENT_ITEM_TYPE, "$markerPrefix%"), null
        ) ?: throw IllegalStateException("Contacts provider could not search legacy xArt markers")
        noteCursor.use { c -> while (c.moveToNext()) out.add(c.getLong(0)) }
        return LinkedHashSet(aliveRawIds(out))
    }

    private fun idsForRange(startPhone: String, count: Int): List<Long> {
        val first = startPhone.toLong()
        val targets = HashSet<String>()
        for (i in 0 until count) targets.add(numberKey((first + i).toString().padStart(startPhone.length, '0')))
        val ids = LinkedHashSet<Long>()
        val cursor = contentResolver.query(
            ContactsContract.CommonDataKinds.Phone.CONTENT_URI,
            arrayOf(ContactsContract.CommonDataKinds.Phone.RAW_CONTACT_ID, ContactsContract.CommonDataKinds.Phone.NUMBER), null, null, null
        ) ?: throw IllegalStateException("Contacts provider could not scan phone numbers for the requested range")
        cursor.use { c ->
            while (c.moveToNext()) if (targets.contains(numberKey(c.getString(1) ?: ""))) ids.add(c.getLong(0))
        }
        return ids.toList()
    }

    private fun progress(event: String, data: Map<String, Any?>) {
        runOnUiThread { methodChannel?.invokeMethod(event, data) }
    }

    // ------------------------------------------------------------------ create
    private fun createJob(startPhone: String, baseName: String, count: Int, batchId: String, allowDuplicates: Boolean): Map<String, Any?> {
        data class ContactInput(val phone: String, val name: String, val key: String)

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

        fun insertGroup(items: List<ContactInput>) {
            if (items.isEmpty()) return
            val ops = ArrayList<ContentProviderOperation>(items.size * 4)
            val rawIndexes = ArrayList<Int>(items.size)
            for (item in items) {
                val rawIndex = ops.size
                rawIndexes.add(rawIndex)
                ops.add(ContentProviderOperation.newInsert(ContactsContract.RawContacts.CONTENT_URI)
                    .withValue(ContactsContract.RawContacts.ACCOUNT_TYPE, null)
                    .withValue(ContactsContract.RawContacts.ACCOUNT_NAME, null)
                    .withValue(ContactsContract.RawContacts.AGGREGATION_MODE, ContactsContract.RawContacts.AGGREGATION_MODE_DISABLED)
                    .withValue(ContactsContract.RawContacts.SOURCE_ID, marker).build())
                ops.add(ContentProviderOperation.newInsert(ContactsContract.Data.CONTENT_URI)
                    .withValueBackReference(ContactsContract.Data.RAW_CONTACT_ID, rawIndex)
                    .withValue(ContactsContract.Data.MIMETYPE, ContactsContract.CommonDataKinds.StructuredName.CONTENT_ITEM_TYPE)
                    .withValue(ContactsContract.CommonDataKinds.StructuredName.DISPLAY_NAME, item.name).build())
                ops.add(ContentProviderOperation.newInsert(ContactsContract.Data.CONTENT_URI)
                    .withValueBackReference(ContactsContract.Data.RAW_CONTACT_ID, rawIndex)
                    .withValue(ContactsContract.Data.MIMETYPE, ContactsContract.CommonDataKinds.Phone.CONTENT_ITEM_TYPE)
                    .withValue(ContactsContract.CommonDataKinds.Phone.NUMBER, item.phone)
                    .withValue(ContactsContract.CommonDataKinds.Phone.TYPE, ContactsContract.CommonDataKinds.Phone.TYPE_MOBILE).build())
                if (useNote) ops.add(ContentProviderOperation.newInsert(ContactsContract.Data.CONTENT_URI)
                    .withValueBackReference(ContactsContract.Data.RAW_CONTACT_ID, rawIndex)
                    .withValue(ContactsContract.Data.MIMETYPE, ContactsContract.CommonDataKinds.Note.CONTENT_ITEM_TYPE)
                    .withValue(ContactsContract.CommonDataKinds.Note.NOTE, marker).build())
            }
            try {
                val results = contentResolver.applyBatch(ContactsContract.AUTHORITY, ops)
                appendIds(rawIndexes.mapNotNull { results.getOrNull(it)?.uri?.lastPathSegment?.toLongOrNull() })
                createdRowsCache = null
                created += items.size
                seen.addAll(items.map { it.key })
                if (!markerChecked) {
                    markerChecked = true
                    var found = 0
                    contentResolver.query(ContactsContract.RawContacts.CONTENT_URI, arrayOf(ContactsContract.RawContacts._ID),
                        "${ContactsContract.RawContacts.SOURCE_ID}=?", arrayOf(marker), null)?.use { found = it.count }
                    if (found == 0) useNote = true
                }
            } catch (e: Exception) {
                if (items.size > 1) {
                    // Some OEM providers reject large transactions. Split and retry with fresh back-reference indices.
                    val middle = items.size / 2
                    insertGroup(items.subList(0, middle))
                    insertGroup(items.subList(middle, items.size))
                } else {
                    failed++
                    error = e.message ?: "Contact provider error"
                }
            }
        }

        var start = 0
        while (start < count) {
            if (cancelRequested.get()) break
            val end = minOf(start + contactsPerBatch, count)
            val batch = ArrayList<ContactInput>(end - start)
            for (index in start until end) {
                val phone = (first + index).toString().padStart(startPhone.length, '0')
                val key = numberKey(phone)
                if (!allowDuplicates && seen.contains(key)) { skipped++; continue }
                val name = if (baseName.isBlank()) "xArt Contact ${index + 1}" else if (index == 0) baseName.trim() else "${baseName.trim()} ${index + 1}"
                batch.add(ContactInput(phone, name, key))
            }
            insertGroup(batch)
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

    private fun listCreated(offset: Int, pageSize: Int): Map<String, Any?> {
        if (offset == 0) createdRowsCache = null
        var rows = createdRowsCache
        if (rows == null) {
            val ids = collectCreatedIds()
            val loaded = ArrayList<Pair<String, String>>()
            if (ids.isNotEmpty()) {
                val cursor = contentResolver.query(
                    ContactsContract.CommonDataKinds.Phone.CONTENT_URI,
                    arrayOf(ContactsContract.CommonDataKinds.Phone.RAW_CONTACT_ID, ContactsContract.CommonDataKinds.Phone.NUMBER, ContactsContract.CommonDataKinds.Phone.DISPLAY_NAME),
                    null, null, null
                ) ?: throw IllegalStateException("Contacts provider could not list xArt phone numbers")
                cursor.use { c ->
                    while (c.moveToNext()) if (ids.contains(c.getLong(0))) loaded.add(Pair(c.getString(1) ?: "", c.getString(2) ?: ""))
                }
            }
            loaded.sortBy { it.first }
            rows = loaded
            createdRowsCache = rows
        }
        val snapshot = rows ?: emptyList()
        val items = snapshot.drop(offset).take(pageSize).map { mapOf("n" to it.first, "d" to it.second) }
        return mapOf("total" to snapshot.size, "items" to items)
    }

    // ------------------------------------------------------------------ delete
    /**
     * Deletes exact target raw-contact IDs, verifying after every pass. Last-resort aggregate deletion is
     * permitted only when every live raw contact in that aggregate is explicitly in the target set.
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

        fun report(done: Int) {
            val elapsed = (System.nanoTime() - started) / 1_000_000.0
            progress("deleteProgress", mapOf("done" to done, "total" to total, "rate" to if (elapsed > 0) done * 1000.0 / elapsed else 0.0))
        }

        val stages = listOf("selection+sync", "selection", "per-id+sync", "per-id", "direct-selection", "direct-id", "contact", "direct-contact")
        for (stage in stages) {
            if (pending.isEmpty() || cancelRequested.get()) break
            val before = pending.size
            val goneBefore = total - pending.size
            var goneInStage = 0
            val survivors = ArrayList<Long>()
            val groupsOfIds = pending.chunked(deleteIdsPerStatement * deleteStatementsPerBatch)
            for ((batchIndex, batch) in groupsOfIds.withIndex()) {
                if (cancelRequested.get()) {
                    survivors.addAll(groupsOfIds.drop(batchIndex).flatten())
                    break
                }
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
                survivors.addAll(alive)
                goneInStage += batch.size - alive.size
                report(goneBefore + goneInStage)
            }
            // The per-batch verification above already gives the exact survivors; avoid rescanning the whole stage.
            pending = survivors
            val removed = before - pending.size
            if (removed > 0) { used.add("$stage:$removed"); error = null }
            report(total - pending.size)
        }

        val stillAlive = if (ids.isEmpty()) emptyList() else aliveRawIds(ids)
        val deleted = total - stillAlive.size
        val rec = readIds()
        if (rec.isNotEmpty()) writeIds(if (clearRecorded) rec.filter { stillAlive.contains(it) } else rec.filter { stillAlive.contains(it) || !ids.contains(it) })
        if (deleted > 0) createdRowsCache = null
        val elapsedMs = (System.nanoTime() - started) / 1_000_000.0
        return mapOf(
            "requested" to total, "deleted" to deleted, "remaining" to stillAlive.size, "elapsedMs" to elapsedMs.toLong(),
            "rate" to if (elapsedMs > 0) deleted * 1000.0 / elapsedMs else 0.0, "stopped" to cancelRequested.get(),
            "error" to (if (stillAlive.isNotEmpty()) "blocked: ${error ?: "provider left ${stillAlive.size} target contact(s) undeleted"}" else null),
            "method" to used.joinToString(", ")
        )
    }

    override fun onDestroy() {
        cancelRequested.set(true)
        executor.shutdown()
        super.onDestroy()
    }
}
