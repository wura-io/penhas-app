package br.com.penhas.evidence.core

fun sameRecordingSession(expected: String?, active: String?): Boolean =
    expected != null && active != null && expected.equals(active, ignoreCase = true)

fun recordingFailureEvent(session: String?, message: String): Map<String, Any> {
    val event = mutableMapOf<String, Any>("type" to "state", "state" to "failed", "message" to message)
    if (session != null) event["session"] = session
    return event
}
