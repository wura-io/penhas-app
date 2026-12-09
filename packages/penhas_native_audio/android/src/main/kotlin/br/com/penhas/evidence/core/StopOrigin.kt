package br.com.penhas.evidence.core

fun stopSourceOnServiceDestruction(stopRequested: Boolean, source: String): String =
    if (stopRequested) source else "native_observation"
