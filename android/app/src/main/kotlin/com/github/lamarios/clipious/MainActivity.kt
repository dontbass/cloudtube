package com.github.lamarios.clipious

import android.content.Intent
import android.content.res.Configuration
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaMuxer
import android.net.Uri
import android.os.Build
import android.provider.Settings
import android.speech.RecognizerIntent
import androidx.annotation.NonNull
import androidx.core.content.FileProvider
import cl.puntito.simple_pip_mode.PipCallbackHelper
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.IOException
import java.net.SocketAddress
import java.net.URI
import java.net.InetSocketAddress
import java.net.Proxy
import java.net.ProxySelector
import java.io.File
import java.nio.ByteBuffer
import java.util.Locale

class MainActivity : AudioServiceActivity() {
    private var callbackHelper = PipCallbackHelper()

    override fun configureFlutterEngine(@NonNull flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        callbackHelper.configureFlutterEngine(flutterEngine)

        // CloudTube: резервная копия — сохранить/открыть файл через системный выбор места (SAF)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "cloudtube/files").setMethodCallHandler { call, result ->
            when (call.method) {
                "backupDir" -> result.success((getExternalFilesDir("backups") ?: File(filesDir, "backups")).absolutePath)
                "save" -> {
                    val intent = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                        addCategory(Intent.CATEGORY_OPENABLE)
                        type = "application/gzip"
                        putExtra(Intent.EXTRA_TITLE, call.argument<String>("name") ?: "cloudtube-backup.json.gz")
                    }
                    ctFileStart(intent, CT_REQ_SAVE, call.argument<String>("path"), result)
                }
                "open" -> {
                    val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                        addCategory(Intent.CATEGORY_OPENABLE)
                        type = "*/*"
                    }
                    ctFileStart(intent, CT_REQ_OPEN, null, result)
                }
                else -> result.notImplemented()
            }
        }

        // CloudTube: голосовой поиск — системное распознавание речи (микрофон пульта или телефона)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "cloudtube/voice").setMethodCallHandler { call, result ->
            when (call.method) {
                "available" -> result.success(
                    try { packageManager.queryIntentActivities(ctVoiceIntent(), 0).isNotEmpty() } catch (e: Exception) { false })
                "listen" -> {
                    val intent = ctVoiceIntent()
                    if (intent.resolveActivity(packageManager) == null) {
                        result.error("novoice", "нет распознавания речи", null)
                        return@setMethodCallHandler
                    }
                    // повторное нажатие, пока открыто окно распознавания: прежний запрос завершаем пустым
                    ctVoiceResult?.success(null)
                    ctVoiceResult = result
                    try {
                        startActivityForResult(intent, CT_REQ_VOICE)
                    } catch (e: Exception) {
                        ctVoiceResult = null
                        result.error("novoice", e.message, null)
                    }
                }
                else -> result.notImplemented()
            }
        }

        // CloudTube: обход замедления YouTube — плеер (ExoPlayer, HttpURLConnection) к доменам
        // YouTube идёт через локальный прокси приложения (lib/cloudtube/nodpi.dart)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "cloudtube/net").setMethodCallHandler { call, result ->
            if (call.method == "libDir") {
                // движок ByeDPI (libciadpi.so) лежит среди нативных библиотек APK
                result.success(applicationInfo.nativeLibraryDir)
                return@setMethodCallHandler
            }
            if (call.method == "device") {
                result.success("${android.os.Build.MANUFACTURER} ${android.os.Build.MODEL}, Android ${android.os.Build.VERSION.RELEASE}")
                return@setMethodCallHandler
            }
            if (call.method == "netType") {
                result.success(ctNetType())
                return@setMethodCallHandler
            }
            // фоновые уведомления: без разрешения система (особенно Xiaomi) не запускает проверку
            // по расписанию — только пока приложение открыто
            if (call.method == "bgState") {
                val pm = getSystemService(android.content.Context.POWER_SERVICE) as android.os.PowerManager
                result.success(mapOf(
                    "batteryFree" to pm.isIgnoringBatteryOptimizations(packageName),
                    "maker" to Build.MANUFACTURER.lowercase(Locale.ROOT)
                ))
                return@setMethodCallHandler
            }
            if (call.method == "bgBattery") {
                val details = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:$packageName"))
                // уже без оптимизации — страница приложения (там на Xiaomi «Контроль активности»)
                val tries = if (call.argument<Boolean>("details") == true) listOf(details) else listOf(
                    Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS, Uri.parse("package:$packageName")),
                    Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS),
                    details
                )
                result.success(tries.any { ctStart(it) })
                return@setMethodCallHandler
            }
            if (call.method == "bgAutostart") {
                // автозапуск Xiaomi / Redmi / POCO (MIUI, HyperOS); иначе — страница приложения
                val tries = listOf(
                    Intent().setClassName("com.miui.securitycenter", "com.miui.permcenter.autostart.AutoStartManagementActivity"),
                    Intent("miui.intent.action.OP_AUTO_START").addCategory(Intent.CATEGORY_DEFAULT),
                    Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:$packageName"))
                )
                result.success(tries.any { ctStart(it) })
                return@setMethodCallHandler
            }
            if (call.method != "proxy") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            try {
                ctSetProxy(call.argument<Int>("port"), call.argument<List<String>>("hosts") ?: emptyList())
                result.success(true)
            } catch (e: Exception) {
                result.error("net", e.message, null)
            }
        }

        // CloudTube: обновление приложения из самого приложения
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "cloudtube/update").setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "canInstall" -> result.success(
                        Build.VERSION.SDK_INT < Build.VERSION_CODES.O || packageManager.canRequestPackageInstalls()
                    )
                    "openInstallSettings" -> {
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                            startActivity(
                                Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:$packageName"))
                                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            )
                        }
                        result.success(true)
                    }
                    "install" -> {
                        val file = File(call.argument<String>("path")!!)
                        val uri = FileProvider.getUriForFile(this, "$packageName.ctupdate", file)
                        val intent = Intent(Intent.ACTION_VIEW)
                            .setDataAndType(uri, "application/vnd.android.package-archive")
                            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
                        startActivity(intent)
                        result.success(true)
                    }
                    else -> result.notImplemented()
                }
            } catch (e: Exception) {
                result.error("update", e.message, null)
            }
        }

        // CloudTube: склейка скачанных видео и звука (mux, без перекодирования)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "cloudtube/media").setMethodCallHandler { call, result ->
            if (call.method != "mux") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            val video = call.argument<String>("video")!!
            val audio = call.argument<String>("audio")!!
            val out = call.argument<String>("out")!!
            Thread {
                try {
                    mux(video, audio, out)
                    runOnUiThread { result.success(true) }
                } catch (e: Exception) {
                    File(out).delete()
                    runOnUiThread { result.error("mux", e.message ?: e.toString(), null) }
                }
            }.start()
        }
    }

    private fun ctNetType(): String {
        return try {
            val cm = getSystemService(android.content.Context.CONNECTIVITY_SERVICE) as android.net.ConnectivityManager
            val caps = cm.getNetworkCapabilities(cm.activeNetwork) ?: return "other"
            when {
                caps.hasTransport(android.net.NetworkCapabilities.TRANSPORT_WIFI) -> "wifi"
                caps.hasTransport(android.net.NetworkCapabilities.TRANSPORT_ETHERNET) -> "ethernet"
                caps.hasTransport(android.net.NetworkCapabilities.TRANSPORT_CELLULAR) -> "cellular"
                else -> "other"
            }
        } catch (e: Exception) {
            "other"
        }
    }

    private val CT_REQ_VOICE = 7303
    private var ctVoiceResult: MethodChannel.Result? = null

    private fun ctVoiceIntent(): Intent = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
        putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_WEB_SEARCH)
        putExtra(RecognizerIntent.EXTRA_LANGUAGE, Locale.getDefault().toLanguageTag())
        putExtra(RecognizerIntent.EXTRA_PROMPT, "Скажите, что найти")
        putExtra(RecognizerIntent.EXTRA_MAX_RESULTS, 1)
    }

    private val CT_REQ_SAVE = 7301
    private val CT_REQ_OPEN = 7302
    private var ctFileResult: MethodChannel.Result? = null
    private var ctFilePath: String? = null

    private fun ctFileStart(intent: Intent, code: Int, path: String?, result: MethodChannel.Result) {
        if (intent.resolveActivity(packageManager) == null) {
            // на части ТВ нет системного окна выбора файлов
            result.error("nosaf", "нет выбора файлов", null)
            return
        }
        ctFileResult?.success(null)
        ctFileResult = result
        ctFilePath = path
        try {
            startActivityForResult(intent, code)
        } catch (e: Exception) {
            ctFileResult = null
            result.error("nosaf", e.message, null)
        }
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode == CT_REQ_VOICE) {
            val r = ctVoiceResult ?: return
            ctVoiceResult = null
            val text = if (resultCode == RESULT_OK)
                data?.getStringArrayListExtra(RecognizerIntent.EXTRA_RESULTS)?.firstOrNull()
            else null
            r.success(text)
            return
        }
        if (requestCode != CT_REQ_SAVE && requestCode != CT_REQ_OPEN) {
            super.onActivityResult(requestCode, resultCode, data)
            return
        }
        val result = ctFileResult ?: return
        ctFileResult = null
        val uri = data?.data
        if (resultCode != RESULT_OK || uri == null) {
            result.success(if (requestCode == CT_REQ_SAVE) false else null)
            return
        }
        Thread {
            try {
                if (requestCode == CT_REQ_SAVE) {
                    contentResolver.openOutputStream(uri, "wt")!!.use { out ->
                        File(ctFilePath!!).inputStream().use { it.copyTo(out) }
                    }
                    runOnUiThread { result.success(true) }
                } else {
                    val f = File(cacheDir, "restore-${System.currentTimeMillis()}.bin")
                    contentResolver.openInputStream(uri)!!.use { inp -> f.outputStream().use { inp.copyTo(it) } }
                    runOnUiThread { result.success(f.absolutePath) }
                }
            } catch (e: Exception) {
                runOnUiThread { result.error("io", e.message, null) }
            }
        }.start()
    }

    private var ctBaseSelector: ProxySelector? = null

    private fun ctSetProxy(port: Int?, hosts: List<String>) {
        if (ctBaseSelector == null) ctBaseSelector = ProxySelector.getDefault()
        val base = ctBaseSelector
        if (port == null) {
            ProxySelector.setDefault(base)
            return
        }
        val proxy = Proxy(Proxy.Type.HTTP, InetSocketAddress("127.0.0.1", port))
        ProxySelector.setDefault(object : ProxySelector() {
            override fun select(uri: URI?): MutableList<Proxy> {
                val h = (uri?.host ?: "").lowercase().trimEnd('.')
                val scheme = uri?.scheme?.lowercase()
                if ((scheme == "https" || scheme == "http") && hosts.any { h == it || h.endsWith(".$it") }) {
                    return mutableListOf(proxy)
                }
                return base?.select(uri) ?: mutableListOf(Proxy.NO_PROXY)
            }

            override fun connectFailed(uri: URI?, sa: SocketAddress?, ioe: IOException?) {
                base?.connectFailed(uri, sa, ioe)
            }
        })
    }

    private fun mux(videoPath: String, audioPath: String, outPath: String) {
        val sources = listOf(videoPath to "video/", audioPath to "audio/")
        val extractors = ArrayList<MediaExtractor>()
        var muxer: MediaMuxer? = null
        try {
            val formats = ArrayList<MediaFormat>()
            for ((path, want) in sources) {
                val ex = MediaExtractor()
                extractors.add(ex)
                ex.setDataSource(path)
                var found = false
                for (t in 0 until ex.trackCount) {
                    val f = ex.getTrackFormat(t)
                    if (f.getString(MediaFormat.KEY_MIME)?.startsWith(want) == true) {
                        ex.selectTrack(t)
                        formats.add(f)
                        found = true
                        break
                    }
                }
                if (!found) throw IllegalStateException("no $want track in $path")
            }
            // VP8/VP9 + Opus/Vorbis — контейнер WebM, остальное (H.264 + AAC) — MP4
            val vMime = formats[0].getString(MediaFormat.KEY_MIME) ?: ""
            val webm = vMime.contains("vp8") || vMime.contains("vp9") || vMime.contains("vnd.on2")
            val m = MediaMuxer(
                outPath,
                if (webm) MediaMuxer.OutputFormat.MUXER_OUTPUT_WEBM else MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4
            )
            muxer = m
            val tracks = formats.map { m.addTrack(it) }
            m.start()
            val buffer = ByteBuffer.allocate(8 * 1024 * 1024)
            val info = MediaCodec.BufferInfo()
            while (true) {
                // по очереди: дорожка с меньшей меткой времени — так требует контейнер
                var pick = -1
                var best = Long.MAX_VALUE
                for (i in extractors.indices) {
                    val ts = extractors[i].sampleTime
                    if (ts >= 0 && ts < best) {
                        best = ts
                        pick = i
                    }
                }
                if (pick < 0) break
                val ex = extractors[pick]
                buffer.clear()
                val size = ex.readSampleData(buffer, 0)
                if (size < 0) break
                info.set(
                    0, size, ex.sampleTime,
                    if (ex.sampleFlags and MediaExtractor.SAMPLE_FLAG_SYNC != 0) MediaCodec.BUFFER_FLAG_KEY_FRAME else 0
                )
                m.writeSampleData(tracks[pick], buffer, info)
                ex.advance()
            }
            m.stop()
        } finally {
            try { muxer?.release() } catch (_: Exception) {}
            for (ex in extractors) ex.release()
        }
    }

    override fun onPictureInPictureModeChanged(active: Boolean, newConfig: Configuration?) {
        callbackHelper.onPictureInPictureModeChanged(active)
    }

    private fun ctStart(i: Intent): Boolean = try {
        i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        startActivity(i)
        true
    } catch (e: Exception) {
        false
    }
}
