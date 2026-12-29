package com.dart.camera.testing

import android.content.ActivityNotFoundException
import android.content.ContentUris
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import android.util.Size
import androidx.core.content.FileProvider
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.util.concurrent.Executors

/**
 * Lưu/đọc/mở ảnh và video thật qua MediaStore của Android.
 *
 * Dart nhận `uri` là địa chỉ MediaStore của tệp gốc và `path` là bản xem
 * trước JPEG trong bộ nhớ đệm của app (để Image.file đọc được ngay cả khi
 * Android không cho đọc trực tiếp đường dẫn thư viện). Video trả `path`
 * rỗng và mở bằng trình phát hệ thống qua `uri`.
 */
object MediaService {
    private val executor = Executors.newSingleThreadExecutor()

    fun savePhoto(
        context: Context,
        source: File,
        displayName: String,
        mimeType: String,
    ): Uri {
        val resolver = context.contentResolver
        val values = ContentValues().apply {
            put(MediaStore.Images.Media.DISPLAY_NAME, displayName)
            put(MediaStore.Images.Media.MIME_TYPE, mimeType)
            put(MediaStore.Images.Media.DATE_TAKEN, System.currentTimeMillis())
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                put(MediaStore.Images.Media.RELATIVE_PATH, "DCIM/Camera Testing")
                put(MediaStore.Images.Media.IS_PENDING, 1)
            }
        }

        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
            @Suppress("DEPRECATION")
            val directory = File(
                Environment.getExternalStoragePublicDirectory(
                    Environment.DIRECTORY_DCIM,
                ),
                "Camera Testing",
            )
            if (!directory.exists()) directory.mkdirs()
            val destination = File(directory, displayName)
            FileInputStream(source).use { input ->
                FileOutputStream(destination).use { output -> input.copyTo(output) }
            }
            @Suppress("DEPRECATION")
            values.put(MediaStore.Images.Media.DATA, destination.absolutePath)
            values.put(MediaStore.Images.Media.SIZE, destination.length())
            return resolver.insert(
                MediaStore.Images.Media.EXTERNAL_CONTENT_URI,
                values,
            ) ?: Uri.fromFile(destination)
        }

        val uri = resolver.insert(
            MediaStore.Images.Media.EXTERNAL_CONTENT_URI,
            values,
        ) ?: throw IllegalStateException("Không tạo được mục ảnh trong thư viện.")
        try {
            resolver.openOutputStream(uri, "w")?.use { output ->
                FileInputStream(source).use { input -> input.copyTo(output) }
            } ?: throw IllegalStateException("Không mở được tệp ảnh trong thư viện.")
            values.clear()
            values.put(MediaStore.Images.Media.IS_PENDING, 0)
            resolver.update(uri, values, null, null)
            return uri
        } catch (error: Throwable) {
            resolver.delete(uri, null, null)
            throw error
        }
    }

    /** Tạo bản xem trước JPEG đọc được bằng đường dẫn tệp cho Dart. */
    fun createPreviewCopy(context: Context, source: File, baseName: String): String {
        return try {
            val bitmap = decodeSampled(source, maxDimension = 1600) ?: return ""
            val directory = File(context.cacheDir, "media-preview").apply { mkdirs() }
            val safeName = baseName.substringBeforeLast('.')
                .replace(Regex("[^A-Za-z0-9._-]"), "_")
            val preview = File(directory, "$safeName-preview.jpg")
            FileOutputStream(preview).use { output ->
                bitmap.compress(Bitmap.CompressFormat.JPEG, 88, output)
            }
            bitmap.recycle()
            preview.absolutePath
        } catch (_: Throwable) {
            ""
        }
    }

    fun recentMedia(
        context: Context,
        limit: Int,
        callback: (List<Map<String, Any?>>) -> Unit,
    ) {
        val safeLimit = limit.coerceIn(0, 100)
        if (safeLimit == 0) {
            callback(emptyList())
            return
        }
        executor.execute {
            val items = mutableListOf<RecentItem>()
            items += queryCollection(
                context = context,
                collection = MediaStore.Images.Media.EXTERNAL_CONTENT_URI,
                isVideo = false,
                relativePath = "DCIM/Camera Testing/",
                limit = safeLimit,
            )
            items += queryCollection(
                context = context,
                collection = MediaStore.Video.Media.EXTERNAL_CONTENT_URI,
                isVideo = true,
                relativePath = "Movies/Camera Testing/",
                limit = safeLimit,
            )
            val result = items
                .sortedByDescending { it.dateAdded }
                .take(safeLimit)
                .map { item ->
                    mapOf<String, Any?>(
                        "path" to if (item.isVideo) {
                            ""
                        } else {
                            previewForUri(context, item.uri, item.name)
                        },
                        "uri" to item.uri.toString(),
                        "isVideo" to item.isVideo,
                        "name" to item.name,
                    )
                }
            android.os.Handler(android.os.Looper.getMainLooper()).post {
                callback(result)
            }
        }
    }

    fun openMedia(
        activity: MainActivity,
        uriText: String?,
        path: String?,
        isVideo: Boolean,
    ): Boolean {
        val uri = when {
            !uriText.isNullOrBlank() -> Uri.parse(uriText)
            !path.isNullOrBlank() -> {
                val file = File(path)
                if (!file.exists()) return false
                FileProvider.getUriForFile(
                    activity,
                    "${activity.packageName}.fileprovider",
                    file,
                )
            }
            else -> return false
        }
        val mimeType = activity.contentResolver.getType(uri)
            ?: if (isVideo) "video/*" else "image/*"
        val intent = Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(uri, mimeType)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        return try {
            activity.startActivity(intent)
            true
        } catch (_: ActivityNotFoundException) {
            false
        } catch (_: SecurityException) {
            false
        }
    }

    fun displayName(context: Context, uri: Uri): String {
        return try {
            context.contentResolver.query(
                uri,
                arrayOf(MediaStore.MediaColumns.DISPLAY_NAME),
                null,
                null,
                null,
            )?.use { cursor ->
                if (cursor.moveToFirst()) {
                    cursor.getString(0).orEmpty()
                } else {
                    ""
                }
            }.orEmpty()
        } catch (_: Throwable) {
            ""
        }
    }

    private data class RecentItem(
        val uri: Uri,
        val name: String,
        val isVideo: Boolean,
        val dateAdded: Long,
    )

    private fun queryCollection(
        context: Context,
        collection: Uri,
        isVideo: Boolean,
        relativePath: String,
        limit: Int,
    ): List<RecentItem> {
        val projection = mutableListOf(
            MediaStore.MediaColumns._ID,
            MediaStore.MediaColumns.DISPLAY_NAME,
            MediaStore.MediaColumns.DATE_ADDED,
        )
        val selection: String
        val selectionArgs: Array<String>
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            selection =
                "${MediaStore.MediaColumns.RELATIVE_PATH} = ? AND " +
                    "${MediaStore.MediaColumns.OWNER_PACKAGE_NAME} = ?"
            selectionArgs = arrayOf(relativePath, context.packageName)
        } else {
            @Suppress("DEPRECATION")
            projection += MediaStore.MediaColumns.DATA
            @Suppress("DEPRECATION")
            selection = "${MediaStore.MediaColumns.DATA} LIKE ?"
            selectionArgs = arrayOf("%/${relativePath}%")
        }

        val results = mutableListOf<RecentItem>()
        try {
            context.contentResolver.query(
                collection,
                projection.toTypedArray(),
                selection,
                selectionArgs,
                "${MediaStore.MediaColumns.DATE_ADDED} DESC",
            )?.use { cursor ->
                val idIndex = cursor.getColumnIndexOrThrow(MediaStore.MediaColumns._ID)
                val nameIndex =
                    cursor.getColumnIndexOrThrow(MediaStore.MediaColumns.DISPLAY_NAME)
                val dateIndex =
                    cursor.getColumnIndexOrThrow(MediaStore.MediaColumns.DATE_ADDED)
                while (cursor.moveToNext() && results.size < limit) {
                    val id = cursor.getLong(idIndex)
                    val fallbackName = if (isVideo) "video.mp4" else "photo.jpg"
                    results += RecentItem(
                        uri = ContentUris.withAppendedId(collection, id),
                        name = cursor.getString(nameIndex)?.takeIf { it.isNotBlank() }
                            ?: fallbackName,
                        isVideo = isVideo,
                        dateAdded = cursor.getLong(dateIndex),
                    )
                }
            }
        } catch (_: SecurityException) {
            // Chưa có quyền đọc thư viện cũ: trả rỗng thay vì giả dữ liệu.
            return emptyList()
        } catch (_: IllegalArgumentException) {
            return emptyList()
        }
        return results
    }

    private fun previewForUri(context: Context, uri: Uri, name: String): String {
        return try {
            val directory = File(context.cacheDir, "media-preview").apply { mkdirs() }
            val preview = File(
                directory,
                "thumb-${uri.toString().hashCode().toUInt()}.jpg",
            )
            if (preview.exists() && preview.length() > 0L) {
                return preview.absolutePath
            }
            val bitmap = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                context.contentResolver.loadThumbnail(uri, Size(1200, 1200), null)
            } else {
                context.contentResolver.openInputStream(uri)?.use { input ->
                    val bytes = input.readBytes()
                    decodeSampled(bytes, maxDimension = 1200)
                }
            } ?: return ""
            FileOutputStream(preview).use { output ->
                bitmap.compress(Bitmap.CompressFormat.JPEG, 85, output)
            }
            bitmap.recycle()
            preview.absolutePath
        } catch (_: Throwable) {
            ""
        }
    }

    private fun decodeSampled(file: File, maxDimension: Int): Bitmap? {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(file.absolutePath, bounds)
        if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return null
        val options = BitmapFactory.Options().apply {
            inSampleSize = sampleSize(bounds.outWidth, bounds.outHeight, maxDimension)
        }
        return BitmapFactory.decodeFile(file.absolutePath, options)
    }

    private fun decodeSampled(bytes: ByteArray, maxDimension: Int): Bitmap? {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
        if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return null
        val options = BitmapFactory.Options().apply {
            inSampleSize = sampleSize(bounds.outWidth, bounds.outHeight, maxDimension)
        }
        return BitmapFactory.decodeByteArray(bytes, 0, bytes.size, options)
    }

    private fun sampleSize(width: Int, height: Int, maxDimension: Int): Int {
        var sample = 1
        var currentWidth = width
        var currentHeight = height
        while (currentWidth / 2 >= maxDimension || currentHeight / 2 >= maxDimension) {
            currentWidth /= 2
            currentHeight /= 2
            sample *= 2
        }
        return sample
    }
}
