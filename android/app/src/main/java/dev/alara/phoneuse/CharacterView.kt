package dev.alara.phoneuse

import android.content.Context
import android.graphics.Canvas
import android.os.SystemClock
import android.view.View

class CharacterView(context: Context, val cell: Float) : View(context) {
    var pose = Mascot.Pose.IDLE

    private val start = SystemClock.uptimeMillis()

    val widthPx = (cell * Mascot.WIDTH_CELLS).toInt()
    val heightPx = (cell * Mascot.HEIGHT_CELLS).toInt()

    init {
        contentDescription = context.getString(R.string.tile_label)
    }

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        setMeasuredDimension(widthPx, heightPx)
    }

    override fun onDraw(canvas: Canvas) {
        val time = (SystemClock.uptimeMillis() - start) / 1000.0
        Mascot.draw(canvas, cell, time, pose)
        postInvalidateDelayed(33)
    }
}
