package com.voiceflow.mobile

import org.junit.Assert.*
import org.junit.Test
import kotlin.math.abs

class SurfaceTest {
    private fun WaveDotsModel.run(seconds: Double, voice: Float) = repeat((seconds * 60).toInt()) { step(1.0 / 60, voice) }

    private fun WaveDotsModel.height(): Float = (0..48).map { lines(it / 48f) }.maxOf { maxOf(abs(it.first), abs(it.second)) }

    @Test
    fun theWavesFollowTheVoiceWhileListening() {
        val quiet = WaveDotsModel().apply { mode = WaveDotsMode.LISTENING; run(2.0, 0f) }
        val loud = WaveDotsModel().apply { mode = WaveDotsMode.LISTENING; run(2.0, 1f) }
        assertEquals(0.28f, quiet.envelope, 0.01f)
        assertEquals(1f, loud.envelope, 0.01f)
        assertEquals(1f, loud.growth, 0.01f)
    }

    @Test
    fun theWavesMoveOnTheirOwnWhileTranscribing() {
        val model = WaveDotsModel().apply { mode = WaveDotsMode.THINKING; run(1.0, 0f) }
        val before = model.lines(0.25f)
        model.run(0.3, 0f)
        assertNotEquals(before, model.lines(0.25f))
        assertTrue(model.height() > 0.2f)
    }

    @Test
    fun theDotsComeToRestAndStopDrawing() {
        val model = WaveDotsModel().apply { mode = WaveDotsMode.LISTENING; run(1.0, 1f) }
        model.mode = WaveDotsMode.REST
        model.run(3.0, 1f)
        assertEquals(0f, model.envelope)
        assertEquals(0f, model.growth)
        assertFalse(model.animates)
    }

    @Test
    fun theWavesAlwaysPassThroughTheDots() {
        val model = WaveDotsModel().apply { mode = WaveDotsMode.LISTENING; run(1.7, 0.8f) }
        for (dot in listOf(0f, 0.5f, 1f)) {
            assertEquals(0f, model.lines(dot).first, 0.001f)
            assertEquals(0f, model.lines(dot).second, 0.001f)
        }
    }

    @Test
    fun ordinarySpeechOnAPhoneMicrophoneFillsTheWave() {
        assertEquals(0f, VoiceLevel.fromMicrophone(0.005f))
        assertTrue(VoiceLevel.fromMicrophone(0.1f) > 0.6f)
        assertEquals(1f, VoiceLevel.fromMicrophone(0.6f))
    }

    @Test
    fun theHistoryChipsSplitWordsFromRecordingsThatWereNotSent() {
        val pasted = DictationEntry("1", "", "", "pasted words", "pasted", true)
        val kept = DictationEntry("2", "", "", "kept words", "kept", true)
        assertEquals(listOf(pasted, kept), HistoryFilter.ALL.pick(listOf(pasted, kept)))
        assertEquals(listOf(kept), HistoryFilter.KEPT.pick(listOf(pasted, kept)))
        assertEquals(emptyList<DictationEntry>(), HistoryFilter.FAILED.pick(listOf(pasted, kept)))
        assertEquals(listOf(true, false, true), HistoryFilter.entries.map { it.showsRecordings })
    }

    @Test
    fun aSearchFindsEveryWordAnywhereInTheRow() {
        val rows = listOf(
            Choice("openai/gpt-transcribe", "OpenAI: GPT Transcribe", "0.5¢ a minute"),
            Choice("google/gemini-3.5-transcribe", "Google: Gemini 3.5 Transcribe", "0.6¢ a minute", "no special words"),
        )
        fun found(query: String) = Choice.filter(rows, query).map { it.id }
        assertEquals(rows.map { it.id }, found("  "))
        assertEquals(listOf("google/gemini-3.5-transcribe"), found("transcribe GEMINI"))
        assertEquals(listOf("openai/gpt-transcribe"), found("openai/gpt"))
        assertEquals(emptyList<String>(), found("whisper"))
        assertEquals("openai/whisper-9", VoiceSettings.typedModel("openai/whisper-9")!!.id)
        assertNull(VoiceSettings.typedModel("whisper"))
    }

    @Test
    fun chatModelsShowTheirPriceAndTheChosenOneIsAlwaysListed() {
        val models = ChatModels.parse(
            """{"data":[{"id":"b/two","name":"Two","pricing":{"prompt":"0.000003","completion":"0.000015"}},
               {"id":"a/one","name":"One","pricing":{"prompt":"0","completion":"0"}},{"id":"c/router","name":"Auto","pricing":{"prompt":"-1","completion":"-1"}}]}""",
        )
        assertEquals(listOf("Auto", "One", "Two"), models.map { it.title })
        assertEquals(listOf("", "free", "$3.00 in · $15.00 out per million tokens"), models.map { it.detail })
        assertEquals(emptyList<Choice>(), ChatModels.parse("not json"))
        assertEquals("x/unknown", ChatModels.including("x/unknown").single().id)
    }
}
