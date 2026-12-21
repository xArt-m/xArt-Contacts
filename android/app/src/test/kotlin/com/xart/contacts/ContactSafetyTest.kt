package com.xart.contacts

import org.junit.Assert.assertEquals
import org.junit.Test

class ContactSafetyTest {
    @Test
    fun iranianLocalAndInternationalFormsNormalizeEqually() {
        assertEquals("09301234567", PhoneNumberKey.normalize("+989301234567"))
        assertEquals("09301234567", PhoneNumberKey.normalize("00989301234567"))
        assertEquals("09301234567", PhoneNumberKey.normalize("09301234567"))
    }

    @Test
    fun unrelatedCountryPrefixesAreNotDiscarded() {
        assertEquals("14155552671", PhoneNumberKey.normalize("+14155552671"))
        assertEquals("4155552671", PhoneNumberKey.normalize("4155552671"))
    }

    @Test
    fun aggregateWithForeignRawContactIsNeverDeleted() {
        val safe = ContactSafety.safeAggregateIds(
            targetRawIds = setOf(10L, 12L),
            candidateAggregateIds = listOf(7L, 8L),
            liveRawContactToAggregate = listOf(10L to 7L, 11L to 7L, 12L to 8L),
        )
        assertEquals(listOf(8L), safe)
    }

    @Test
    fun aggregateIsSafeWhenAllMembersAreTargets() {
        val safe = ContactSafety.safeAggregateIds(
            targetRawIds = setOf(10L, 11L),
            candidateAggregateIds = listOf(7L),
            liveRawContactToAggregate = listOf(10L to 7L, 11L to 7L),
        )
        assertEquals(listOf(7L), safe)
    }
}
