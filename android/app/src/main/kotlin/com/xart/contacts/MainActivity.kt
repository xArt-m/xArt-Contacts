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

class MainActivity : FlutterActivity() {
    private val channelName = "com.xart.contacts/native"
    private val executor = Executors.newSingleThreadExecutor()
    private var permissionResult: MethodChannel.Result? = null
    private val permissionCode = 7401
    // Conservative starting point: 100 contacts x 4 provider operations = 400 ops.
    // Tune only after measuring on the target device.
    private val contactsPerBatch = 100

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
            .setMethodCallHandler { call, result ->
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
                        if (!phone.matches(Regex("\\d{7,15}")) || name.isBlank() ||
                            name.length > 60 || count !in 1..10000) {
                            result.error("invalid_args", "Invalid contact generation arguments", null)
                            return@setMethodCallHandler
                        }
                        executor.execute {
                            val started = System.nanoTime()
                            try {
                                val created = insertGeneratedContacts(phone, name, count, batchId)
                                val elapsed = (System.nanoTime() - started) / 1_000_000
                                runOnUiThread {
                                    result.success(
                                        mapOf(
                                            "requested" to count,
                                            "created" to created,
                                            "elapsedMs" to elapsed
                                        )
                                    )
                                }
                            } catch (e: Exception) {
                                val elapsed = (System.nanoTime() - started) / 1_000_000
                                runOnUiThread {
                                    result.error(
                                        "insert_failed",
                                        "Creation stopped after a provider error (${elapsed}ms): ${e.message}",
                                        mapOf("batchId" to batchId)
                                    )
                                }
                            }
                        }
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

    private fun insertGeneratedContacts(
        startPhone: String,
        baseName: String,
        count: Int,
        batchId: String
    ): Int {
        val first = startPhone.toLongOrNull()
            ?: throw IllegalArgumentException("Phone number is out of range")
        val max = "9".repeat(startPhone.length).toLong()
        if (first + count - 1 > max) {
            throw IllegalArgumentException("Generated phone number exceeds input length")
        }

        var inserted = 0
        val resolver = contentResolver

        for (start in 0 until count step contactsPerBatch) {
            val end = minOf(start + contactsPerBatch, count)
            val ops = ArrayList<ContentProviderOperation>((end - start) * 4)

            for (index in start until end) {
                val phone = (first + index).toString().padStart(startPhone.length, '0')
                val displayName = if (index == 0) baseName else "$baseName$index"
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
                        .withValue(
                            ContactsContract.Data.MIMETYPE,
                            ContactsContract.CommonDataKinds.StructuredName.CONTENT_ITEM_TYPE
                        )
                        .withValue(
                            ContactsContract.CommonDataKinds.StructuredName.DISPLAY_NAME,
                            displayName
                        )
                        .build()
                )
                ops.add(
                    ContentProviderOperation.newInsert(ContactsContract.Data.CONTENT_URI)
                        .withValueBackReference(ContactsContract.Data.RAW_CONTACT_ID, rawIndex)
                        .withValue(
                            ContactsContract.Data.MIMETYPE,
                            ContactsContract.CommonDataKinds.Phone.CONTENT_ITEM_TYPE
                        )
                        .withValue(
                            ContactsContract.CommonDataKinds.Phone.NUMBER,
                            phone
                        )
                        .withValue(
                            ContactsContract.CommonDataKinds.Phone.TYPE,
                            ContactsContract.CommonDataKinds.Phone.TYPE_MOBILE
                        )
                        .build()
                )
                ops.add(
                    ContentProviderOperation.newInsert(ContactsContract.Data.CONTENT_URI)
                        .withValueBackReference(ContactsContract.Data.RAW_CONTACT_ID, rawIndex)
                        .withValue(
                            ContactsContract.Data.MIMETYPE,
                            ContactsContract.CommonDataKinds.Note.CONTENT_ITEM_TYPE
                        )
                        .withValue(
                            ContactsContract.CommonDataKinds.Note.NOTE,
                            "xArtContacts:$batchId"
                        )
                        .build()
                )
            }

            // Count only fully committed batches.
            resolver.applyBatch(ContactsContract.AUTHORITY, ops)
            inserted += (end - start)
        }
        return inserted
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
        executor.shutdown()
        super.onDestroy()
    }
}
