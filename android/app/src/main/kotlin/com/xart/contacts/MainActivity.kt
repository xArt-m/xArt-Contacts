package com.xart.contacts

import android.Manifest
import android.content.ContentProviderOperation
import android.content.ContentUris
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.ContactsContract
import android.content.Intent
import android.net.Uri as AndroidUri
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

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName).setMethodCallHandler { call, result ->
            when (call.method) {
                "requestPermissions" -> requestContactsPermission(result)
                "createContacts" -> {
                    if (!hasPermission()) { result.error("permission", "Contacts permission is required", null); return@setMethodCallHandler }
                    val contacts = call.argument<List<Map<String, String>>>("contacts") ?: emptyList()
                    val batchId = call.argument<String>("batchId") ?: UUID.randomUUID().toString()
                    executor.execute {
                        try { val count = insertContacts(contacts, batchId); runOnUiThread { result.success(count) } }
                        catch (e: Exception) { runOnUiThread { result.error("insert_failed", e.message, null) } }
                    }
                }
                "deleteCreated" -> {
                    if (!hasPermission()) { result.error("permission", "Contacts permission is required", null); return@setMethodCallHandler }
                    executor.execute {
                        try { val count = deleteCreatedContacts(); runOnUiThread { result.success(count) } }
                        catch (e: Exception) { runOnUiThread { result.error("delete_failed", e.message, null) } }
                    }
                }
                "openSupport" -> {
                    try { startActivity(Intent(Intent.ACTION_VIEW, AndroidUri.parse("https://t.me/idofss"))); result.success(true) }
                    catch (e: Exception) { result.error("open_failed", e.message, null) }
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun hasPermission(): Boolean = ContextCompat.checkSelfPermission(this, Manifest.permission.WRITE_CONTACTS) == PackageManager.PERMISSION_GRANTED &&
        ContextCompat.checkSelfPermission(this, Manifest.permission.READ_CONTACTS) == PackageManager.PERMISSION_GRANTED

    private fun requestContactsPermission(result: MethodChannel.Result) {
        if (hasPermission()) { result.success(true); return }
        if (permissionResult != null) { result.error("permission_pending", "Permission request already active", null); return }
        permissionResult = result
        ActivityCompat.requestPermissions(this, arrayOf(Manifest.permission.READ_CONTACTS, Manifest.permission.WRITE_CONTACTS), permissionCode)
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == permissionCode) {
            permissionResult?.success(hasPermission())
            permissionResult = null
        }
    }

    private fun insertContacts(contacts: List<Map<String, String>>, batchId: String): Int {
        var inserted = 0
        val resolver = contentResolver
        // Four provider operations per contact; keep each applyBatch comfortably bounded.
        contacts.chunked(40).forEach { chunk ->
            val ops = ArrayList<ContentProviderOperation>(chunk.size * 4)
            chunk.forEach { contact ->
                val name = contact["name"] ?: return@forEach
                val phone = contact["phone"] ?: return@forEach
                val raw = ops.size
                ops.add(ContentProviderOperation.newInsert(ContactsContract.RawContacts.CONTENT_URI)
                    .withValue(ContactsContract.RawContacts.ACCOUNT_TYPE, null)
                    .withValue(ContactsContract.RawContacts.ACCOUNT_NAME, null).build())
                ops.add(ContentProviderOperation.newInsert(ContactsContract.Data.CONTENT_URI)
                    .withValueBackReference(ContactsContract.Data.RAW_CONTACT_ID, raw)
                    .withValue(ContactsContract.Data.MIMETYPE, ContactsContract.CommonDataKinds.StructuredName.CONTENT_ITEM_TYPE)
                    .withValue(ContactsContract.CommonDataKinds.StructuredName.DISPLAY_NAME, name).build())
                ops.add(ContentProviderOperation.newInsert(ContactsContract.Data.CONTENT_URI)
                    .withValueBackReference(ContactsContract.Data.RAW_CONTACT_ID, raw)
                    .withValue(ContactsContract.Data.MIMETYPE, ContactsContract.CommonDataKinds.Phone.CONTENT_ITEM_TYPE)
                    .withValue(ContactsContract.CommonDataKinds.Phone.NUMBER, phone)
                    .withValue(ContactsContract.CommonDataKinds.Phone.TYPE, ContactsContract.CommonDataKinds.Phone.TYPE_MOBILE).build())
                ops.add(ContentProviderOperation.newInsert(ContactsContract.Data.CONTENT_URI)
                    .withValueBackReference(ContactsContract.Data.RAW_CONTACT_ID, raw)
                    .withValue(ContactsContract.Data.MIMETYPE, ContactsContract.CommonDataKinds.Note.CONTENT_ITEM_TYPE)
                    .withValue(ContactsContract.CommonDataKinds.Note.NOTE, "xArtContacts:$batchId").build())
            }
            if (ops.isNotEmpty()) { resolver.applyBatch(ContactsContract.AUTHORITY, ops); inserted += chunk.size }
        }
        return inserted
    }

    private fun deleteCreatedContacts(): Int {
        val ids = LinkedHashSet<Long>()
        val projection = arrayOf(ContactsContract.Data.RAW_CONTACT_ID)
        val selection = "${ContactsContract.Data.MIMETYPE}=? AND ${ContactsContract.CommonDataKinds.Note.NOTE} LIKE ?"
        contentResolver.query(ContactsContract.Data.CONTENT_URI, projection, selection,
            arrayOf(ContactsContract.CommonDataKinds.Note.CONTENT_ITEM_TYPE, "xArtContacts:%"), null)?.use { cursor ->
            val index = cursor.getColumnIndex(ContactsContract.Data.RAW_CONTACT_ID)
            while (cursor.moveToNext()) ids.add(cursor.getLong(index))
        }
        var deleted = 0
        ids.toList().chunked(300).forEach { chunk ->
            if (chunk.isNotEmpty()) {
                val placeholders = chunk.joinToString(",") { "?" }
                val args = chunk.map { it.toString() }.toTypedArray()
                deleted += contentResolver.delete(ContactsContract.RawContacts.CONTENT_URI,
                    "${ContactsContract.RawContacts._ID} IN ($placeholders)", args)
            }
        }
        return deleted
    }
}
