package dev.alara.phoneuse

import android.accessibilityservice.AccessibilityService
import android.accessibilityservice.GestureDescription
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Path
import android.graphics.Rect
import android.os.Bundle
import android.util.Log
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo
import android.view.accessibility.AccessibilityWindowInfo

/**
 * The character's eyes and hands in other apps. It finds the node under a drop
 * point and carries out [Action]s with node actions, global actions and
 * gestures.
 */
class Hands : AccessibilityService() {

    override fun onServiceConnected() {
        instance = this
        Log.i(TAG, "hands connected")
        CharacterController.handsChanged()
    }

    override fun onUnbind(intent: Intent?): Boolean {
        instance = null
        Log.i(TAG, "hands disconnected")
        CharacterController.handsChanged()
        return super.onUnbind(intent)
    }

    override fun onDestroy() {
        instance = null
        super.onDestroy()
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent?) {
        val pkg = event?.packageName?.toString() ?: return
        if (pkg != packageName) CharacterController.screenChanged()
    }

    /** Finds [old] again after the app has moved things: the node with the same text closest to where it was. */
    fun find(old: Target): Target? {
        val root = topRoot() ?: return null
        if (root.packageName?.toString() != old.packageName) return null
        return nodes(root) { it.isVisibleToUser && label(it) == old.text }
            .map { n -> Rect().also { n.getBoundsInScreen(it) } }
            .minByOrNull { r -> kotlin.math.abs(r.top - old.bounds.top) + kotlin.math.abs(r.left - old.bounds.left) }
            ?.let { Target(old.text, it, old.packageName) }
    }

    override fun onInterrupt() {}

    /** App windows under the overlay, top first. */
    private fun appWindows(): List<AccessibilityWindowInfo> =
        windows
            .filter { it.type == AccessibilityWindowInfo.TYPE_APPLICATION }
            .filter { it.root?.packageName?.toString().let { p -> p != null && p != packageName } }
            .sortedByDescending { it.layer }

    private fun topRoot(): AccessibilityNodeInfo? = appWindows().firstOrNull()?.root

    /** The sentence, message or control at a screen point, in the app under the character. */
    fun targetAt(x: Int, y: Int, log: Boolean = true): Target? {
        val screenArea = resources.displayMetrics.run { widthPixels.toLong() * heightPixels }
        for (window in appWindows()) {
            val wb = Rect().also { window.getBoundsInScreen(it) }
            if (!wb.contains(x, y)) continue
            val root = window.root ?: continue
            val hits = mutableListOf<Pair<AccessibilityNodeInfo, Rect>>()
            fun walk(node: AccessibilityNodeInfo) {
                val r = Rect().also { node.getBoundsInScreen(it) }
                if (!r.contains(x, y)) return
                if (node.isVisibleToUser) hits += node to r
                for (i in 0 until node.childCount) node.getChild(i)?.let(::walk)
            }
            walk(root)
            if (hits.isEmpty()) continue
            fun area(r: Rect) = r.width().toLong() * r.height()
            val labelled = hits.filter { label(it.first) != null }.minByOrNull { area(it.second) }
            val picked = labelled ?: hits.minBy { area(it.second) }
            if (area(picked.second) * 5 > screenArea * 2) {
                if (log) Log.i(TAG, "drop ($x, $y) -> only ${picked.first.className} ${picked.second.toShortString()}, too big to be a sentence")
                return null
            }
            val text = label(picked.first) ?: subtreeText(picked.first).ifBlank { return null }
            val target = Target(text, picked.second, root.packageName.toString())
            if (log) Log.i(TAG, "drop ($x, $y) -> ${picked.first.className} ${picked.second.toShortString()} “$text”")
            return target
        }
        if (log) Log.i(TAG, "drop ($x, $y) -> nothing")
        return null
    }

    fun readScreen(): Screen {
        val root = topRoot() ?: return Screen(null, emptyList())
        val items = mutableListOf<ScreenItem>()
        fun walk(node: AccessibilityNodeInfo) {
            if (!node.isVisibleToUser) return
            val text = label(node) ?: if (node.isEditable) node.hintText?.toString() else null
            if (text != null) {
                val r = Rect().also { node.getBoundsInScreen(it) }
                items += ScreenItem(text, r, node.isEditable, node.isClickable)
            }
            for (i in 0 until node.childCount) node.getChild(i)?.let(::walk)
        }
        walk(root)
        return Screen(root.packageName?.toString(), items)
    }

    /** Carries out one action. Returns null when it worked, or what went wrong. */
    fun perform(action: Action): String? {
        Log.i(TAG, "perform $action")
        return when (action) {
            is Action.Type -> type(action)
            is Action.Tap -> tap(action.label)
            Action.Send -> send()
            is Action.Scroll -> scroll(action.down)
            Action.Back -> if (performGlobalAction(GLOBAL_ACTION_BACK)) null else "Back didn't go through."
            Action.Home -> if (performGlobalAction(GLOBAL_ACTION_HOME)) null else "Home didn't go through."
            is Action.Open -> open(action.app)
            is Action.Copy -> {
                getSystemService(ClipboardManager::class.java)
                    .setPrimaryClip(ClipData.newPlainText("Claude Phone", action.text))
                null
            }
        }
    }

    private fun type(action: Action.Type): String? {
        val root = topRoot() ?: return "I can't see the app."
        val fields = nodes(root) { it.isEditable && it.isVisibleToUser }
        val field = action.field?.let { want ->
            fields.firstOrNull { f ->
                listOfNotNull(f.hintText, f.text, f.contentDescription, f.viewIdResourceName)
                    .any { it.toString().contains(want, ignoreCase = true) }
            }
        } ?: fields.firstOrNull { it.isFocused } ?: fields.firstOrNull()
        if (field == null) {
            Log.i(TAG, "no field in ${root.packageName}; windows: " + windows.joinToString { "${it.type}/${it.root?.packageName}/${it.layer}" })
            return "There's no text field here to type into."
        }
        val args = Bundle().apply {
            putCharSequence(AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE, action.text)
        }
        if (field.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, args)) return null
        field.performAction(AccessibilityNodeInfo.ACTION_FOCUS)
        return if (field.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, args)) null
        else "The text field didn't take the text."
    }

    private fun send(): String? {
        val root = topRoot() ?: return "I can't see the app."
        val word = Regex("\\bsend\\b", RegexOption.IGNORE_CASE)
        val button = nodes(root) { n ->
            n.isVisibleToUser && listOfNotNull(n.contentDescription, n.text, n.viewIdResourceName)
                .any { word.containsMatchIn(it.toString().replace('_', ' ')) }
        }.firstOrNull { clickable(it) != null } ?: return "I can't find a send button."
        return press(button)
    }

    private fun tap(label: String): String? {
        val root = topRoot() ?: return "I can't see the app."
        val all = nodes(root) { it.isVisibleToUser && label(it) != null }
        val node = all.firstOrNull { label(it).equals(label, ignoreCase = true) }
            ?: all.firstOrNull { label(it)!!.contains(label, ignoreCase = true) }
            ?: return "I can't find “$label” on screen."
        return press(node)
    }

    private fun press(node: AccessibilityNodeInfo): String? {
        val target = clickable(node)
        if (target != null && target.performAction(AccessibilityNodeInfo.ACTION_CLICK)) return null
        val r = Rect().also { node.getBoundsInScreen(it) }
        tapAt(r.exactCenterX(), r.exactCenterY())
        return null
    }

    private fun scroll(down: Boolean): String? {
        val root = topRoot()
        val scrollable = root?.let { r ->
            nodes(r) { it.isScrollable && it.isVisibleToUser }
                .maxByOrNull { n -> Rect().also { n.getBoundsInScreen(it) }.let { it.width().toLong() * it.height() } }
        }
        val act = if (down) AccessibilityNodeInfo.ACTION_SCROLL_FORWARD else AccessibilityNodeInfo.ACTION_SCROLL_BACKWARD
        if (scrollable != null && scrollable.performAction(act)) return null
        val m = resources.displayMetrics
        val x = m.widthPixels / 2f
        val (from, to) = if (down) m.heightPixels * 0.7f to m.heightPixels * 0.3f else m.heightPixels * 0.3f to m.heightPixels * 0.7f
        swipe(x, from, x, to)
        return null
    }

    private fun open(name: String): String? {
        val pm = packageManager
        val launcher = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)
        val apps = pm.queryIntentActivities(launcher, PackageManager.MATCH_ALL)
            .map { it.loadLabel(pm).toString() to it.activityInfo.packageName }
        val match = apps.firstOrNull { it.first.equals(name, ignoreCase = true) }
            ?: apps.firstOrNull { it.first.startsWith(name, ignoreCase = true) }
            ?: apps.firstOrNull { it.first.contains(name, ignoreCase = true) }
            ?: return "I can't find an app called $name."
        val intent = pm.getLaunchIntentForPackage(match.second) ?: return "$name can't be opened."
        startActivity(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        return null
    }

    fun tapAt(x: Float, y: Float) {
        val path = Path().apply { moveTo(x, y) }
        dispatchGesture(GestureDescription.Builder().addStroke(GestureDescription.StrokeDescription(path, 0, 60)).build(), null, null)
    }

    fun swipe(x1: Float, y1: Float, x2: Float, y2: Float) {
        val path = Path().apply { moveTo(x1, y1); lineTo(x2, y2) }
        dispatchGesture(GestureDescription.Builder().addStroke(GestureDescription.StrokeDescription(path, 0, 300)).build(), null, null)
    }

    private fun clickable(node: AccessibilityNodeInfo): AccessibilityNodeInfo? {
        var n: AccessibilityNodeInfo? = node
        while (n != null) {
            if (n.isClickable && n.isEnabled) return n
            n = n.parent
        }
        return null
    }

    private fun nodes(root: AccessibilityNodeInfo, keep: (AccessibilityNodeInfo) -> Boolean): List<AccessibilityNodeInfo> {
        val out = mutableListOf<AccessibilityNodeInfo>()
        fun walk(n: AccessibilityNodeInfo) {
            if (keep(n)) out += n
            for (i in 0 until n.childCount) n.getChild(i)?.let(::walk)
        }
        walk(root)
        return out
    }

    private fun label(node: AccessibilityNodeInfo): String? =
        node.text?.toString()?.trim()?.takeIf { it.isNotEmpty() }
            ?: node.contentDescription?.toString()?.trim()?.takeIf { it.isNotEmpty() }

    private fun subtreeText(node: AccessibilityNodeInfo): String =
        nodes(node) { label(it) != null }.mapNotNull { label(it) }.distinct().joinToString(" ")

    companion object {
        const val TAG = "PhoneUse"

        @Volatile
        var instance: Hands? = null
            private set
    }
}
