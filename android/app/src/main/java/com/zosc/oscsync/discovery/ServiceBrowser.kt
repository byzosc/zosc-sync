package com.zosc.oscsync.discovery

import android.content.Context
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import java.io.IOException
import java.net.DatagramPacket
import java.net.Inet4Address
import java.net.InetAddress
import java.net.MulticastSocket
import java.net.NetworkInterface
import java.net.SocketTimeoutException
import java.util.concurrent.locks.LockSupport

/**
 * Finds DNS-SD services on the local network.
 *
 * Two ways run side by side, because each one fails on some phones: Android's own NsdManager, and plain
 * multicast DNS on a socket. What the socket hears is trusted more, since it notices when a device is gone.
 *
 * [onChange] is called on a background thread or on the main thread, one call at a time.
 */
class ServiceBrowser(
    context: Context,
    private val types: List<String>,
    private val onChange: (List<Service>) -> Unit,
    private val log: (String) -> Unit = {}
) {
    private companion object {
        const val RESOLVE_MS = 5000L
    }

    private val app = context.applicationContext
    private val main = Handler(Looper.getMainLooper())
    private val lock = Any()

    // Guarded by lock.
    private val cache = MdnsCache(types.toSet())
    private val system = LinkedHashMap<Pair<String, String>, Service>()
    private var published: List<Service> = emptyList()
    private val toResolve = ArrayDeque<NsdServiceInfo>()
    private var resolving = false
    private var resolveTurn = 0

    @Volatile
    private var running = false
    @Volatile
    private var socket: MulticastSocket? = null
    private var thread: Thread? = null
    private var multicastLock: WifiManager.MulticastLock? = null
    private var nsd: NsdManager? = null
    private val nsdListeners = ArrayList<NsdManager.DiscoveryListener>()

    fun start() {
        if (running) return
        running = true
        startNsd()
        // Without this lock most phones drop incoming multicast packets.
        multicastLock = (app.getSystemService(Context.WIFI_SERVICE) as WifiManager).createMulticastLock("oscsync-mdns").apply {
            setReferenceCounted(false)
            runCatching { acquire() }
        }
        thread = Thread(::browse, "mdns").also { it.start() }
    }

    fun stop() {
        if (!running) return
        running = false
        stopNsd()
        thread?.interrupt()
        thread = null
        runCatching { socket?.close() }
        runCatching { multicastLock?.release() }
    }

    /** Starts over on the network the phone is on now. What was found so far stays until it expires. */
    fun refresh() {
        runCatching { socket?.close() }
        thread?.let { LockSupport.unpark(it) }
    }

    private fun publish() {
        synchronized(lock) {
            if (!running) return
            val heard = cache.services()
            val keys = heard.map { it.type to it.name }.toSet()
            val all = heard + system.filterKeys { it !in keys }.values
            if (all == published) return
            published = all
            onChange(all)
        }
    }

    // ---- NsdManager ----

    private fun startNsd() {
        val manager = app.getSystemService(Context.NSD_SERVICE) as? NsdManager ?: return
        nsd = manager
        for (type in types) {
            val l = object : NsdManager.DiscoveryListener {
                override fun onServiceFound(info: NsdServiceInfo) {
                    synchronized(lock) { toResolve.addLast(info) }
                    resolveNext()
                }

                override fun onServiceLost(info: NsdServiceInfo) {
                    synchronized(lock) { system.remove(type to info.serviceName) }
                    publish()
                }

                override fun onStartDiscoveryFailed(serviceType: String, errorCode: Int) = log("NSD could not start for $type: $errorCode")
                override fun onStopDiscoveryFailed(serviceType: String, errorCode: Int) = Unit
                override fun onDiscoveryStarted(serviceType: String) = Unit
                override fun onDiscoveryStopped(serviceType: String) = Unit
            }
            try {
                manager.discoverServices(type, NsdManager.PROTOCOL_DNS_SD, l)
                nsdListeners.add(l)
            } catch (e: RuntimeException) {
                log("NSD is not available: ${e.message}")
            }
        }
    }

    private fun stopNsd() {
        for (l in nsdListeners) runCatching { nsd?.stopServiceDiscovery(l) }
        nsdListeners.clear()
        nsd = null
    }

    /**
     * Asks for the addresses of one service after the other, because before Android 14 the system refuses to do
     * more at once. It may also never answer, when the service is gone by then, so there is a time limit.
     */
    private fun resolveNext() {
        val manager = nsd ?: return
        val (info, turn) = synchronized(lock) {
            if (resolving || !running) return
            val next = toResolve.removeFirstOrNull() ?: return
            resolving = true
            next to ++resolveTurn
        }
        fun done() {
            synchronized(lock) {
                if (turn != resolveTurn) return
                resolving = false
            }
            resolveNext()
        }
        val listener = object : NsdManager.ResolveListener {
            override fun onServiceResolved(resolved: NsdServiceInfo) {
                add(resolved)
                done()
            }

            override fun onResolveFailed(serviceInfo: NsdServiceInfo, errorCode: Int) {
                if (errorCode != NsdManager.FAILURE_ALREADY_ACTIVE) return done()
                // Someone else is resolving, perhaps the browser before this one.
                main.postDelayed({
                    synchronized(lock) { toResolve.addLast(serviceInfo) }
                    done()
                }, 1000)
            }
        }
        try {
            @Suppress("DEPRECATION")
            manager.resolveService(info, listener)
        } catch (e: RuntimeException) {
            log("NSD could not resolve a service: ${e.message}")
            return done()
        }
        main.postDelayed({
            if (Build.VERSION.SDK_INT >= 34 && synchronized(lock) { resolving && turn == resolveTurn }) runCatching { manager.stopServiceResolution(listener) }
            done()
        }, RESOLVE_MS)
    }

    private fun add(info: NsdServiceInfo) {
        // The resolved type comes back with stray dots, for example "._airplay._tcp".
        val type = types.firstOrNull { it.equals(info.serviceType?.trim('.'), ignoreCase = true) } ?: return
        @Suppress("DEPRECATION")
        val all = if (Build.VERSION.SDK_INT >= 34) info.hostAddresses else listOfNotNull(info.host)
        val ips = all.sortedBy { if (it is Inet4Address) 0 else 1 }.mapNotNull { it.hostAddress }
        if (ips.isEmpty() || info.port == 0) return
        val txt = info.attributes.entries.associate { (k, v) -> k.lowercase() to String(v ?: ByteArray(0), Charsets.UTF_8) }
        synchronized(lock) { system[type to info.serviceName] = Service(type, info.serviceName, ips, info.port, txt) }
        publish()
    }

    // ---- Plain multicast DNS ----

    private fun browse() {
        val group = InetAddress.getByName("224.0.0.251")
        val buffer = ByteArray(9000)
        while (running) {
            var direct = false
            val s = try {
                open(5353, group)
            } catch (e: IOException) {
                // Port 5353 is taken: use any port and ask for direct answers.
                direct = true
                try {
                    open(0, group)
                } catch (e2: IOException) {
                    log("mDNS socket failed: ${e2.message}")
                    if (!pause(3000)) return
                    continue
                }
            }
            socket = s
            try {
                var nextQuery = 0L
                while (running) {
                    val now = SystemClock.elapsedRealtime()
                    if (now >= nextQuery) {
                        nextQuery = now + 2000
                        val q = synchronized(lock) {
                            cache.expire(now).forEach(system::remove)
                            cache.query(direct)
                        }
                        s.send(DatagramPacket(q, q.size, group, 5353))
                        publish()
                    }
                    val p = DatagramPacket(buffer, buffer.size)
                    try {
                        s.receive(p)
                    } catch (e: SocketTimeoutException) {
                        continue
                    }
                    synchronized(lock) { cache.accept(buffer.copyOf(p.length), SystemClock.elapsedRealtime()).forEach(system::remove) }
                    publish()
                }
            } catch (e: IOException) {
                // The network went away. Open a new socket on whatever comes next.
                if (running && !pause(1000)) return
            } finally {
                runCatching { s.close() }
            }
        }
    }

    private fun open(port: Int, group: InetAddress): MulticastSocket {
        val s = MulticastSocket(port) // sets SO_REUSEADDR before it binds
        try {
            s.timeToLive = 255
            s.soTimeout = 1000
            LocalNetwork.wifiInterface()?.let { s.networkInterface = it }
            @Suppress("DEPRECATION")
            s.joinGroup(group)
        } catch (e: IOException) {
            s.close()
            throw e
        }
        return s
    }

    private fun pause(ms: Long): Boolean {
        LockSupport.parkNanos(ms * 1_000_000)
        return running && !Thread.currentThread().isInterrupted
    }
}

object LocalNetwork {
    fun wifiInterface(): NetworkInterface? {
        val up = interfaces()
        return up.firstOrNull { it.name.equals("wlan0", ignoreCase = true) }
            ?: up.firstOrNull { n -> n.inetAddresses.asSequence().any { it is Inet4Address && it.isSiteLocalAddress } }
    }

    /** A computer often has several addresses (virtual machines, VPN). Prefers one on a network this phone is on. */
    fun reachable(addresses: List<String>): String {
        val mine = interfaces().flatMap { it.interfaceAddresses }.filter { it.address is Inet4Address }
            .map { toInt(it.address.address) to it.networkPrefixLength.toInt() }
        return pick(addresses, mine)
    }

    internal fun pick(addresses: List<String>, mine: List<Pair<Int, Int>>): String =
        addresses.firstOrNull { onLink(it, mine) } ?: addresses.first()

    /** Whether [address] is on one of the networks [mine], given as address and prefix length. */
    fun onLink(address: String, mine: List<Pair<Int, Int>>): Boolean {
        val ip = parse(address) ?: return false
        return mine.any { (net, prefix) -> prefix in 1..32 && (ip xor net) ushr (32 - prefix) == 0 }
    }

    private fun parse(a: String): Int? {
        val p = a.split('.').map { it.toIntOrNull() ?: return null }
        return if (p.size == 4 && p.all { it in 0..255 }) toInt(ByteArray(4) { p[it].toByte() }) else null
    }

    fun toInt(b: ByteArray) = b.fold(0) { acc, x -> (acc shl 8) or (x.toInt() and 0xFF) }

    private fun interfaces(): List<NetworkInterface> = try {
        NetworkInterface.getNetworkInterfaces()?.toList().orEmpty().filter { it.isUp && !it.isLoopback }
    } catch (e: IOException) {
        emptyList()
    }
}
