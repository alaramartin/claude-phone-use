package dev.alara.phoneuse

import android.app.PendingIntent
import android.content.Intent
import android.os.Build
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService

/** The Quick Settings switch that puts the character on screen and takes it off. */
class CharacterTile : TileService() {

    override fun onStartListening() {
        CharacterController.init(this)
        update()
    }

    override fun onClick() {
        CharacterController.init(this)
        if (CharacterController.isOn) {
            CharacterController.turnOff()
        } else if (!CharacterController.turnOn(this)) {
            openSetup()
        }
        update()
    }

    private fun update() {
        val tile = qsTile ?: return
        val on = CharacterController.isOn
        tile.state = if (on) Tile.STATE_ACTIVE else Tile.STATE_INACTIVE
        tile.subtitle = when {
            !CharacterController.canShow(this) -> "Needs setup"
            Hands.instance == null -> if (on) "On, no hands" else "Off"
            on -> "On"
            else -> "Off"
        }
        tile.updateTile()
    }

    private fun openSetup() {
        val intent = Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        if (Build.VERSION.SDK_INT >= 34) {
            startActivityAndCollapse(PendingIntent.getActivity(this, 0, intent, PendingIntent.FLAG_IMMUTABLE))
        } else {
            @Suppress("DEPRECATION")
            startActivityAndCollapse(intent)
        }
    }
}
