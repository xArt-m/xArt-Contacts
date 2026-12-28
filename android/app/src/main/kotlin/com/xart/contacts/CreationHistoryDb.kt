package com.xart.contacts

import android.content.ContentValues
import android.content.Context
import android.database.sqlite.SQLiteDatabase
import android.database.sqlite.SQLiteOpenHelper

/** Private, offline history of numbers created by this app, independent from Contacts Provider. */
internal class CreationHistoryDb(context: Context) : SQLiteOpenHelper(context, "creation_history.db", null, 2) {
    init { setWriteAheadLoggingEnabled(true) }

    override fun onCreate(db: SQLiteDatabase) {
        db.execSQL(
            "CREATE TABLE created_numbers (" +
                "_id INTEGER PRIMARY KEY AUTOINCREMENT, " +
                "phone_key TEXT NOT NULL, raw_contact_id INTEGER, " +
                "created_at INTEGER NOT NULL, deleted_at INTEGER, status TEXT NOT NULL)"
        )
        db.execSQL("CREATE INDEX created_numbers_phone_key_idx ON created_numbers(phone_key)")
        db.execSQL("CREATE INDEX created_numbers_raw_id_idx ON created_numbers(raw_contact_id)")
        db.execSQL("CREATE TABLE history_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL)")
    }

    override fun onUpgrade(db: SQLiteDatabase, oldVersion: Int, newVersion: Int) {
        if (oldVersion < 2) db.execSQL("CREATE TABLE IF NOT EXISTS history_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL)")
    }

    fun recordCreated(entries: List<Pair<String, Long>>) {
        if (entries.isEmpty()) return
        val db = writableDatabase
        db.beginTransaction()
        try {
            val now = System.currentTimeMillis()
            val statement = db.compileStatement("INSERT INTO created_numbers(phone_key,raw_contact_id,created_at,deleted_at,status) VALUES(?,?,?,NULL,'active')")
            try {
                for ((key, rawId) in entries) {
                    statement.clearBindings()
                    statement.bindString(1, key)
                    statement.bindLong(2, rawId)
                    statement.bindLong(3, now)
                    statement.executeInsert()
                }
            } finally {
                statement.close()
            }
            db.setTransactionSuccessful()
        } finally {
            db.endTransaction()
        }
    }

    fun isLegacyHistoryImported(): Boolean = readableDatabase.rawQuery(
        "SELECT value FROM history_meta WHERE key='legacy_phone_history_imported'", null
    ).use { cursor -> cursor.moveToFirst() && cursor.getString(0) == "1" }

    fun importLegacyHistoryOnce(keys: Collection<String>) {
        val db = writableDatabase
        db.beginTransaction()
        try {
            val alreadyImported = db.rawQuery(
                "SELECT value FROM history_meta WHERE key='legacy_phone_history_imported'", null
            ).use { cursor -> cursor.moveToFirst() && cursor.getString(0) == "1" }
            if (!alreadyImported) {
                val existing = db.rawQuery("SELECT DISTINCT phone_key FROM created_numbers", null).use { cursor ->
                    buildSet { while (cursor.moveToNext()) add(cursor.getString(0)) }
                }
                val now = System.currentTimeMillis()
                for (key in keys) if (key.isNotEmpty() && !existing.contains(key)) {
                    val values = ContentValues().apply {
                        put("phone_key", key)
                        putNull("raw_contact_id")
                        put("created_at", now)
                        putNull("deleted_at")
                        put("status", "historical")
                    }
                    db.insertOrThrow("created_numbers", null, values)
                }
                db.insertWithOnConflict("history_meta", null, ContentValues().apply {
                    put("key", "legacy_phone_history_imported")
                    put("value", "1")
                }, SQLiteDatabase.CONFLICT_REPLACE)
            }
            db.setTransactionSuccessful()
        } finally {
            db.endTransaction()
        }
    }

    fun matchingPhoneKeys(candidates: Set<String>): Set<String> {
        if (candidates.isEmpty()) return emptySet()
        val found = HashSet<String>()
        candidates.toList().chunked(800).forEach { chunk ->
            val placeholders = chunk.joinToString(",") { "?" }
            readableDatabase.rawQuery(
                "SELECT DISTINCT phone_key FROM created_numbers WHERE phone_key IN ($placeholders)",
                chunk.toTypedArray()
            ).use { cursor -> while (cursor.moveToNext()) found.add(cursor.getString(0)) }
        }
        return found
    }

    fun activeRawContacts(): Map<Long, String> = readableDatabase.rawQuery(
        "SELECT raw_contact_id,phone_key FROM created_numbers WHERE status='active' AND raw_contact_id IS NOT NULL",
        null
    ).use { cursor ->
        buildMap { while (cursor.moveToNext()) put(cursor.getLong(0), cursor.getString(1)) }
    }

    fun previouslyDeletedKeys(candidates: Set<String>): Set<String> {
        if (candidates.isEmpty()) return emptySet()
        val result = HashSet<String>()
        // Stay below SQLite's common bind-variable limit.
        candidates.toList().chunked(800).forEach { chunk ->
            val placeholders = chunk.joinToString(",") { "?" }
            readableDatabase.rawQuery(
                "SELECT DISTINCT phone_key FROM created_numbers WHERE status='deleted' AND phone_key IN ($placeholders)",
                chunk.toTypedArray()
            ).use { cursor -> while (cursor.moveToNext()) result.add(cursor.getString(0)) }
        }
        return result
    }

    fun historyCount(filter: String): Int {
        val where = when (filter) {
            "active" -> " WHERE status='active'"
            "deleted" -> " WHERE status='deleted'"
            "historical" -> " WHERE status='historical'"
            else -> ""
        }
        return readableDatabase.rawQuery("SELECT COUNT(*) FROM created_numbers$where", null).use { cursor ->
            if (cursor.moveToFirst()) cursor.getInt(0) else 0
        }
    }

    fun listHistory(filter: String, offset: Int, limit: Int): List<Map<String, Any?>> {
        val where = when (filter) {
            "active" -> " WHERE status='active'"
            "deleted" -> " WHERE status='deleted'"
            "historical" -> " WHERE status='historical'"
            else -> ""
        }
        val rows = ArrayList<Map<String, Any?>>()
        readableDatabase.rawQuery(
            "SELECT phone_key,status,created_at,deleted_at FROM created_numbers$where ORDER BY _id DESC LIMIT ? OFFSET ?",
            arrayOf(limit.toString(), offset.toString())
        ).use { cursor ->
            while (cursor.moveToNext()) rows.add(mapOf(
                "phone" to cursor.getString(0), "status" to cursor.getString(1),
                "createdAt" to cursor.getLong(2), "deletedAt" to if (cursor.isNull(3)) null else cursor.getLong(3)
            ))
        }
        return rows
    }

    fun markDeleted(rawIds: Collection<Long>) {
        if (rawIds.isEmpty()) return
        val db = writableDatabase
        db.beginTransaction()
        try {
            val now = System.currentTimeMillis()
            rawIds.toList().chunked(800).forEach { chunk ->
                val values = ContentValues().apply {
                    put("status", "deleted")
                    put("deleted_at", now)
                }
                val placeholders = chunk.joinToString(",") { "?" }
                db.update("created_numbers", values, "raw_contact_id IN ($placeholders)", chunk.map { it.toString() }.toTypedArray())
            }
            db.setTransactionSuccessful()
        } finally {
            db.endTransaction()
        }
    }
}
