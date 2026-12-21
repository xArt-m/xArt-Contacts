package com.xart.contacts

/** Normalize Iranian national and international notation without truncating other countries. */
internal object PhoneNumberKey {
    fun normalize(raw: String): String {
        val digits = raw.filter { it in '0'..'9' }
        return when {
            digits.startsWith("0098") && digits.length == 14 -> "0" + digits.drop(4)
            digits.startsWith("98") && digits.length == 12 -> "0" + digits.drop(2)
            else -> digits
        }
    }
}
