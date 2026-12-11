package com.voiceflow.mobile

import android.media.MediaPlayer
import java.io.File

class LocalAudioPlayer {
    private var player: MediaPlayer? = null
    var activeId: String? = null
        private set

    fun toggle(id: String, file: File, onStateChanged: () -> Unit, onError: (String) -> Unit) {
        if (activeId == id) {
            stop()
            onStateChanged()
            return
        }
        stop()
        if (!file.exists()) {
            onError("Audio file missing")
            onStateChanged()
            return
        }
        try {
            val mp = MediaPlayer().apply {
                setDataSource(file.absolutePath)
                setOnCompletionListener {
                    stop()
                    onStateChanged()
                }
                setOnErrorListener { _, _, _ ->
                    stop()
                    onError("Could not play recording")
                    onStateChanged()
                    true
                }
                prepare()
                start()
            }
            player = mp
            activeId = id
            onStateChanged()
        } catch (_: Exception) {
            stop()
            onError("Could not play recording")
            onStateChanged()
        }
    }

    fun stop() {
        activeId = null
        val mp = player
        player = null
        runCatching { mp?.stop() }
        runCatching { mp?.release() }
    }
}
