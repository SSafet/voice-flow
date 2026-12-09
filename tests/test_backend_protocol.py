import base64
import io
import json
import sys
import tempfile
import unittest
import wave
from pathlib import Path
from unittest import mock

import numpy as np

from voice_flow import backend
from voice_flow.cleaner import Cleaner
from voice_flow.transcriber import Transcriber


class _Local:
    is_loaded = True
    last_rate = None

    def load(self):
        pass

    def transcribe(self, audio, sample_rate=16000):
        type(self).last_rate = sample_rate
        return "hello"


class _Cleaner:
    is_loaded = True
    last_kwargs = None

    def load(self):
        pass

    def clean(self, raw, **kwargs):
        type(self).last_kwargs = kwargs
        return raw


class _Output(io.StringIO):
    def reconfigure(self, **kwargs):
        pass


def _run(command):
    return _run_commands([command])


def _run_commands(commands):
    stdin = io.StringIO("".join(json.dumps(command) + "\n" for command in commands))
    stdout = _Output()
    with (
        mock.patch.object(backend, "Transcriber", _Local),
        mock.patch.object(backend, "Cleaner", _Cleaner),
        mock.patch.object(sys, "stdin", stdin),
        mock.patch.object(sys, "stdout", stdout),
    ):
        backend.main()
    return [json.loads(line) for line in stdout.getvalue().splitlines()]


def _audio():
    pcm = np.ones(2000, dtype=np.int16)
    return base64.b64encode(pcm.tobytes()).decode()


class BackendProtocolTests(unittest.TestCase):
    def setUp(self):
        _Cleaner.last_kwargs = None
        _Local.last_rate = None

    def test_non_object_commands_do_not_kill_worker(self):
        for command in (None, [], "ping", 1, True):
            with self.subTest(command=command):
                events = _run_commands([command, {"cmd": "ping"}])
                self.assertEqual(events[-1], {"event": "pong"})

    def test_invalid_sample_rate_is_contained_and_correlated(self):
        for rate in ("bad", {}, [], -1, 0, True, 16000.5):
            with self.subTest(rate=rate):
                events = _run_commands([{
                    "cmd": "transcribe", "request_id": "invalid-rate",
                    "sample_rate": rate, "audio_b64": _audio(),
                }, {"cmd": "ping"}])
                self.assertEqual(events[-2]["event"], "error")
                self.assertEqual(events[-2]["request_id"], "invalid-rate")
                self.assertEqual(events[-1], {"event": "pong"})

    def test_base64_precedence_preserves_unused_file(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "unused.wav"
            path.write_bytes(b"untouched")
            events = _run({"cmd": "transcribe", "audio_b64": _audio(), "audio_path": str(path)})
            self.assertEqual(events[-1]["event"], "result")
            self.assertEqual(path.read_bytes(), b"untouched")

    def test_invalid_path_does_not_kill_worker_during_cleanup(self):
        for path in (["invalid"], {"path": "invalid"}, 1):
            with self.subTest(path=path):
                events = _run_commands([{"cmd": "transcribe", "audio_path": path}, {"cmd": "ping"}])
                self.assertEqual(events[-2]["event"], "error")
                self.assertEqual(events[-1], {"event": "pong"})

    def test_invalid_base64_is_not_silently_transcribed(self):
        events = _run({"cmd": "transcribe", "audio_b64": "!!!!" + _audio()})
        self.assertEqual(events[-1]["event"], "error")

    def test_wav_uses_file_rate_and_removes_consumed_file(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "audio.wav"
            with wave.open(str(path), "wb") as wav:
                wav.setnchannels(1)
                wav.setsampwidth(2)
                wav.setframerate(48000)
                wav.writeframes(np.ones(6000, dtype=np.int16).tobytes())
            events = _run({"cmd": "transcribe", "audio_path": str(path)})
            self.assertEqual(events[-1]["event"], "result")
            self.assertEqual(_Local.last_rate, 48000)
            self.assertFalse(path.exists())

    def test_unsupported_wav_format_fails_instead_of_corrupting_audio(self):
        for channels, width in ((2, 2), (1, 1), (1, 3)):
            with self.subTest(channels=channels, width=width), tempfile.TemporaryDirectory() as directory:
                path = Path(directory) / "audio.wav"
                with wave.open(str(path), "wb") as wav:
                    wav.setnchannels(channels)
                    wav.setsampwidth(width)
                    wav.setframerate(16000)
                    wav.writeframes(b"\x01" * (2000 * channels * width))
                events = _run({"cmd": "transcribe", "audio_path": str(path)})
                self.assertEqual(events[-1]["event"], "error")
                self.assertFalse(path.exists())

    def test_short_audio_threshold_uses_duration(self):
        events = _run({"cmd": "transcribe", "audio_b64": _audio(), "sample_rate": 48000})
        self.assertEqual(events[-1]["raw"], "")
        self.assertIsNone(_Local.last_rate)

    def test_final_result_echoes_capture_run_id(self):
        events = _run({
            "cmd": "transcribe",
            "request_id": "run-123",
            "audio_b64": _audio(),
            "sample_rate": 16000,
        })
        result = next(event for event in events if event["event"] == "result")
        self.assertEqual(result, {
            "event": "result",
            "request_id": "run-123",
            "raw": "hello",
            "cleaned": "hello",
        })

    def test_wake_word_reaches_local_cleanup(self):
        _run({
            "cmd": "transcribe",
            "request_id": "run-local-wake",
            "audio_b64": _audio(),
            "wake_word": "FLORA",
        })
        self.assertEqual(_Cleaner.last_kwargs["wake_word"], "FLORA")


class CleanupFastPathTests(unittest.TestCase):
    def test_empty_and_short_text_do_not_load_model(self):
        for raw, expected in (("  ", ""), ("hello", "Hello."), ("hello there!", "Hello there!")):
            with self.subTest(raw=raw):
                cleaner = Cleaner()
                with mock.patch.object(cleaner, "load", side_effect=AssertionError("unnecessary model load")):
                    self.assertEqual(cleaner.clean(raw), expected)


class LocalTranscriptionTests(unittest.TestCase):
    def test_empty_audio_does_not_load_model(self):
        transcriber = Transcriber()
        with mock.patch.object(transcriber, "load", side_effect=AssertionError("unnecessary model load")):
            self.assertEqual(transcriber.transcribe(np.array([], dtype=np.float32)), "")

    def test_fallback_temp_file_is_created_atomically_and_removed_on_failure(self):
        transcriber = Transcriber()
        transcriber._loaded = True
        transcriber._model = mock.Mock()
        paths = []

        def fail_generate(path):
            paths.append(Path(path))
            self.assertTrue(paths[-1].is_file())
            raise RuntimeError("model failed")

        transcriber._model.generate.side_effect = fail_generate
        with mock.patch.dict(sys.modules, {"mlx.core": None}), \
                mock.patch("voice_flow.transcriber.tempfile.mktemp", side_effect=AssertionError("non-atomic temp path")):
            with self.assertRaisesRegex(RuntimeError, "model failed"):
                transcriber.transcribe(np.ones(2000, dtype=np.float32))
        self.assertEqual(len(paths), 1)
        self.assertFalse(paths[0].exists())


if __name__ == "__main__":
    unittest.main()
