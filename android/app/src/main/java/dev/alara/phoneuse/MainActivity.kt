package dev.alara.phoneuse

import android.app.Activity
import android.app.StatusBarManager
import android.content.ComponentName
import android.content.Intent
import android.graphics.Color
import android.graphics.drawable.Icon
import android.graphics.drawable.GradientDrawable
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.Settings
import android.util.TypedValue
import android.view.Gravity
import android.widget.Button
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import kotlin.math.roundToInt

/** Setup: the two permissions the character needs, the tile, and a switch. */
class MainActivity : Activity() {

    private lateinit var status: TextView
    private lateinit var toggle: Button

    private fun dp(v: Float) = TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_DIP, v, resources.displayMetrics).roundToInt()

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        CharacterController.init(this)
        val ink = Color.rgb(31, 30, 29)

        val column = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(24f), dp(24f), dp(24f), dp(24f))
            gravity = Gravity.CENTER_HORIZONTAL
        }
        column.addView(CharacterView(this, dp(7f).toFloat()), LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.WRAP_CONTENT, LinearLayout.LayoutParams.WRAP_CONTENT,
        ).apply { topMargin = dp(24f) })
        column.addView(TextView(this).apply {
            text = getString(R.string.app_name)
            setTextColor(ink)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 26f)
            gravity = Gravity.CENTER
        })
        column.addView(TextView(this).apply {
            text = "Switch the character on from Quick Settings. It waits in the bottom-right corner. " +
                "Drag it onto a message or a sentence, or tap it, and ask for something."
            setTextColor(Color.rgb(94, 90, 82))
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 15f)
            gravity = Gravity.CENTER
            setPadding(0, dp(8f), 0, dp(20f))
        })
        status = TextView(this).apply {
            setTextColor(ink)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 15f)
            setLineSpacing(0f, 1.3f)
            setPadding(dp(16f), dp(14f), dp(16f), dp(14f))
            background = GradientDrawable().apply {
                setColor(Mascot.tile)
                cornerRadius = dp(14f).toFloat()
            }
        }
        column.addView(status, wide(bottom = 16f))

        column.addView(button("Allow display over other apps") {
            startActivity(Intent(Settings.ACTION_MANAGE_OVERLAY_PERMISSION, Uri.parse("package:$packageName")))
        }, wide())
        column.addView(button("Turn on hands (Accessibility)") {
            startActivity(Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS))
        }, wide())
        if (Build.VERSION.SDK_INT >= 33) {
            column.addView(button("Add the Quick Settings tile") {
                getSystemService(StatusBarManager::class.java).requestAddTileService(
                    ComponentName(this, CharacterTile::class.java),
                    getString(R.string.tile_label),
                    Icon.createWithResource(this, R.drawable.ic_character),
                    mainExecutor,
                ) { refresh() }
            }, wide())
        }
        toggle = button("") {
            if (CharacterController.isOn) CharacterController.turnOff() else CharacterController.turnOn(this)
            refresh()
        }
        column.addView(toggle, wide())

        setContentView(ScrollView(this).apply {
            setBackgroundColor(Color.WHITE)
            fitsSystemWindows = true
            addView(column)
        })
    }

    override fun onResume() {
        super.onResume()
        refresh()
    }

    private fun refresh() {
        val overlay = Settings.canDrawOverlays(this)
        val hands = Hands.instance != null
        status.text = listOf(
            (if (overlay) "✓" else "✗") + "  Display over other apps",
            (if (hands) "✓" else "✗") + "  Hands (accessibility service)",
            (if (CharacterController.isOn) "●" else "○") + "  Character " + if (CharacterController.isOn) "on" else "off",
        ).joinToString("\n")
        toggle.text = if (CharacterController.isOn) "Switch the character off" else "Switch the character on"
        toggle.isEnabled = overlay
    }

    private fun button(label: String, onClick: () -> Unit) = Button(this).apply {
        text = label
        isAllCaps = false
        setOnClickListener { onClick() }
    }

    private fun wide(bottom: Float = 8f) = LinearLayout.LayoutParams(
        LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT,
    ).apply { bottomMargin = dp(bottom) }
}
