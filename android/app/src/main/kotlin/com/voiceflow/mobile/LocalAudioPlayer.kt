package com.voiceflow.mobile

import android.media.MediaPlayer
import java.io.File

class LocalAudioPlayer {
    private var player: MediaPlayer? = null
    var activeId: String? = null
        private set

    /** Plays the files one after the other, or stops when this id is already playing. */
    fun toggle(id: String, files: List<File>, onStateChanged: () -> Unit, onError: (String) -> Unit) {
        if (activeId == id) {
            stop()
            onStateChanged()
            return
        }
        play(id, files, onStateChanged, onError)
    }

    private fun play(id: String, files: List<File>, onStateChanged: () -> Unit, onError: (String) -> Unit) {
        stop()
        val file = files.firstOrNull()
        if (file?.exists() != true) {
            onError("Audio file missing")
            onStateChanged()
            return
        }
        try {
            val mp = MediaPlayer().apply {
                setDataSource(file.absolutePath)
                setOnCompletionListener {
                    if (files.size > 1) return@setOnCompletionListener play(id, files.drop(1), onStateChanged, onError)
                    this@LocalAudioPlayer.stop()
                    onStateChanged()
                }
                setOnErrorListener { _, _, _ ->
                    this@LocalAudioPlayer.stop()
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
