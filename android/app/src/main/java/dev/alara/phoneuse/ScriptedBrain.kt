package dev.alara.phoneuse

/**
 * Scripted replies. It understands a handful of requests and works on the text
 * the character was dropped on.
 */
class ScriptedBrain : Brain {

    override fun respond(request: Request, answer: (Reply) -> Unit) {
        answer(reply(request))
    }

    private fun reply(request: Request): Reply {
        val said = request.text.trim()
        val plain = said.trimEnd('.', '!', '?')
        val ask = plain.lowercase()
        val target = request.target?.text?.trim()?.takeIf { it.isNotEmpty() }

        fun needsTarget() = Reply("Drag me onto a message or a sentence first, then ask again.")

        Regex("^(?:open|launch|start)\\s+(.+)$").find(ask)?.let {
            val app = plain.substring(plain.length - it.groupValues[1].length).trim()
            return Reply("Opening $app.", listOf(Action.Open(app)))
        }

        Regex("^(?:reply|respond|answer)(?:\\s+to\\s+(?:this|that|it|them|him|her))?(?:\\s+(?:saying|with|that))?[:,]?\\s*(.*)$")
            .find(ask)?.let { match ->
                val given = match.groupValues[1]
                val words = if (given.isNotBlank()) {
                    plain.substring(plain.length - given.length).trim()
                } else {
                    target ?: return needsTarget()
                    writeReply(target)
                }
                return Reply(
                    "I typed “$words” into the reply box. Say “send it” when you want it sent.",
                    listOf(Action.Type(words)),
                )
            }

        if (ask == "send" || ask == "send it" || ask == "send that" || ask == "send this") {
            return Reply("Sent.", listOf(Action.Send))
        }

        if (ask.startsWith("copy")) {
            target ?: return needsTarget()
            return Reply("Copied “${short(target)}”", listOf(Action.Copy(target)))
        }

        if (Regex("^(?:what does (?:this|that|it) say|read (?:this|that|it)(?: to me)?|what(?:'s| is) (?:this|that)|explain (?:this|that)|summari[sz]e (?:this|that))").containsMatchIn(ask)) {
            target ?: return needsTarget()
            return Reply(readOut(target))
        }

        Regex("^type\\s+(.+)$").find(ask)?.let {
            val words = plain.substring(plain.length - it.groupValues[1].length).trim()
            return Reply("Typed “$words”.", listOf(Action.Type(words)))
        }

        Regex("^(?:tap|press|click)(?:\\s+on)?\\s+(.+)$").find(ask)?.let {
            val label = plain.substring(plain.length - it.groupValues[1].length).trim()
            return Reply("Tapped $label.", listOf(Action.Tap(label)))
        }

        if (Regex("^scroll(?: down)?$").matches(ask)) return Reply("Scrolled down.", listOf(Action.Scroll(true)))
        if (ask == "scroll up") return Reply("Scrolled up.", listOf(Action.Scroll(false)))
        if (ask == "back" || ask == "go back") return Reply("Went back.", listOf(Action.Back))
        if (ask == "home" || ask == "go home") return Reply("Home.", listOf(Action.Home))

        if (ask.isEmpty() || ask == "help" || ask.startsWith("what can you do")) {
            return Reply(HELP)
        }

        return Reply("I don't know that one yet. $HELP")
    }

    private fun readOut(text: String): String {
        val end = if (text.last() in ".!?…") "" else "."
        val parts = mutableListOf("It says “$text”$end")
        Regex("\\b(\\d{1,2}(?::\\d{2})?\\s?(?:am|pm))\\b", RegexOption.IGNORE_CASE).find(text)?.let {
            parts += "The time in it is ${it.value}."
        }
        if (text.contains('?')) {
            parts += "It's a question, so it's waiting on an answer. Say “reply to this” and I'll write one."
        }
        return parts.joinToString(" ")
    }

    private fun writeReply(text: String): String {
        val t = text.lowercase()
        return when {
            Regex("\\b(dinner|lunch|breakfast|coffee|drinks)\\b").containsMatchIn(t) && t.contains('?') ->
                "Yes, I'm in! See you then."
            Regex("happy birthday").containsMatchIn(t) -> "Thank you so much!"
            Regex("\\bthank").containsMatchIn(t) -> "Anytime!"
            Regex("\\bsorry\\b").containsMatchIn(t) -> "No worries at all."
            Regex("\\b(can|could|would) you\\b").containsMatchIn(t) -> "Sure, I'll take care of it."
            t.contains('?') -> "Yes, that works for me."
            else -> "Sounds good!"
        }
    }

    private fun short(text: String) = if (text.length <= 40) text else text.take(38).trimEnd() + "…"

    companion object {
        const val HELP = "Try “what does this say”, “reply to this”, “send it”, “copy this”, “open Chrome”, “scroll down”, “tap Settings” or “go home”."
    }
}
