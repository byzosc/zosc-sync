package com.zosc.oscsync.discovery

import android.content.Context
import android.net.ConnectivityManager
import android.net.LinkProperties
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import java.io.IOException
import java.net.DatagramSocket
import java.net.Inet4Address
import java.net.Socket
import java.util.concurrent.ConcurrentHashMap

/**
 * Knows the Wi-Fi and Ethernet networks this phone is on.
 *
 * Android sends traffic over mobile data when Wi-Fi has no internet, and then nothing at home can be reached,
 * although the speaker is right there. [bind] ties a socket to the network that the address belongs to.
 */
class Lan(context: Context, private val onChange: () -> Unit) {
    private val manager = context.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
    private val networks = ConcurrentHashMap<Network, List<Pair<Int, Int>>>()
    private var callback: ConnectivityManager.NetworkCallback? = null

    /** Goes up whenever the phone joins or leaves a network. */
    @Volatile
    var changes = 0
        private set

    fun start() {
        if (callback != null) return
        val c = object : ConnectivityManager.NetworkCallback() {
            override fun onLinkPropertiesChanged(network: Network, link: LinkProperties) {
                val now = link.linkAddresses.filter { it.address is Inet4Address }
                    .map { LocalNetwork.toInt(it.address.address) to it.prefixLength }
                if (networks.put(network, now) != now) changed()
            }

            override fun onLost(network: Network) {
                networks.remove(network)
                changed()
            }
        }
        // No capabilities asked for: a router without internet is good enough.
        val request = NetworkRequest.Builder().clearCapabilities()
            .addTransportType(NetworkCapabilities.TRANSPORT_WIFI)
            .addTransportType(NetworkCapabilities.TRANSPORT_ETHERNET)
            .build()
        manager.registerNetworkCallback(request, c)
        callback = c
    }

    fun stop() {
        callback?.let { runCatching { manager.unregisterNetworkCallback(it) } }
        callback = null
        networks.clear()
    }

    private fun changed() {
        changes++
        onChange()
    }

    val connected: Boolean get() = networks.values.any { it.isNotEmpty() }

    private fun networkOf(address: String): Network? =
        networks.entries.firstOrNull { LocalNetwork.onLink(address, it.value) }?.key

    /** Does nothing for an address that is not on a local network, such as one behind a VPN. */
    fun bind(socket: Socket, address: String) {
        try {
            networkOf(address)?.bindSocket(socket)
        } catch (e: IOException) {
            // A VPN may forbid it. The normal route is still worth a try.
        }
    }

    fun bind(socket: DatagramSocket, address: String) {
        try {
            networkOf(address)?.bindSocket(socket)
        } catch (e: IOException) {
            // See above.
        }
    }
}
