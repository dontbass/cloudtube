package ir.r3r.river_player

import android.content.Context
import android.util.Log
import androidx.media3.common.C
import androidx.media3.common.ParserException
import androidx.media3.datasource.DataSource
import androidx.media3.datasource.HttpDataSource
import androidx.media3.datasource.cronet.CronetDataSource
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.upstream.DefaultBandwidthMeter
import androidx.media3.exoplayer.upstream.DefaultLoadErrorHandlingPolicy
import androidx.media3.exoplayer.upstream.LoadErrorHandlingPolicy
import com.google.android.gms.net.CronetProviderInstaller
import org.chromium.net.CronetEngine
import org.chromium.net.CronetProvider
import java.io.FileNotFoundException
import java.lang.ref.WeakReference
import java.util.concurrent.Executors
import kotlin.math.min

/**
 * CloudTube: сеть плеера для планшета в режиме «YouTube напрямую» (в машине, мобильный интернет).
 *
 * - [tuned] — терпеливый режим: больше повторов при обрывах, буфер назад, бережное повышение качества.
 * - [cronet] — HTTP/3 (QUIC) через Cronet из Google Play Services: лучше переносит потери пакетов
 *   и смену сети. Нет Cronet на устройстве (магнитолы без Google) — обычный HTTP, как раньше.
 *   Не включается при обходе DPI: он работает через системный прокси, а Cronet его не видит.
 *
 * Значения задаются из Dart до создания плеера (метод ctNet канала better_player_channel).
 */
object CtNet {
    private const val TAG = "CtNet"

    @JvmField @Volatile var tuned = false
    @JvmField @Volatile var cronet = false

    @Volatile private var engine: CronetEngine? = null
    @Volatile private var provider: String? = null
    @Volatile private var installing = false
    private val executor by lazy { Executors.newFixedThreadPool(4) }

    @Volatile private var current: WeakReference<ExoPlayer>? = null

    /** Последний использованный способ загрузки — для журнала. */
    @Volatile var transport: String = "http"
        private set

    fun register(player: ExoPlayer?) {
        if (player != null) current = WeakReference(player)
    }

    /** Подготовить Cronet заранее (модуль Google Play Services грузится асинхронно). */
    fun prepare(context: Context) {
        if (engine != null || installing) return
        installing = true
        try {
            CronetProviderInstaller.installProvider(context.applicationContext)
                .addOnCompleteListener { installing = false; buildEngine(context) }
        } catch (e: Throwable) {
            installing = false
            Log.w(TAG, "Cronet installer: $e")
            buildEngine(context)
        }
    }

    @Synchronized
    private fun buildEngine(context: Context): CronetEngine? {
        engine?.let { return it }
        return try {
            val all = CronetProvider.getAllProviders(context.applicationContext)
                .filter { it.isEnabled && it.name != CronetProvider.PROVIDER_NAME_FALLBACK }
            val p = all.firstOrNull { it.name == CronetProvider.PROVIDER_NAME_GOOGLE_PLAY_SERVICES }
                ?: all.firstOrNull() ?: return null
            val e = p.createBuilder()
                .enableQuic(true)
                .enableHttp2(true)
                .enableBrotli(true)
                .build()
            provider = "${p.name} ${p.version}"
            engine = e
            e
        } catch (e: Throwable) {
            Log.w(TAG, "Cronet unavailable: $e")
            null
        }
    }

    /** Фабрика загрузки через Cronet или null (нет Cronet / выключено). */
    fun cronetFactory(context: Context, userAgent: String?, headers: Map<String, String>?): DataSource.Factory? {
        if (!cronet) return null
        val e = engine ?: buildEngine(context)
        if (e == null) {
            prepare(context)
            return null
        }
        val f = CronetDataSource.Factory(e, executor)
            .setConnectionTimeoutMs(10_000)
            .setReadTimeoutMs(15_000)
        if (userAgent != null) f.setUserAgent(userAgent)
        if (headers != null) f.setDefaultRequestProperties(headers)
        return f
    }

    fun markTransport(t: String) {
        transport = t
    }

    /** Политика ошибок загрузки: обрывы сети терпим дольше, просроченные ссылки — сразу наверх. */
    fun errorPolicy(): LoadErrorHandlingPolicy? = if (tuned) PatientPolicy() else null

    private class PatientPolicy : DefaultLoadErrorHandlingPolicy() {
        override fun getRetryDelayMsFor(info: LoadErrorHandlingPolicy.LoadErrorInfo): Long {
            val e = info.exception
            // 403/404/410 — ссылка просрочена или недоступна: повтор не поможет, приложение возьмёт свежие
            if (e is HttpDataSource.InvalidResponseCodeException && e.responseCode in 400..499) return C.TIME_UNSET
            if (e is ParserException || e is FileNotFoundException ||
                e is HttpDataSource.CleartextNotPermittedException
            ) return C.TIME_UNSET
            // обрыв, таймаут, 5xx — повторять с нарастающей паузой до 5 с
            return min(1000L * info.errorCount, 5000L)
        }

        // ~25 попыток — около двух минут без связи (тоннель, край зоны покрытия)
        override fun getMinimumLoadableRetryCount(dataType: Int): Int = 25
    }

    /** Сводка для журнала и подсказки качества. Вызывается в главном потоке. */
    fun stats(context: Context): Map<String, Any> {
        val out = HashMap<String, Any>()
        out["estimate"] = DefaultBandwidthMeter.getSingletonInstance(context.applicationContext).bitrateEstimate
        out["transport"] = transport
        provider?.let { out["cronet"] = it }
        val p = current?.get()
        if (p != null) {
            try {
                val f = p.videoFormat
                if (f != null) {
                    out["height"] = f.height
                    out["width"] = f.width
                    if (f.bitrate > 0) out["bitrate"] = f.bitrate
                }
                out["ahead"] = (p.bufferedPosition - p.currentPosition).coerceAtLeast(0)
                p.videoDecoderCounters?.let { out["dropped"] = it.droppedBufferCount }
            } catch (e: Throwable) {
                // плеер уже освобождён
            }
        }
        return out
    }
}
