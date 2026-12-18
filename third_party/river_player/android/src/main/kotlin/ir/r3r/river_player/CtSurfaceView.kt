package ir.r3r.river_player

import android.content.Context
import android.view.SurfaceView
import android.view.View
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory

/**
 * CloudTube: вывод видео прямо в SurfaceView (как в SmartTube) — кадры идут на экранный слой
 * без копирования в текстуру Flutter. Быстрее на ТВ-боксах, особенно 4K/60 к/с.
 */
internal class CtSurfaceFactory(private val playerOf: (Long) -> RiverPlayer?) :
    PlatformViewFactory(StandardMessageCodec.INSTANCE) {
    override fun create(context: Context, viewId: Int, args: Any?): PlatformView {
        val id = ((args as? Map<*, *>)?.get("textureId") as? Number)?.toLong() ?: -1L
        return CtSurfacePlatformView(context, id, playerOf)
    }
}

internal class CtSurfacePlatformView(context: Context, private val id: Long, private val playerOf: (Long) -> RiverPlayer?) :
    PlatformView {
    private val view = SurfaceView(context)

    init {
        playerOf(id)?.attachSurfaceView(view)
    }

    override fun getView(): View = view

    override fun dispose() {
        playerOf(id)?.detachSurfaceView(view)
    }
}
