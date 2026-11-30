package dev.alara.phoneuse

import android.graphics.Rect

/**
 * What the character knows when you ask it something: your words, the thing it
 * was dropped on (if any), and the text on screen in the app underneath.
 */
data class Request(
    val text: String,
    val target: Target?,
    val screen: Screen,
)

/** The sentence, message or control the character landed on. */
data class Target(
    val text: String,
    val bounds: Rect,
    val packageName: String,
)

data class Screen(
    val packageName: String?,
    val items: List<ScreenItem>,
)

data class ScreenItem(
    val text: String,
    val bounds: Rect,
    val editable: Boolean,
    val clickable: Boolean,
)

/** What the character says in the bubble, and what it does on the phone first. */
data class Reply(
    val say: String,
    val actions: List<Action> = emptyList(),
)

/** One step the hands can carry out in the app under the character. */
sealed interface Action {
    /** Types into the app's text field (the one whose hint or label matches [field], or the first one). */
    data class Type(val text: String, val field: String? = null) : Action
    /** Taps the control whose text or label matches [label]. */
    data class Tap(val label: String) : Action
    /** Taps the app's send button. */
    data object Send : Action
    data class Scroll(val down: Boolean) : Action
    data object Back : Action
    data object Home : Action
    data class Open(val app: String) : Action
    data class Copy(val text: String) : Action
}

/**
 * The character's brain. A scripted one ships first; a model goes behind the
 * same call. [respond] may answer later and from any thread.
 */
interface Brain {
    fun respond(request: Request, answer: (Reply) -> Unit)
}
