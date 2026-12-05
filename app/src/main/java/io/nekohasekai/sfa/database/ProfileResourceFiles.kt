package io.nekohasekai.sfa.database

import java.io.File

/** Deletes only importer-owned resources after a successful profile transaction. */
internal object ProfileResourceFiles {
    private val stem = Regex("resource-[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}")
    private val owned = Regex("${stem.pattern}(\\.[A-Za-z0-9]+)?")

    /** Caller serializes profile writes; any incomplete reference scan keeps every file. */
    fun clean(directory: File, profileFiles: List<File>) {
        val candidates = directory.listFiles()?.filter { it.isFile && owned.matches(it.name) }.orEmpty()
        if (candidates.isEmpty()) return
        val used = mutableSetOf<String>()
        try {
            for (profile in profileFiles) {
                profile.reader().use { reader ->
                    ProfileJsonc.strings(reader) { text -> stem.findAll(text).forEach { used.add(it.value) } }
                }
            }
        } catch (_: Exception) {
            // Missing, unreadable or malformed configurations may still own
            // resources needed for recovery. A later successful edit retries.
            return
        }
        for (file in candidates) {
            if (file.name.substringBefore('.') !in used) file.delete()
        }
    }
}
