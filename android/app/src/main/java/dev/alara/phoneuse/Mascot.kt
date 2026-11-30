package dev.alara.phoneuse

import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.RectF
import kotlin.math.PI
import kotlin.math.floor
import kotlin.math.roundToInt
import kotlin.math.sin

/**
 * The same pixel character as the iOS app (App/Character/Mascot.swift).
 *
 * It sits on a 14 x 9 cell grid: a 10-cell-wide body, two-cell arms on either
 * side, one-cell eyes and four legs. [draw] fills a canvas that is
 * [WIDTH_CELLS] x [HEIGHT_CELLS] cells, with headroom for the hop and a
 * shadow under the feet.
 */
object Mascot {
    val body = Color.rgb(217, 119, 87)
    val eye = Color.rgb(26, 23, 20)
    val tile = Color.rgb(250, 249, 245)

    const val WIDTH_CELLS = 16f
    const val HEIGHT_CELLS = 12.5f

    private const val CYCLE = 9.0

    private val paint = Paint().apply { isAntiAlias = false }
    private val shadow = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.argb(46, 0, 0, 0) }
    private val rect = RectF()

    enum class Pose { IDLE, WALK, LISTEN }

    fun draw(canvas: Canvas, cell: Float, time: Double, pose: Pose) {
        val quarter = cell / 4
        val phase = time % CYCLE
        val beat = floor(time / 0.2).toInt()
        val left = cell
        val ground = cell * 2f + cell * 9f

        var top = cell * 2f
        val idle = pose == Pose.IDLE

        if (pose != Pose.LISTEN && sin(time * 2 * PI / 1.6) < 0) top += quarter
        if (idle && phase >= 7.6 && phase < 8.1) {
            val lift = sin(PI * (phase - 7.6) / 0.5) * 1.5 * cell
            top -= (lift / quarter).roundToInt() * quarter
        }

        val blinking = time % 3.7 < 0.15
        val walking = pose == Pose.WALK || (idle && phase >= 3.0 && phase < 4.6)
        val waving = idle && phase >= 5.5 && phase < 6.9

        rect.set(left + cell, ground + cell * 0.35f, left + cell * 13f, ground + cell * 1.25f)
        canvas.drawOval(rect, shadow)

        fun fill(col: Float, row: Float, w: Float, h: Float, color: Int) {
            paint.color = color
            canvas.drawRect(left + col * cell, top + row * cell, left + (col + w) * cell, top + (row + h) * cell, paint)
        }

        fill(2f, 0f, 10f, 7f, body)
        fill(0f, 3f, 2f, 2f, body)

        val armLift = when {
            waving -> if (beat % 2 == 0) 2f else 1f
            pose == Pose.LISTEN -> 1f
            else -> 0f
        }
        fill(12f, 3f - armLift, 2f, 2f, body)

        listOf(2, 4, 9, 11).forEachIndexed { index, col ->
            val lifted = walking && (index % 2 == beat % 2)
            fill(col.toFloat(), 7f, 1f, if (lifted) 1f else 2f, body)
        }

        for (col in listOf(4f, 9f)) {
            if (blinking) fill(col, 2.4f, 1f, 0.25f, eye) else fill(col, 2f, 1f, 1f, eye)
        }
    }
}
