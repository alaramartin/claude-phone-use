package dev.alara.phoneuse

import android.animation.ValueAnimator
import android.annotation.SuppressLint
import android.content.ComponentName
import android.content.Context
import android.graphics.Color
import android.graphics.PixelFormat
import android.graphics.Rect
import android.graphics.drawable.GradientDrawable
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.service.quicksettings.TileService
import android.text.InputType
import android.text.TextUtils
import android.util.Log
import android.util.TypedValue
import android.view.Gravity
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.View
import android.view.ViewConfiguration
import android.view.WindowInsets
import android.view.WindowManager
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputMethodManager
import android.view.animation.DecelerateInterpolator
import android.widget.EditText
import android.widget.LinearLayout
import android.widget.TextView
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/**
 * The character on screen: its overlay window, the drag, the glide home, and
 * the pill with its bubble.
 */
@SuppressLint("StaticFieldLeak")
object CharacterController {
    private const val TAG = "PhoneUse"

    private lateinit var app: Context
    private lateinit var wm: WindowManager
    private lateinit var host: Context
    private var windowType = WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY
    private val main = Handler(Looper.getMainLooper())
    private val brain: Brain = ScriptedBrain()

    var isOn = false
        private set

    private var character: CharacterView? = null
    private lateinit var characterParams: WindowManager.LayoutParams
    private var pill: PillView? = null
    private lateinit var pillParams: WindowManager.LayoutParams

    private var glide: ValueAnimator? = null
    private var target: Target? = null
    private var imeHeight = -1

    private fun dp(v: Float) = TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_DIP, v, app.resources.displayMetrics)
    private fun dpi(v: Float) = dp(v).roundToInt()

    fun init(context: Context) {
        if (::app.isInitialized) return
        app = context.applicationContext
        wm = app.getSystemService(WindowManager::class.java)
        host = app
    }

    fun canShow(context: Context) = Hands.instance != null || Settings.canDrawOverlays(context)

    /**
     * With the hands on, the windows belong to the accessibility service as
     * accessibility overlays: the system keeps them over every app, Settings
     * included, and passes touches around them. Without the hands they are
     * "display over other apps" windows.
     */
    private fun pickHost() {
        val hands = Hands.instance
        host = hands ?: app
        windowType = if (hands != null) WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY
        else WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY
        wm = host.getSystemService(WindowManager::class.java)
    }

    fun turnOn(context: Context): Boolean {
        init(context)
        if (isOn) return true
        if (!canShow(app)) return false
        pickHost()

        val view = CharacterView(host, dp(5f))
        characterParams = overlayParams(view.widthPx, view.heightPx, touchable = true)
        val home = home(view)
        characterParams.x = home.first
        characterParams.y = home.second
        view.setOnTouchListener(DragListener())
        wm.addView(view, characterParams)
        character = view

        isOn = true
        Log.i(TAG, "character on at $home as ${if (host is Hands) "accessibility overlay" else "app overlay"}")
        refreshTile()
        return true
    }

    fun turnOff() {
        if (!isOn) return
        glide?.cancel()
        closePill(goHome = false)
        character?.let { runCatching { wm.removeView(it) } }
        character = null
        isOn = false
        Log.i(TAG, "character off")
        refreshTile()
    }

    fun handsChanged() {
        if (!::app.isInitialized) return
        main.post {
            val wantHands = Hands.instance != null
            if (isOn && wantHands != (host is Hands)) {
                turnOff()
                turnOn(app)
            }
            refreshTile()
        }
    }

    private fun refreshTile() {
        TileService.requestListeningState(app, ComponentName(app, CharacterTile::class.java))
    }

    private fun overlayParams(w: Int, h: Int, touchable: Boolean, focusable: Boolean = false): WindowManager.LayoutParams {
        var flags = WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS or
            WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN or
            WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL
        if (!focusable) flags = flags or WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE
        if (!touchable) flags = flags or WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE
        return WindowManager.LayoutParams(
            w, h,
            windowType,
            flags,
            PixelFormat.TRANSLUCENT,
        ).apply {
            gravity = Gravity.TOP or Gravity.START
            fitInsetsTypes = 0
            layoutInDisplayCutoutMode = WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_ALWAYS
        }
    }

    private fun screen(): Rect = wm.currentWindowMetrics.bounds

    private fun bars() = wm.currentWindowMetrics.windowInsets
        .getInsetsIgnoringVisibility(WindowInsets.Type.systemBars() or WindowInsets.Type.displayCutout())

    private fun home(view: CharacterView): Pair<Int, Int> {
        val s = screen()
        val b = bars()
        return (s.width() - b.right - view.widthPx - dpi(8f)) to (s.height() - b.bottom - view.heightPx - dpi(84f))
    }

    /** Where the character's body is, in screen pixels: the point it drops on. */
    private fun dropPoint(): Pair<Int, Int> {
        val v = character!!
        val p = characterParams
        return (p.x + v.widthPx / 2) to (p.y + (v.heightPx * 0.42f).roundToInt())
    }

    private fun moveCharacter(x: Int, y: Int) {
        val v = character ?: return
        val s = screen()
        characterParams.x = x.coerceIn(-v.widthPx / 3, s.width() - v.widthPx * 2 / 3)
        characterParams.y = y.coerceIn(0, s.height() - v.heightPx)
        wm.updateViewLayout(v, characterParams)
    }

    private fun glideTo(x: Int, y: Int, after: () -> Unit = {}) {
        val v = character ?: return
        glide?.cancel()
        val fromX = characterParams.x
        val fromY = characterParams.y
        val distance = hypot((x - fromX).toFloat(), (y - fromY).toFloat())
        v.pose = Mascot.Pose.WALK
        glide = ValueAnimator.ofFloat(0f, 1f).apply {
            duration = (250 + distance / dp(1f) * 0.9f).toLong().coerceAtMost(900)
            interpolator = DecelerateInterpolator(1.6f)
            addUpdateListener {
                val t = it.animatedValue as Float
                moveCharacter((fromX + (x - fromX) * t).roundToInt(), (fromY + (y - fromY) * t).roundToInt())
            }
            addListener(object : android.animation.AnimatorListenerAdapter() {
                override fun onAnimationEnd(animation: android.animation.Animator) {
                    if (glide === animation) glide = null
                    after()
                }
            })
            start()
        }
    }

    private fun glideHome() {
        val v = character ?: return
        val (x, y) = home(v)
        glideTo(x, y) { if (pill == null) character?.pose = Mascot.Pose.IDLE }
    }

    private class DragListener : View.OnTouchListener {
        private var downX = 0f
        private var downY = 0f
        private var startX = 0
        private var startY = 0
        private var dragging = false
        private val slop = ViewConfiguration.get(app).scaledTouchSlop

        override fun onTouch(v: View, e: MotionEvent): Boolean {
            when (e.actionMasked) {
                MotionEvent.ACTION_DOWN -> {
                    glide?.cancel()
                    downX = e.rawX; downY = e.rawY
                    startX = characterParams.x; startY = characterParams.y
                    dragging = false
                }
                MotionEvent.ACTION_MOVE -> {
                    val dx = e.rawX - downX
                    val dy = e.rawY - downY
                    if (!dragging && hypot(dx, dy) > slop) {
                        dragging = true
                        closePill(goHome = false)
                        character?.pose = Mascot.Pose.WALK
                    }
                    if (dragging) moveCharacter(startX + dx.roundToInt(), startY + dy.roundToInt())
                }
                MotionEvent.ACTION_UP -> if (dragging) {
                    moveCharacter(startX + (e.rawX - downX).roundToInt(), startY + (e.rawY - downY).roundToInt())
                    drop()
                } else {
                    tap()
                }
                MotionEvent.ACTION_CANCEL -> if (dragging) drop()
            }
            return true
        }
    }

    private fun drop() {
        val (x, y) = dropPoint()
        val hands = Hands.instance
        val found = hands?.targetAt(x, y)
        Log.i(TAG, "dropped at ($x, $y) on ${found?.let { "“${it.text}” ${it.bounds.toShortString()} in ${it.packageName}" } ?: "nothing"}")
        if (found == null) {
            openPill(null)
            if (hands == null) say("Turn on Claude Phone hands in Settings, Accessibility, so I can read what I land on.")
            return
        }
        val v = character ?: return
        val feet = (v.cell * 11f).roundToInt()
        val perchY = found.bounds.top - feet + dpi(2f)
        if (perchY > bars().top) {
            glideTo(characterParams.x, perchY) { openPill(found) }
        } else {
            openPill(found)
        }
    }

    private fun tap() {
        if (pill != null) {
            closePill(goHome = true)
            return
        }
        val v = character ?: return
        val s = screen()
        val (homeX, homeY) = home(v)
        val atHome = hypot((characterParams.x - homeX).toFloat(), (characterParams.y - homeY).toFloat()) < dp(24f)
        if (atHome) {
            glideTo(homeX, (s.height() * 0.30f).roundToInt()) { openPill(null) }
        } else {
            openPill(null)
        }
    }

    private fun openPill(found: Target?) {
        closePill(goHome = false)
        target = found
        character?.pose = Mascot.Pose.LISTEN
        val view = PillView(host, ::dp, found?.text, onSubmit = ::submit, onClose = { closePill(goHome = true) }, onFocus = { pillFocus(true) })
        val s = screen()
        val width = min(s.width() - dpi(24f), dpi(300f))
        pillParams = overlayParams(width, WindowManager.LayoutParams.WRAP_CONTENT, touchable = true, focusable = true).apply {
            softInputMode = WindowManager.LayoutParams.SOFT_INPUT_STATE_ALWAYS_VISIBLE or
                WindowManager.LayoutParams.SOFT_INPUT_ADJUST_NOTHING
        }
        view.setOnApplyWindowInsetsListener { v, insets ->
            val ime = insets.getInsets(WindowInsets.Type.ime()).bottom
            val known = when {
                ime > dpi(80f) -> ime
                imeHeight > 0 -> 0
                else -> imeHeight
            }
            if (known > 0 && known != imeHeight) {
                Log.i(TAG, "keyboard height $known")
                imeHeight = known
            }
            v.onApplyWindowInsets(insets)
        }
        pill = view
        placePill()
        view.edit.requestFocus()
        main.postDelayed({ pill?.showKeyboard() }, 150)
    }

    /** Gives keyboard focus to the pill, or back to the app under it so the hands act there. */
    private fun pillFocus(on: Boolean) {
        val view = pill ?: return
        val flag = WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE
        val was = pillParams.flags
        pillParams.flags = if (on) was and flag.inv() else was or flag
        if (pillParams.flags == was) return
        if (!on) view.hideKeyboard()
        wm.updateViewLayout(view, pillParams)
        if (on) main.postDelayed({ pill?.showKeyboard() }, 100)
    }

    /**
     * Puts the pill at the character's feet, or higher up when the keyboard
     * would cover it or the bubble under it. It stays there until it closes.
     */
    private fun placePill() {
        val view = pill ?: return
        val v = character ?: return
        val s = screen()
        val pillHeight = dpi(56f)
        val bubbleRoom = dpi(120f)
        val keyboard = if (imeHeight > 0) imeHeight else (s.height() * 0.40f).roundToInt()
        val feet = characterParams.y + (v.cell * 11.5f).roundToInt()
        val highest = bars().top + dpi(8f)
        pillParams.y = min(feet, s.height() - keyboard - pillHeight - bubbleRoom).coerceAtLeast(highest)
        val middle = characterParams.x + v.widthPx / 2
        pillParams.x = (middle - pillParams.width / 2).coerceIn(dpi(12f), s.width() - pillParams.width - dpi(12f))
        wm.addView(view, pillParams)
        main.postDelayed({
            if (pill === view) {
                val (fx, fy) = view.centerOf(view.edit)
                val (cx, cy) = view.centerOf(view.close)
                Log.i(TAG, "pill field ($fx, $fy) close ($cx, $cy)")
            }
        }, 300)
    }

    private fun closePill(goHome: Boolean) {
        val view = pill
        if (view != null) {
            view.hideKeyboard()
            runCatching { wm.removeView(view) }
            pill = null
        }
        target = null
        if (goHome) glideHome() else if (glide == null) character?.pose = Mascot.Pose.IDLE
    }

    private fun say(text: String) {
        pill?.say(text)
    }

    private fun submit(text: String) {
        val view = pill ?: return
        val hands = Hands.instance
        val request = Request(text, target, hands?.readScreen() ?: Screen(null, emptyList()))
        Log.i(TAG, "ask “$text” on ${target?.text?.let { "“$it”" } ?: "nothing"}")
        view.say("…")
        brain.respond(request) { reply -> main.post { carryOut(reply) } }
    }

    private fun carryOut(reply: Reply) {
        val view = pill ?: return
        val hands = Hands.instance
        if (reply.actions.isNotEmpty() && hands == null) {
            view.say("I need my hands for that. Turn on Claude Phone hands in Settings, Accessibility.")
            return
        }
        val changesScreen = reply.actions.any { it !is Action.Copy }
        if (changesScreen) pillFocus(false)
        if (reply.actions.any { it is Action.Open || it is Action.Home || it is Action.Back || it is Action.Scroll || it is Action.Tap }) {
            target = null
        }
        val steps = reply.actions.toMutableList()
        var tries = 0
        fun next() {
            if (pill !== view) return
            val step = steps.firstOrNull()
            if (step == null) {
                Log.i(TAG, "say “${reply.say}”")
                view.say(reply.say)
                return
            }
            val problem = hands!!.perform(step)
            if (problem != null) {
                val findsFirst = step is Action.Type || step is Action.Send || step is Action.Tap
                if (findsFirst && ++tries < 5) {
                    Log.i(TAG, "retrying $step: $problem")
                    main.postDelayed(::next, 300)
                    return
                }
                Log.i(TAG, "failed $step: $problem")
                view.say(problem)
                return
            }
            steps.removeAt(0)
            tries = 0
            main.postDelayed(::next, 350)
        }
        main.postDelayed(::next, if (changesScreen) 250 else 0)
    }

    /** The pill you type into, with the bubble under it. */
    private class PillView(
        context: Context,
        dp: (Float) -> Float,
        about: String?,
        private val onSubmit: (String) -> Unit,
        private val onClose: () -> Unit,
        private val onFocus: () -> Unit,
    ) : LinearLayout(context) {
        val edit: EditText
        val close: TextView
        private val bubble: TextView
        private val imm = context.getSystemService(InputMethodManager::class.java)

        init {
            orientation = VERTICAL
            val pad = dp(6f).roundToInt()
            setPadding(pad, pad, pad, pad)
            clipToPadding = false

            val ink = Color.rgb(31, 30, 29)
            val pillBox = LinearLayout(context).apply {
                orientation = HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
                background = GradientDrawable().apply {
                    setColor(Color.WHITE)
                    cornerRadius = dp(20f)
                    setStroke(dp(1f).roundToInt(), Mascot.body)
                }
                elevation = dp(4f)
                setPadding(dp(14f).roundToInt(), 0, dp(5f).roundToInt(), 0)
            }
            edit = EditText(context).apply {
                background = null
                setPadding(0, 0, dp(4f).roundToInt(), 0)
                hint = about?.let { "Ask about “${short(it)}”" } ?: "Ask me something"
                setHintTextColor(Color.rgb(140, 133, 121))
                setTextColor(ink)
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 14f)
                isSingleLine = true
                ellipsize = TextUtils.TruncateAt.END
                inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_CAP_SENTENCES
                imeOptions = EditorInfo.IME_ACTION_SEND
                setOnTouchListener { _, e ->
                    if (e.actionMasked == MotionEvent.ACTION_DOWN) onFocus()
                    false
                }
                setOnEditorActionListener { _, actionId, event ->
                    val enter = event?.keyCode == KeyEvent.KEYCODE_ENTER && event.action == KeyEvent.ACTION_DOWN
                    if (actionId == EditorInfo.IME_ACTION_SEND || enter) {
                        val words = text.toString().trim()
                        if (words.isNotEmpty()) {
                            setText("")
                            onSubmit(words)
                        }
                        true
                    } else {
                        event?.keyCode == KeyEvent.KEYCODE_ENTER
                    }
                }
            }
            pillBox.addView(edit, LayoutParams(0, dp(40f).roundToInt(), 1f))
            close = TextView(context).apply {
                text = "×"
                contentDescription = "Close"
                gravity = Gravity.CENTER
                setTextColor(ink)
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 15f)
                background = GradientDrawable().apply {
                    shape = GradientDrawable.OVAL
                    setColor(Color.rgb(240, 238, 230))
                }
                setOnClickListener { onClose() }
            }
            pillBox.addView(close, LayoutParams(dp(28f).roundToInt(), dp(28f).roundToInt()))
            addView(pillBox, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT))

            bubble = TextView(context).apply {
                setTextColor(ink)
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
                setLineSpacing(0f, 1.1f)
                background = GradientDrawable().apply {
                    setColor(Mascot.tile)
                    cornerRadius = dp(14f)
                    setStroke(dp(1f).roundToInt(), Color.rgb(229, 225, 216))
                }
                elevation = dp(3f)
                val p = dp(11f).roundToInt()
                setPadding(p, dp(7f).roundToInt(), p, dp(8f).roundToInt())
                visibility = GONE
            }
            addView(bubble, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT).apply {
                topMargin = dp(6f).roundToInt()
                leftMargin = dp(8f).roundToInt()
                rightMargin = dp(8f).roundToInt()
            })
        }

        fun centerOf(v: View): Pair<Int, Int> {
            val at = IntArray(2).also { v.getLocationOnScreen(it) }
            return (at[0] + v.width / 2) to (at[1] + v.height / 2)
        }

        fun say(text: String) {
            bubble.text = text
            bubble.visibility = VISIBLE
        }

        fun showKeyboard() {
            edit.requestFocus()
            if (!imm.showSoftInput(edit, InputMethodManager.SHOW_IMPLICIT)) {
                edit.windowInsetsController?.show(WindowInsets.Type.ime())
            }
        }

        fun hideKeyboard() {
            imm.hideSoftInputFromWindow(edit.windowToken, 0)
        }

        override fun dispatchKeyEvent(event: KeyEvent): Boolean {
            if (event.keyCode == KeyEvent.KEYCODE_BACK) {
                if (event.action == KeyEvent.ACTION_UP) onClose()
                return true
            }
            return super.dispatchKeyEvent(event)
        }

        private fun short(text: String) = if (text.length <= 22) text else text.take(20).trimEnd() + "…"
    }
}
