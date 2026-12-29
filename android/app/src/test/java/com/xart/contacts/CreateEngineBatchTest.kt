package com.xart.contacts

import android.content.ContentProviderOperation
import android.content.ContentProviderResult
import android.content.ContentResolver
import android.database.MatrixCursor
import android.net.Uri
import android.provider.ContactsContract
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.mockito.ArgumentMatchers.any
import org.mockito.Mockito
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import java.io.File
import java.nio.file.Files

/**
 * Executes the real CreateEngine pipeline with a mocked Provider. This is a
 * JVM contract test, not a device performance benchmark.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class CreateEngineBatchTest {
    @Test
    fun `10000 contacts use 200 fixed transactions and verified per-contact results`() {
        val resolver = Mockito.mock(ContentResolver::class.java)
        val rawIds = LinkedHashMap<Long, Int>()
        val operationSizes = ArrayList<Int>()
        var nextRawId = 1L
        var nextContactIndex = 0

        fun requestedIds(selection: String?): List<Long>? {
            val match = Regex("IN \\(([0-9,]+)\\)").find(selection.orEmpty()) ?: return null
            return match.groupValues[1].split(',').mapNotNull { it.toLongOrNull() }
        }

        fun rawCursor(selection: String?): MatrixCursor {
            if (selection?.contains("SOURCE_ID=?") == true || selection?.contains("NOTE=?") == true) {
                return MatrixCursor(arrayOf(ContactsContract.RawContacts._ID))
            }
            val wanted = requestedIds(selection) ?: rawIds.keys.toList()
            val cursor = MatrixCursor(arrayOf(ContactsContract.RawContacts._ID))
            for (id in wanted) if (rawIds.containsKey(id)) cursor.addRow(arrayOf<Any?>(id))
            return cursor
        }

        fun dataCursor(selection: String?): MatrixCursor {
            if (selection?.contains("NOTE=?") == true) {
                return MatrixCursor(arrayOf(ContactsContract.Data.RAW_CONTACT_ID))
            }
            val wanted = requestedIds(selection) ?: rawIds.keys.toList()
            val cursor = MatrixCursor(
                arrayOf(
                    ContactsContract.Data.RAW_CONTACT_ID,
                    ContactsContract.Data.MIMETYPE,
                    ContactsContract.CommonDataKinds.StructuredName.DISPLAY_NAME,
                    ContactsContract.CommonDataKinds.Phone.NUMBER,
                ),
            )
            for (id in wanted) {
                val index = rawIds[id] ?: continue
                val contact = EnginePrimitives.contact("test", 1, 9120000000L, 11, "xArt", index)
                cursor.addRow(
                    arrayOf<Any?>(
                        id,
                        ContactsContract.CommonDataKinds.StructuredName.CONTENT_ITEM_TYPE,
                        contact.name,
                        null,
                    ),
                )
                cursor.addRow(
                    arrayOf<Any?>(
                        id,
                        ContactsContract.CommonDataKinds.Phone.CONTENT_ITEM_TYPE,
                        null,
                        contact.phone,
                    ),
                )
            }
            return cursor
        }

        Mockito.`when`(resolver.query(any(), any(), any(), any(), any())).thenAnswer { invocation ->
            val uri = invocation.getArgument<Uri>(0)
            val selection = invocation.getArgument<String?>(2)
            when {
                uri.toString().startsWith(ContactsContract.RawContacts.CONTENT_URI.toString()) -> rawCursor(selection)
                uri.toString().startsWith(ContactsContract.CommonDataKinds.Phone.CONTENT_URI.toString()) ->
                    MatrixCursor(arrayOf(ContactsContract.CommonDataKinds.Phone.NUMBER))
                else -> dataCursor(selection)
            }
        }

        Mockito.`when`(resolver.applyBatch(any(), any())).thenAnswer { invocation ->
            val ops = invocation.getArgument<ArrayList<ContentProviderOperation>>(1)
            operationSizes.add(ops.size)
            val results = arrayOfNulls<ContentProviderResult>(ops.size)
            for ((index, op) in ops.withIndex()) {
                if (op.uri.toString().contains("raw_contacts")) {
                    val rawId = nextRawId++
                    rawIds[rawId] = nextContactIndex++
                    results[index] = ContentProviderResult(Uri.parse("content://raw_contacts/$rawId"))
                } else {
                    results[index] = ContentProviderResult(Uri.parse("content://data/$index"))
                }
            }
            results.map { it!! }.toTypedArray()
        }

        val dir = Files.createTempDirectory("xart-batch-test").toFile()
        try {
            val engine = CreateEngine(
                resolver,
                File(dir, "created_ids.txt"),
                File(dir, "run_state.txt"),
            ) { _, _ -> }
            val result = engine.run(
                "09120000000", "xArt", 10000, "test", false,
                20, 1, 50, false, false,
            )
            fun intValue(key: String): Int = (result[key] as Number).toInt()
            println("BATCH_RESULT=$result opSizes=${operationSizes.size} nextContact=$nextContactIndex rawRows=${rawIds.size}")

            assertEquals(10000, intValue("created"))
            assertEquals(10000, intValue("verified"))
            assertEquals(10000, intValue("processed"))
            assertEquals(0, intValue("failed"))
            assertEquals(0, intValue("unknown"))
            assertEquals(200, intValue("completedBatches"))
            assertEquals(200, intValue("totalBatches"))
            assertEquals(200, intValue("providerTransactions"))
            assertEquals(421, intValue("providerQueries"))
            assertEquals(1, intValue("methodChannelCalls"))
            assertEquals(50, intValue("batchSize"))
            assertEquals(1, intValue("writers"))
            assertEquals(10000, nextContactIndex)
            assertEquals(200, operationSizes.size)
            assertTrue(operationSizes.all { it == 150 }) // 50 contacts × 3 Provider ops
        } finally {
            dir.deleteRecursively()
        }
    }
}
