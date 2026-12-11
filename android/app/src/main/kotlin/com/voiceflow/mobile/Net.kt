package com.voiceflow.mobile

import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.InputStream
import java.net.HttpURLConnection
import java.net.URL
import java.util.UUID
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean

object Net {
    class HttpError(val code: Int, message: String) : Exception(message) {
        /** A refused key or an empty account. */
        val isRefusal: Boolean get() = code == 401 || code == 402 || code == 403
    }

    private val deadlines = Executors.newSingleThreadScheduledExecutor { task ->
        Thread(task, "net-deadline").apply { isDaemon = true }
    }

    fun postJson(
        url: String,
        body: JSONObject,
        headers: Map<String, String>,
        timeoutMs: Int = 90_000,
        connectTimeoutMs: Int = 15_000,
        deadlineMs: Long? = null,
        sending: Sending? = null,
    ): JSONObject {
        val conn = URL(url).openConnection() as HttpURLConnection
        sending?.opened(conn)
        conn.requestMethod = "POST"
        conn.connectTimeout = connectTimeoutMs
        conn.instanceFollowRedirects = false
        conn.readTimeout = timeoutMs
        conn.doOutput = true
        conn.setRequestProperty("Content-Type", "application/json")
        headers.forEach { (k, v) -> conn.setRequestProperty(k, v) }
        val expired = AtomicBoolean(false)
        val alarm = deadlineMs?.let {
            deadlines.schedule({ expired.set(true); conn.disconnect() }, it, TimeUnit.MILLISECONDS)
        }
        try {
            conn.outputStream.use { it.write(body.toString().toByteArray(Charsets.UTF_8)) }
            return readResponse(conn)
        } catch (e: Exception) {
            if (expired.get()) throw HttpError(408, "HTTP 408: no answer within $deadlineMs ms")
            throw e
        } finally {
            alarm?.cancel(false)
            conn.disconnect()
            sending?.closed(conn)
        }
    }

    fun getTextOrNull(url: String, timeoutMs: Int): String? = runCatching {
        val conn = URL(url).openConnection() as HttpURLConnection
        try {
            conn.connectTimeout = timeoutMs
            conn.readTimeout = timeoutMs
            conn.instanceFollowRedirects = false
            conn.useCaches = false
            conn.setRequestProperty("Accept", "application/json")
            if (conn.responseCode == 200) conn.inputStream.bufferedReader().use { it.readText() } else null
        } finally {
            conn.disconnect()
        }
    }.getOrNull()

    fun postJsonForAudioStream(
        url: String,
        body: JSONObject,
        headers: Map<String, String>,
        timeoutMs: Int = 30_000,
        connectTimeoutMs: Int = 15_000,
        onConnection: (HttpURLConnection) -> Unit = {},
        onStream: (InputStream) -> Unit,
    ) {
        val conn = URL(url).openConnection() as HttpURLConnection
        onConnection(conn)
        conn.requestMethod = "POST"
        conn.connectTimeout = connectTimeoutMs
        conn.instanceFollowRedirects = false
        conn.readTimeout = timeoutMs
        conn.doOutput = true
        conn.setRequestProperty("Content-Type", "application/json")
        headers.forEach { (k, v) -> conn.setRequestProperty(k, v) }
        try {
            conn.outputStream.use { it.write(body.toString().toByteArray(Charsets.UTF_8)) }
            val code = conn.responseCode
            val contentType = conn.contentType ?: ""
            if (code !in 200..299 || !contentType.lowercase().startsWith("audio/")) {
                val errBody = (if (code in 200..299) conn.inputStream else conn.errorStream)
                    ?.bufferedReader()?.readText() ?: ""
                throw HttpError(if (code in 200..299) 502 else code, formatErrorMessage(code, errBody))
            }
            conn.inputStream.use(onStream)
        } finally {
            conn.disconnect()
        }
    }

    fun postMultipart(
        url: String,
        fields: Map<String, String>,
        file: File,
        fileField: String,
        mimeType: String,
        headers: Map<String, String>,
        sending: Sending? = null,
    ): JSONObject {
        val boundary = "voiceflow-${UUID.randomUUID().toString().replace("-", "")}"
        val out = ByteArrayOutputStream()
        fun line(s: String) = out.write((s + "\r\n").toByteArray(Charsets.UTF_8))
        fields.forEach { (name, value) ->
            line("--$boundary")
            line("Content-Disposition: form-data; name=\"$name\"")
            line("")
            line(value)
        }
        line("--$boundary")
        line("Content-Disposition: form-data; name=\"$fileField\"; filename=\"${file.name}\"")
        line("Content-Type: $mimeType")
        line("")
        out.write(file.readBytes())
        line("")
        line("--$boundary--")

        val conn = URL(url).openConnection() as HttpURLConnection
        sending?.opened(conn)
        conn.requestMethod = "POST"
        conn.connectTimeout = 15_000
        conn.instanceFollowRedirects = false
        conn.readTimeout = 90_000
        conn.doOutput = true
        conn.setRequestProperty("Content-Type", "multipart/form-data; boundary=$boundary")
        headers.forEach { (k, v) -> conn.setRequestProperty(k, v) }
        try {
            conn.outputStream.use { it.write(out.toByteArray()) }
            return readResponse(conn)
        } finally {
            conn.disconnect()
            sending?.closed(conn)
        }
    }

    private fun readResponse(conn: HttpURLConnection): JSONObject {
        val code = conn.responseCode
        val body = (if (code in 200..299) conn.inputStream else conn.errorStream)
            ?.bufferedReader()?.readText() ?: ""
        if (code !in 200..299) {
            throw HttpError(code, formatErrorMessage(code, body))
        }
        return try {
            JSONObject(body)
        } catch (_: Exception) {
            JSONObject()
        }
    }

    private fun formatErrorMessage(code: Int, body: String): String {
        val message = try {
            JSONObject(body).optJSONObject("error")?.optString("message")?.takeIf { it.isNotBlank() } ?: body
        } catch (_: Exception) {
            body
        }
        return "HTTP $code: ${message.take(300)}"
    }
}
