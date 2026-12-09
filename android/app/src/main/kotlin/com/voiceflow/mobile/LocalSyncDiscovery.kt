package com.voiceflow.mobile

import android.content.Context
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.os.Build
import java.net.Inet4Address
import java.net.InetAddress
import java.util.concurrent.Callable
import java.util.concurrent.CopyOnWriteArraySet
import java.util.concurrent.CountDownLatch
import java.util.concurrent.ExecutorCompletionService
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

object LocalSyncDiscovery {
    fun filterIpv4(addresses: Iterable<InetAddress>): List<String> =
        addresses.filterIsInstance<Inet4Address>().mapNotNull { it.hostAddress?.takeIf(String::isNotBlank) }

    fun ipv4FromServiceInfo(info: NsdServiceInfo): List<String> {
        @Suppress("DEPRECATION")
        val addresses = if (Build.VERSION.SDK_INT >= 34) info.hostAddresses else listOfNotNull(info.host)
        return filterIpv4(addresses)
    }

    fun recordResolvedAddresses(
        addresses: Iterable<InetAddress>,
        hosts: MutableSet<String>,
        found: CountDownLatch,
    ): Int {
        val ipv4 = filterIpv4(addresses)
        var added = 0
        for (addr in ipv4) {
            if (hosts.add(addr)) added++
        }
        if (ipv4.isNotEmpty()) {
            found.countDown()
        }
        return added
    }

    fun subnetCandidates(ipBytes: ByteArray, prefixLength: Int): List<String> {
        if (ipBytes.size != 4) return emptyList()
        val bits = prefixLength.coerceAtLeast(24)
        if (bits > 30) return emptyList()
        val own = ipBytes.fold(0L) { value, byte -> (value shl 8) or (byte.toLong() and 255) }
        val mask = (0xffffffffL shl (32 - bits)) and 0xffffffffL
        val base = own and mask
        val count = 1L shl (32 - bits)
        val out = ArrayList<String>((count - 2).toInt().coerceAtLeast(0))
        for (ip in base + 1 until base + count - 1) {
            if (ip == own) continue
            out.add((3 downTo 0).joinToString(".") { ((ip shr (it * 8)) and 255).toString() })
        }
        return out
    }

    fun findPairedHost(context: Context, port: String, token: String): String? {
        val cm = context.getSystemService(ConnectivityManager::class.java)
        @Suppress("DEPRECATION")
        val wifiNetworks = cm.allNetworks.filter { net ->
            val caps = cm.getNetworkCapabilities(net)
            caps != null &&
                caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) &&
                !caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN)
        }
        val networks = if (wifiNetworks.isNotEmpty()) {
            wifiNetworks
        } else {
            listOfNotNull(cm.activeNetwork).filter { net ->
                cm.getNetworkCapabilities(net)?.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) == true
            }
        }
        val candidates = networks.flatMap { net ->
            cm.getLinkProperties(net)?.linkAddresses.orEmpty()
                .filter { it.address is Inet4Address }
                .flatMap { subnetCandidates(it.address.address, it.prefixLength) }
        }.distinct().take(254)
        if (candidates.isEmpty()) return null
        val executor = Executors.newFixedThreadPool(16)
        val completions = ExecutorCompletionService<String?>(executor)
        try {
            candidates.forEach { host ->
                completions.submit(Callable {
                    if (SyncIdentity.verify(host, port, token, 500)) host else null
                })
            }
            val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(10)
            repeat(candidates.size) {
                val remaining = deadline - System.nanoTime()
                if (remaining <= 0) return null
                val future = completions.poll(remaining, TimeUnit.NANOSECONDS) ?: return null
                future.get()?.let { return it }
            }
        } finally {
            executor.shutdownNow()
        }
        return null
    }

    fun hosts(context: Context): List<String> {
        val manager = context.getSystemService(Context.NSD_SERVICE) as NsdManager
        val hosts = CopyOnWriteArraySet<String>()
        val found = CountDownLatch(1)
        val listener = object : NsdManager.DiscoveryListener {
            override fun onDiscoveryStarted(type: String) {}
            override fun onDiscoveryStopped(type: String) {}
            override fun onStartDiscoveryFailed(type: String, code: Int) { found.countDown() }
            override fun onStopDiscoveryFailed(type: String, code: Int) {}
            override fun onServiceLost(info: NsdServiceInfo) {}
            override fun onServiceFound(info: NsdServiceInfo) {
                @Suppress("DEPRECATION")
                manager.resolveService(info, object : NsdManager.ResolveListener {
                    override fun onResolveFailed(info: NsdServiceInfo, code: Int) {}
                    override fun onServiceResolved(info: NsdServiceInfo) {
                        val ipv4 = ipv4FromServiceInfo(info)
                        ipv4.forEach(hosts::add)
                        if (ipv4.isNotEmpty()) found.countDown()
                    }
                })
            }
        }
        try {
            manager.discoverServices("_voiceflow-sync._tcp.", NsdManager.PROTOCOL_DNS_SD, listener)
            found.await(2, TimeUnit.SECONDS)
        } finally {
            runCatching { manager.stopServiceDiscovery(listener) }
        }
        return hosts.toList()
    }
}
