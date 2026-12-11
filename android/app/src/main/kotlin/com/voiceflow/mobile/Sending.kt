package com.voiceflow.mobile

import java.net.HttpURLConnection
import java.util.concurrent.CancellationException
import java.util.concurrent.ExecutionException
import java.util.concurrent.FutureTask
import kotlin.concurrent.thread

class SendingStopped : Exception(MESSAGE) {
    companion object { const val MESSAGE = "Sending stopped" }
}

/**
 * Everything one transcription has in flight, so that a tap ends it at once, even a request that hangs.
 * `spoken` holds the pieces that were sent while the recording was still running.
 */
class Sending(val spoken: SpokenPieces? = null) {
    private val lock = Any()
    private val connections = HashSet<HttpURLConnection>()
    private var task: FutureTask<*>? = null

    @Volatile
    var stopped = false
        private set

    fun opened(connection: HttpURLConnection) = synchronized(lock) {
        if (stopped) throw SendingStopped()
        connections.add(connection)
        Unit
    }

    fun closed(connection: HttpURLConnection) = synchronized(lock) {
        connections.remove(connection)
        Unit
    }

    /** Runs the request off the caller's thread, so the caller returns the moment it is stopped. */
    fun <T> run(request: () -> T): T {
        val work = FutureTask(request)
        synchronized(lock) {
            if (stopped) throw SendingStopped()
            task = work
        }
        thread(isDaemon = true, name = "transcription") { work.run() }
        return try {
            waitFor(work)
        } catch (_: CancellationException) {
            throw SendingStopped()
        } catch (e: ExecutionException) {
            throw if (stopped) SendingStopped() else e.cause ?: e
        }
    }

    /** A screen that closes interrupts its queue thread. The words still have to land, so only `stop` ends the wait. */
    private fun <T> waitFor(work: FutureTask<T>): T {
        var interrupted = false
        try {
            while (true) {
                try {
                    return work.get()
                } catch (_: InterruptedException) {
                    interrupted = true
                }
            }
        } finally {
            if (interrupted) Thread.currentThread().interrupt()
        }
    }

    fun stop() {
        val open = synchronized(lock) {
            stopped = true
            task?.cancel(true)
            connections.toList().also { connections.clear() }
        }
        spoken?.stop()
        if (open.isNotEmpty()) {
            thread(isDaemon = true, name = "stop-sending") { open.forEach { runCatching { it.disconnect() } } }
        }
    }
}
