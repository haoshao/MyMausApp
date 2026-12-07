package com.histalabs.mymausbot

import android.Manifest
import android.annotation.SuppressLint
import android.content.pm.PackageManager
import android.media.*
import android.media.audiofx.AcousticEchoCanceler
import android.media.audiofx.NoiseSuppressor
import android.os.Handler
import android.os.Looper
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.TimeUnit

/** Foreground PCM duplex audio for Gemini. No credentials are handled here. */
internal class GeminiAudio(private val activity: MainActivity) {
    companion object { const val MIC_PERMISSION = 932 }
    private val main = Handler(Looper.getMainLooper())
    private val manager = activity.getSystemService(AudioManager::class.java)
    private var channel: MethodChannel? = null
    private var pending: MethodChannel.Result? = null
    private var active: AudioSession? = null

    fun register(engine: FlutterEngine) {
        channel = MethodChannel(engine.dartExecutor.binaryMessenger, "mymaus/geminiAudio")
        channel?.setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "permission" -> {
                        if (activity.checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED) {
                            result.success(true)
                        } else if (pending != null) {
                            result.error("permission_pending", "Microphone permission pending", null)
                        } else {
                            pending = result
                            activity.requestPermissions(arrayOf(Manifest.permission.RECORD_AUDIO), MIC_PERMISSION)
                        }
                    }
                    "start" -> {
                        stop()
                        val id = call.argument<Int>("id") ?: error("Missing audio session")
                        val session = AudioSession(id, call.argument<Boolean>("speaker") != false)
                        active = session
                        try { session.start() } catch (e: Exception) { stop(); throw e }
                        result.success(null)
                    }
                    "stop" -> { if (matches(call.argument<Int>("id"))) stop(); result.success(null) }
                    "play" -> {
                        if (matches(call.argument<Int>("id"))) {
                            val pcm = call.argument<ByteArray>("pcm") ?: error("Missing PCM")
                            if (!active!!.enqueue(pcm)) error("Audio playback queue overflow")
                        }
                        result.success(null)
                    }
                    "flush" -> { if (matches(call.argument<Int>("id"))) active?.flush(); result.success(null) }
                    "output" -> {
                        if (matches(call.argument<Int>("id"))) active?.route(call.argument<Boolean>("speaker") != false)
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            } catch (_: Exception) {
                result.error("audio_failed", "Gemini audio could not be configured", null)
            }
        }
    }
    private fun matches(id: Int?) = id != null && active?.id == id
    fun permissionResult() {
        pending?.success(activity.checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED)
        pending = null
    }
    fun close() {
        pending?.success(false)
        pending = null
        stop()
        channel?.setMethodCallHandler(null)
        channel = null
    }
    private fun stop() {
        val old = active
        active = null
        old?.close()
    }

    private inner class AudioSession(val id: Int, private val speaker: Boolean) {
        @Volatile private var running = false
        @Volatile private var epoch = 0
        private var input: AudioRecord? = null
        private var output: AudioTrack? = null
        private var echo: AcousticEchoCanceler? = null
        private var noise: NoiseSuppressor? = null
        private var capture: Thread? = null
        private var playback: Thread? = null
        private val queue = ArrayBlockingQueue<Pair<Int, ByteArray>>(64)
        private val oldMode = manager.mode
        @Suppress("DEPRECATION") private val oldSpeaker = manager.isSpeakerphoneOn
        private val playbackLock = Any()

        @SuppressLint("MissingPermission")
        fun start() {
            check(activity.checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED)
            manager.mode = AudioManager.MODE_IN_COMMUNICATION
            route(speaker)
            val inMin = AudioRecord.getMinBufferSize(16000, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT)
            val outMin = AudioTrack.getMinBufferSize(24000, AudioFormat.CHANNEL_OUT_MONO, AudioFormat.ENCODING_PCM_16BIT)
            check(inMin > 0 && outMin > 0)
            val mic = AudioRecord(MediaRecorder.AudioSource.VOICE_COMMUNICATION, 16000,
                AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT, maxOf(inMin * 2, 3200))
            input = mic
            check(mic.state == AudioRecord.STATE_INITIALIZED)
            val player = AudioTrack.Builder()
                .setAudioAttributes(AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_VOICE_COMMUNICATION)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH).build())
                .setAudioFormat(AudioFormat.Builder().setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                    .setSampleRate(24000).setChannelMask(AudioFormat.CHANNEL_OUT_MONO).build())
                .setBufferSizeInBytes(maxOf(outMin * 2, 4800))
                .setTransferMode(AudioTrack.MODE_STREAM).build()
            output = player
            check(player.state == AudioTrack.STATE_INITIALIZED)
            if (AcousticEchoCanceler.isAvailable()) echo = runCatching {
                AcousticEchoCanceler.create(mic.audioSessionId)?.apply { enabled = true }
            }.getOrNull()
            if (NoiseSuppressor.isAvailable()) noise = runCatching {
                NoiseSuppressor.create(mic.audioSessionId)?.apply { enabled = true }
            }.getOrNull()
            mic.startRecording()
            check(mic.recordingState == AudioRecord.RECORDSTATE_RECORDING)
            player.play()
            running = true
            capture = Thread({
                try {
                    val buffer = ByteArray(640) // 20 ms PCM16 mono
                    while (running) {
                        val count = mic.read(buffer, 0, buffer.size)
                        if (count < 0) error("Capture failed")
                        if (count > 0) {
                            val frame = buffer.copyOf(count)
                            main.post { if (running && active === this) channel?.invokeMethod("pcm", mapOf("id" to id, "pcm" to frame)) }
                        }
                    }
                } catch (_: Exception) { failed() }
            }, "gemini-capture").also { it.start() }
            playback = Thread({
                try {
                    while (running) {
                        val item = queue.poll(100, TimeUnit.MILLISECONDS) ?: continue
                        var offset = 0
                        while (running && offset < item.second.size && item.first == epoch) {
                            val n = synchronized(playbackLock) {
                                if (item.first != epoch || !running) 0 else player.write(item.second, offset,
                                    minOf(960, item.second.size - offset), AudioTrack.WRITE_NON_BLOCKING)
                            }
                            if (n < 0) error("Playback failed")
                            if (n == 0) Thread.sleep(5) else offset += n
                        }
                    }
                } catch (_: Exception) { failed() }
            }, "gemini-playback").also { it.start() }
        }

        fun enqueue(pcm: ByteArray): Boolean {
            if (!running || pcm.size % 2 != 0 || pcm.size > 192000) return false
            return queue.offer(epoch to pcm)
        }
        fun flush() {
            synchronized(playbackLock) {
                epoch++
                queue.clear()
                output?.let { it.pause(); it.flush(); if (running) it.play() }
            }
        }
        @Suppress("DEPRECATION")
        fun route(speaker: Boolean) {
            if (android.os.Build.VERSION.SDK_INT >= 31) {
                val devices = manager.availableCommunicationDevices
                val headset = devices.firstOrNull { it.type in listOf(AudioDeviceInfo.TYPE_BLUETOOTH_SCO,
                    AudioDeviceInfo.TYPE_BLE_HEADSET, AudioDeviceInfo.TYPE_WIRED_HEADSET, AudioDeviceInfo.TYPE_USB_HEADSET) }
                val target = headset ?: devices.firstOrNull { it.type == if (speaker) AudioDeviceInfo.TYPE_BUILTIN_SPEAKER else AudioDeviceInfo.TYPE_BUILTIN_EARPIECE }
                if (target != null) manager.setCommunicationDevice(target)
            } else manager.isSpeakerphoneOn = speaker
        }
        private fun failed() {
            main.post { if (running && active === this) {
                channel?.invokeMethod("error", mapOf("id" to id))
                stop()
            } }
        }
        @Suppress("DEPRECATION")
        fun close() {
            running = false
            queue.clear()
            runCatching { input?.stop() }
            runCatching { output?.pause() }
            runCatching { capture?.join(500) }
            runCatching { playback?.join(500) }
            runCatching { echo?.release() }
            runCatching { noise?.release() }
            runCatching { input?.release() }
            runCatching { output?.release() }
            if (android.os.Build.VERSION.SDK_INT >= 31) manager.clearCommunicationDevice()
            manager.isSpeakerphoneOn = oldSpeaker
            manager.mode = oldMode
        }
    }
}
