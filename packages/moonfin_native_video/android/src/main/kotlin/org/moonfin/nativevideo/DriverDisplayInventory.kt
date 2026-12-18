package org.moonfin.nativevideo

/** A snapshot of public display facts; no Android dependency is needed to qualify it. */
data class DriverDisplayCandidate(
    val id: Int,
    val width: Int,
    val height: Int,
    val valid: Boolean = true,
    val on: Boolean = true,
    val privateDisplay: Boolean = false,
) {
    val displayId: Int get() = id
}

data class DriverDisplayQualification(
    val available: Boolean,
    val reason: String,
    val candidate: DriverDisplayCandidate? = null,
)

object DriverDisplayInventory {
    private const val PRODUCT = "aegean_orange"
    private const val WIDTH = 2000
    private const val HEIGHT = 810

    fun qualify(product: String, candidates: List<DriverDisplayCandidate>): DriverDisplayQualification {
        if (product != PRODUCT) return unavailable("unsupported_product")
        val nondefault = candidates.filter { it.displayId != 0 }
        if (nondefault.isEmpty()) return unavailable("not_found")
        val matching = nondefault.filter { it.width == WIDTH && it.height == HEIGHT }
        if (matching.isEmpty()) return unavailable("wrong_geometry")
        if (matching.size != 1) return unavailable("ambiguous")
        val candidate = matching.single()
        if (!candidate.on) return unavailable("off")
        if (candidate.privateDisplay) return unavailable("private_display")
        if (!candidate.valid) return unavailable("invalid_display")
        return DriverDisplayQualification(true, "ready", candidate)
    }

    fun admitLaunch(
        qualification: DriverDisplayQualification,
        launchAllowed: (Int) -> Boolean,
    ): DriverDisplayQualification {
        val candidate = qualification.candidate
        if (!qualification.available || candidate == null) return qualification
        return try {
            if (launchAllowed(candidate.displayId)) qualification else unavailable("launch_denied")
        } catch (_: Throwable) {
            unavailable("launch_denied")
        }
    }

    private fun unavailable(reason: String) = DriverDisplayQualification(false, reason)
}
