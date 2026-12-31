package com.zosc.oscsync.discovery

import com.zosc.oscsync.Cast
import com.zosc.oscsync.Target
import com.zosc.oscsync.hub.HubClient
import com.zosc.oscsync.session.Failure
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.withContext
import java.io.IOException
import java.net.ConnectException
import java.net.InetSocketAddress
import java.net.Socket

/** Quick checks whether something answers, before the person is asked for permissions. */
object Probe {
    private const val AIRPLAY_PORT = 7000
    private const val TIMEOUT_MS = 2500

    /** Returns why the target cannot be reached, or null when it answers. */
    suspend fun check(target: Target): Failure? = check(target.host, target.port)

    /** Finds out what is at an address that someone typed in. Null when nothing answers. */
    suspend fun identify(address: String): Target? = identify(address, Cast.alone, ::check)

    internal suspend fun identify(address: String, alone: Boolean, probe: suspend (String, Int) -> Failure?): Target? = coroutineScope {
        val host = async { probe(address, HubClient.DEFAULT_PORT) }
        // The fake host shares a machine with other services. Never even probe AirPlay in an isolated test.
        val speaker = if (alone) null else async { probe(address, AIRPLAY_PORT) }
        when {
            host.await() == null -> Target(Target.Kind.HOST, address, address, HubClient.DEFAULT_PORT)
            speaker != null && speaker.await() == null -> Target(Target.Kind.SPEAKER, address, address, AIRPLAY_PORT)
            else -> null
        }
    }

    private suspend fun check(address: String, port: Int): Failure? = withContext(Dispatchers.IO) {
        try {
            Socket().use {
                Cast.lan.bind(it, address)
                it.connect(InetSocketAddress(address, port), TIMEOUT_MS)
            }
            null
        } catch (e: ConnectException) {
            if (e.message.orEmpty().contains("refused", ignoreCase = true)) Failure.NOT_RUNNING else Failure.UNREACHABLE
        } catch (e: IOException) {
            Failure.UNREACHABLE
        }
    }

    /** An IPv4 address or a host name. Host names help with VPNs that give every device a name. */
    fun isAddress(text: String): Boolean =
        if (text.all { it.isDigit() || it == '.' }) text.split('.').let { p -> p.size == 4 && p.all { it.toIntOrNull() in 0..255 } }
        else text.length <= 253 && text.split('.').all { it.length in 1..63 && it.all { c -> c.isLetterOrDigit() || c == '-' } && !it.startsWith('-') && !it.endsWith('-') }
}
