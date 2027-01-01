package app.kodix.kodix

import android.content.Context
import android.os.Environment
import android.os.storage.StorageManager
import java.io.File

/** Where downloads can go: Kodix's own folder on each drive, which needs no permission. */
fun storages(context: Context): List<Map<String, Any?>> {
    val manager = context.getSystemService(Context.STORAGE_SERVICE) as StorageManager
    val mounts = try {
        File("/proc/mounts").readLines()
    } catch (_: Exception) {
        emptyList()
    }
    return context.getExternalFilesDirs(null).filterNotNull()
        .filter { Environment.getExternalStorageState(it) == Environment.MEDIA_MOUNTED }
        .map { folder ->
            val removable = Environment.isExternalStorageRemovable(folder)
            mapOf(
                "path" to folder.absolutePath,
                "name" to (if (removable) manager.getStorageVolume(folder)?.getDescription(context) ?: "Drive" else "Internal storage"),
                "removable" to removable,
                "fat32" to if (removable) isFat32(folder.absolutePath, mounts) else false,
            )
        }
}

/** From the mount table; null when it does not say. /storage/1234-ABCD/... is volume 1234-ABCD. */
internal fun isFat32(path: String, mounts: List<String>): Boolean? {
    val volume = path.removePrefix("/storage/").substringBefore('/')
    val types = mounts.map { it.split(' ') }
        .filter { it.size > 2 && it[1].endsWith("/$volume") }
        .map { it[2].lowercase() }
    return when {
        types.any { it == "vfat" || it == "msdos" } -> true
        types.any { it in setOf("exfat", "texfat", "sdfat", "ntfs", "tntfs", "ufsd", "ext4", "f2fs", "fuseblk") } -> false
        else -> null
    }
}
