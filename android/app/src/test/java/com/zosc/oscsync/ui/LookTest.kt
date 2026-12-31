package com.zosc.oscsync.ui

import com.zosc.oscsync.design.Osc
import org.junit.Assert.assertEquals
import org.junit.Test

class LookTest {
    private fun numbers(text: String) = withNumerals(text).let { t -> t.spanStyles.map { s -> t.text.substring(s.start, s.end).also { assertEquals(Osc.numerals, s.item.fontFamily) } } }

    @Test
    fun onlyNumbersGetTheSharedDigits() {
        assertEquals(listOf("0.3"), numbers("差 0.3 毫秒"))
        assertEquals(listOf("+12"), numbers("+12 ms"))
        assertEquals(listOf("10"), numbers("No sound for 10 minutes, so it stopped"))
        assertEquals("nothing is lost", "a 1 b 2.5 c", withNumerals("a 1 b 2.5 c").text)
        assertEquals(emptyList<String>(), numbers("in step"))
    }
}
