package com.voiceflow.mobile

import java.io.File

sealed class QueueEvent {
    data class Transcribed(val item: QueueItem, val text: String) : QueueEvent()
    data class NothingHeard(val item: QueueItem) : QueueEvent()
    data class Failed(val item: QueueItem, val reason: String) : QueueEvent()
    data class Stopped(val item: QueueItem) : QueueEvent()
    data class Offline(val item: QueueItem, val pendingCount: Int) : QueueEvent()
    data class MissingKey(val pendingCount: Int) : QueueEvent()
}

sealed class SentAgain {
    data class Words(val text: String) : SentAgain()
    data class Failed(val reason: String) : SentAgain()
}

object DictationProcessor {
    /** Sends kept audio once more and returns the words as one text. It changes nothing that is saved. */
    fun sendAgain(files: List<File>, config: DictationConfig, sending: Sending, transcribe: (File) -> String): SentAgain {
        val words = try {
            files.map { file -> sending.run { transcribe(file) }.trim() }.filter { it.isNotEmpty() }
        } catch (_: SendingStopped) {
            return SentAgain.Failed(SendingStopped.MESSAGE)
        } catch (e: Net.HttpError) {
            return SentAgain.Failed(Transcriber.humanError(config.provider, e))
        } catch (_: Exception) {
            return SentAgain.Failed("No connection. The recording is still here")
        }
        return if (words.isEmpty()) SentAgain.Failed("No words heard") else SentAgain.Words(words.joinToString("\n\n"))
    }

    fun drain(
        repository: QueueRepository,
        claimer: QueueClaimer,
        config: DictationConfig?,
        predicate: (QueueItem) -> Boolean,
        transcribe: (File, QueueItem, DictationConfig, Sending) -> String,
        onEvent: (QueueEvent) -> Unit,
    ) {
        val candidates = repository.queue().filter { it.status == QueueStatus.PENDING && predicate(it) }
        if (candidates.isEmpty()) return
        if (config == null) {
            candidates.forEach { repository.markPending(it.id, "Add your OpenRouter key in Settings or sync with Mac") }
            onEvent(QueueEvent.MissingKey(candidates.size))
            return
        }
        for (snapshot in candidates) {
            val sending = claimer.tryClaim(snapshot.id) ?: continue
            try {
                val current = repository.queue().firstOrNull { it.id == snapshot.id } ?: continue
                if (current.status != QueueStatus.PENDING) continue
                if (repository.isDelivered(current)) {
                    repository.settle(current.id)
                    continue
                }
                val file = File(current.file)
                if (!file.exists()) {
                    repository.dequeue(current.id)
                    continue
                }
                val text = try {
                    sending.run { transcribe(file, current, config, sending) }
                } catch (_: SendingStopped) {
                    repository.markFailed(current.id, SendingStopped.MESSAGE)
                    onEvent(QueueEvent.Stopped(current))
                    return
                } catch (e: Net.HttpError) {
                    val reason = Transcriber.humanError(config.provider, e)
                    repository.markFailed(current.id, reason)
                    onEvent(QueueEvent.Failed(current, reason))
                    if (e.code == 401 || e.code == 402 || e.code == 403 || e.code == 429) return
                    continue
                } catch (_: Exception) {
                    repository.markPending(current.id, "Offline, waiting for connection")
                    val remaining = repository.queue().count { it.status == QueueStatus.PENDING }
                    onEvent(QueueEvent.Offline(current, remaining))
                    return
                }
                if (text.isBlank()) {
                    claimer.forget(current.id)
                    repository.settle(current.id)
                    onEvent(QueueEvent.NothingHeard(current))
                    continue
                }
                try {
                    onEvent(QueueEvent.Transcribed(current, text))
                } catch (_: Exception) {
                    val reason = "The words could not be saved"
                    runCatching { repository.markFailed(current.id, reason) }
                    onEvent(QueueEvent.Failed(current, reason))
                    continue
                }
                repository.settle(current.id)
                claimer.forget(current.id)
            } finally {
                claimer.release(snapshot.id)
            }
        }
    }
}
