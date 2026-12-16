package com.xart.contacts

import android.Manifest
import android.content.ContentProviderOperation
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Bundle
import android.provider.ContactsContract
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.util.UUID
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

class MainActivity : FlutterActivity() {
    private val channelName = "com.xart.contacts/native"
    private val executor = Executors.newSingleThreadExecutor()
    private var methodChannel: MethodChannel? = null
    private var permissionResult: MethodChannel.Result? = null
    private val permissionCode = 7401
    private val cancelRequested = AtomicBoolean(false)
    private val maxContactsPerRequest = 500
    private val contactsPerBatch = 50

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        methodChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
        methodChannel?.setMethodCallHandler { call, result ->
            when (call.method) {
                "requestPermissions" -> requestContactsPermission(result)
                "createContacts" -> {
                    if (!hasPermission()) {
                        result.error("permission", "Contacts permission is required", null)
                        return@setMethodCallHandler
                    }
                    val phone = call.argument<String>("startPhone") ?: ""
                    val name = call.argument<String>("baseName") ?: ""
                    val count = call.argument<Int>("count") ?: 0
                    val batchId = call.argument<String>("batchId") ?: UUID.randomUUID().toString()
                    if (!phone.matches(Regex("\\d{7,15}")) || name.length > 60 ||
                        count !in 1..maxContactsPerRequest) {
                        result.error("invalid_args", "Invalid contact generation arguments", null)
                        return@setMethodCallHandler
                    }
                    if (executor.isShutdown) {
                        result.error("unavailable", "Contact worker is unavailable", null)
                        return@setMethodCallHandler
                    }
                    cancelRequested.set(false)
                    executor.execute {
                        val started = System.nanoTime()
                        val stats = CreationStats()
                        var errorMessage: String? = null
                        try {
                            insertGeneratedContacts(phone, name, count, batchId, stats, started)
                        } catch (e: Exception) {
                            errorMessage = e.message ?: "Contact provider error"
                        }
                        val elapsedMs = (System.nanoTime() - started) / 1_000_000.0
                        val rate = if (elapsedMs > 0) stats.created * 1000.0 / elapsedMs else 0.0
                        runOnUiThread {
                            result.success(
                                mapOf(
                                    "requested" to count,
                                    "created" to stats.created,
                                    "skipped" to stats.skipped,
                                    "failed" to stats.failed,
                                    "processed" to stats.processed,
                                    "remaining" to (count - stats.processed).coerceAtLeast(0),
                                    "elapsedMs" to elapsedMs.toLong(),
                                    "rate" to rate,
                                    "stopped" to cancelRequested.get(),
                                    "error" to errorMessage
                                )
                            )
                        }
                    }
                }
                "stopCreation" -> {
                    cancelRequested.set(true)
                    result.success(true)
                }
                "deleteCreated" -> {
                    if (!hasPermission()) {
                        result.error("permission", "Contacts permission is required", null)
                        return@setMethodCallHandler
                    }
                    executor.execute {
                        try {
                            val count = deleteCreatedContacts()
                            runOnUiThread { result.success(count) }
                        } catch (e: Exception) {
                            runOnUiThread { result.error("delete_failed", e.message, null) }
                        }
                    }
                }
                "openSupport" -> {
                    try {
                        startActivity(Intent(Intent.ACTION_VIEW, Uri.parse("https://t.me/idofss")))
                        result.success(true)
                    } catch (e: Exception) {
                        result.error("open_failed", e.message, null)
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    private data class CreationStats(
        var created: Int = 0,
        var skipped: Int = 0,
        var failed: Int = 0,
        var processed: Int = 0
    )

    private fun hasPermission(): Boolean =
        ContextCompat.checkSelfPermission(this, Manifest.permission.WRITE_CONTACTS) ==
            PackageManager.PERMISSION_GRANTED &&
        ContextCompat.checkSelfPermission(this, Manifest.permission.READ_CONTACTS) ==
            PackageManager.PERMISSION_GRANTED

    private fun requestContactsPermission(result: MethodChannel.Result) {
        if (hasPermission()) {
            result.success(true)
            return
        }
        if (permissionResult != null) {
            result.error("permission_pending", "Permission request already active", null)
            return
        }
        permissionResult = result
        ActivityCompat.requestPermissions(
            this,
            arrayOf(Manifest.permission.READ_CONTACTS, Manifest.permission.WRITE_CONTACTS),
            permissionCode
        )
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == permissionCode) {
            permissionResult?.success(hasPermission())
            permissionResult = null
        }
    }

    private fun existingNumbers(): MutableSet<String> {
        val numbers = HashSet<String>()
        val projection = arrayOf(ContactsContract.CommonDataKinds.Phone.NUMBER)
        contentResolver.query(
            ContactsContract.CommonDataKinds.Phone.CONTENT_URI,
            projection,
            null,
            null,
            null
        )?.use { cursor ->
            val column = cursor.getColumnIndexOrThrow(ContactsContract.CommonDataKinds.Phone.NUMBER)
            while (cursor.moveToNext()) {
                val normalized = cursor.getString(column)?.filter { it.isDigit() }.orEmpty()
                if (normalized.isNotEmpty()) numbers.add(normalized)
            }
        }
        return numbers
    }

    private fun insertGeneratedContacts(
        startPhone: String,
        baseName: String,
        count: Int,
        batchId: String,
        stats: CreationStats,
        started: Long
    ) {
        val first = startPhone.toLongOrNull()
            ?: throw IllegalArgumentException("Phone number is out of range")
        val max = "9".repeat(startPhone.length).toLong()
        if (first + count - 1 > max) {
            throw IllegalArgumentException("Generated phone number exceeds input length")
        }

        val seen = existingNumbers()
        for (start in 0 until count step contactsPerBatch) {
            if (cancelRequested.get()) break
            val end = minOf(start + contactsPerBatch, count)
            val ops = ArrayList<ContentProviderOperation>((end - start) * 4)
            val stagedNumbers = ArrayList<String>()

            for (index in start until end) {
                val phone = (first + index).toString().padStart(startPhone.length, '0')
                val normalized = phone.filter { it.isDigit() }
                if (seen.contains(normalized)) {
                    stats.skipped++
                    continue
                }

                val displayName = if (baseName.isBlank()) {
                    "xArt Contact ${index + 1}"
                } else if (index == 0) {
                    baseName.trim()
                } else {
                    "${baseName.trim()} ${index + 1}"
                }
                val rawIndex = ops.size
                ops.add(
                    ContentProviderOperation.newInsert(ContactsContract.RawContacts.CONTENT_URI)
                        .withValue(ContactsContract.RawContacts.ACCOUNT_TYPE, null)
                        .withValue(ContactsContract.RawContacts.ACCOUNT_NAME, null)
                        .build()
                )
                ops.add(
                    ContentProviderOperation.newInsert(ContactsContract.Data.CONTENT_URI)
                        .withValueBackReference(ContactsContract.Data.RAW_CONTACT_ID, rawIndex)
                        .withValue(ContactsContract.Data.MIMETYPE,
                            ContactsContract.CommonDataKinds.StructuredName.CONTENT_ITEM_TYPE)
                        .withValue(ContactsContract.CommonDataKinds.StructuredName.DISPLAY_NAME, displayName)
                        .build()
                )
                ops.add(
                    ContentProviderOperation.newInsert(ContactsContract.Data.CONTENT_URI)
                        .withValueBackReference(ContactsContract.Data.RAW_CONTACT_ID, rawIndex)
                        .withValue(ContactsContract.Data.MIMETYPE,
                            ContactsContract.CommonDataKinds.Phone.CONTENT_ITEM_TYPE)
                        .withValue(ContactsContract.CommonDataKinds.Phone.NUMBER, phone)
                        .withValue(ContactsContract.CommonDataKinds.Phone.TYPE,
                            ContactsContract.CommonDataKinds.Phone.TYPE_MOBILE)
                        .build()
                )
                ops.add(
                    ContentProviderOperation.newInsert(ContactsContract.Data.CONTENT_URI)
                        .withValueBackReference(ContactsContract.Data.RAW_CONTACT_ID, rawIndex)
                        .withValue(ContactsContract.Data.MIMETYPE,
                            ContactsContract.CommonDataKinds.Note.CONTENT_ITEM_TYPE)
                        .withValue(ContactsContract.CommonDataKinds.Note.NOTE, "xArtContacts:$batchId")
                        .build()
                )
                stagedNumbers.add(normalized)
            }

            if (ops.isNotEmpty()) {
                try {
                    contentResolver.applyBatch(ContactsContract.AUTHORITY, ops)
                    stats.created += stagedNumbers.size
                    seen.addAll(stagedNumbers)
                } catch (e: Exception) {
                    stats.failed += stagedNumbers.size
                    stats.processed += (end - start)
                    throw e
                }
            }
            stats.processed += (end - start)
            val elapsedMs = (System.nanoTime() - started) / 1_000_000.0
            val rate = if (elapsedMs > 0) stats.created * 1000.0 / elapsedMs else 0.0
            val snapshot = mapOf(
                "created" to stats.created,
                "skipped" to stats.skipped,
                "failed" to stats.failed,
                "processed" to stats.processed,
                "rate" to rate
            )
            runOnUiThread { methodChannel?.invokeMethod("creationProgress", snapshot) }
        }
    }

    private fun deleteCreatedContacts(): Int {
        val rawIds = LinkedHashSet<Long>()
        val projection = arrayOf(ContactsContract.Data.RAW_CONTACT_ID)
        val selection =
            "${ContactsContract.Data.MIMETYPE}=? AND ${ContactsContract.CommonDataKinds.Note.NOTE} LIKE ?"
        contentResolver.query(
            ContactsContract.Data.CONTENT_URI,
            projection,
            selection,
            arrayOf(
                ContactsContract.CommonDataKinds.Note.CONTENT_ITEM_TYPE,
                "xArtContacts:%"
            ),
            null
        )?.use { cursor ->
            val index = cursor.getColumnIndexOrThrow(ContactsContract.Data.RAW_CONTACT_ID)
            while (cursor.moveToNext()) rawIds.add(cursor.getLong(index))
        }

        var deleted = 0
        rawIds.toList().chunked(300).forEach { ids ->
            if (ids.isNotEmpty()) {
                val placeholders = ids.joinToString(",") { "?" }
                val args = ids.map { it.toString() }.toTypedArray()
                deleted += contentResolver.delete(
                    ContactsContract.RawContacts.CONTENT_URI,
                    "${ContactsContract.RawContacts._ID} IN ($placeholders)",
                    args
                )
            }
        }
        return deleted
    }

    override fun onDestroy() {
        cancelRequested.set(true)
        executor.shutdown()
        super.onDestroy()
    }
}
