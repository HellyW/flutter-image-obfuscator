package com.hellyw.image_obfuscator

import android.Manifest
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.MediaStore
import android.provider.OpenableColumns
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream

/**
 * Native bridge for the Dart PlatformBridge:
 * - latest screenshot from MediaStore (best effort; needs photo access)
 * - clipboard image
 * - incoming share intents (ACTION_SEND / SEND_MULTIPLE images)
 * - app shortcuts and the imageobfuscator:// URL scheme
 *
 * Note: Android apps cannot silently capture other apps' screens; the
 * user takes a system screenshot first, then this reads the newest one.
 */
class MainActivity : FlutterActivity() {
    private var channel: MethodChannel? = null
    private var pendingEntry: Map<String, Any?>? = null
    private var pendingScreenshotResult: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        channel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "com.hellyw.image_obfuscator/platform"
        )
        channel?.setMethodCallHandler { call, result ->
            when (call.method) {
                "getLatestScreenshot" -> latestScreenshot(result)
                "getClipboardImage" -> result.success(clipboardImage())
                "getInitialEntry" -> {
                    val entry = pendingEntry
                    pendingEntry = null
                    result.success(entry)
                }
                else -> result.notImplemented()
            }
        }
        pendingEntry = entryFromIntent(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        val entry = entryFromIntent(intent) ?: return
        val ch = channel
        if (ch != null) {
            ch.invokeMethod("onEntry", entry)
        } else {
            pendingEntry = entry
        }
    }

    // ------------------------------------------------------------ entries

    private fun entryFromIntent(intent: Intent?): Map<String, Any?>? {
        if (intent == null) return null
        return when (intent.action) {
            Intent.ACTION_SEND -> {
                val uri = streamUri(intent)
                val image = uri?.let { readImage(it) }
                if (image == null) null
                else mapOf("mode" to "encrypt", "images" to listOf(image))
            }
            Intent.ACTION_SEND_MULTIPLE -> {
                val uris = streamUris(intent)
                val images = uris.mapNotNull { readImage(it) }
                if (images.isEmpty()) null
                else mapOf("mode" to "encrypt", "images" to images)
            }
            Intent.ACTION_VIEW -> {
                val data = intent.data ?: return null
                if (data.scheme != "imageobfuscator") return null
                mapOf(
                    "mode" to data.getQueryParameter("mode"),
                    "entry" to data.getQueryParameter("entry"),
                )
            }
            else -> null
        }
    }

    @Suppress("DEPRECATION")
    private fun streamUri(intent: Intent): Uri? {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
        } else {
            intent.getParcelableExtra(Intent.EXTRA_STREAM) as? Uri
        }
    }

    @Suppress("DEPRECATION")
    private fun streamUris(intent: Intent): List<Uri> {
        val list: ArrayList<Uri>? =
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM, Uri::class.java)
            } else {
                @Suppress("UNCHECKED_CAST")
                intent.getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM)
            }
        return list ?: emptyList()
    }

    private fun readImage(uri: Uri): Map<String, Any?>? {
        return try {
            val bytes = contentResolver.openInputStream(uri)?.use { input ->
                val output = ByteArrayOutputStream()
                val buffer = ByteArray(64 * 1024)
                var total = 0
                while (true) {
                    val read = input.read(buffer)
                    if (read < 0) break
                    total += read
                    if (total > MAX_IMAGE_BYTES) return null
                    output.write(buffer, 0, read)
                }
                output.toByteArray()
            } ?: return null
            mapOf("name" to displayName(uri), "bytes" to bytes)
        } catch (e: Exception) {
            null
        }
    }

    private fun displayName(uri: Uri): String {
        try {
            contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
                ?.use { cursor ->
                    if (cursor.moveToFirst()) {
                        val name = cursor.getString(0)
                        if (!name.isNullOrBlank()) return name
                    }
                }
        } catch (e: Exception) {
            // Fall through to the default name.
        }
        return "shared-image.png"
    }

    // ------------------------------------------------------ latest screenshot

    private fun latestScreenshot(result: MethodChannel.Result) {
        val image = queryLatestScreenshot()
        if (image != null) {
            result.success(image)
            return
        }
        // Without photo access MediaStore only returns our own images, so
        // ask once and retry; if refused, report PERMISSION_DENIED and let
        // the UI fall back to manual picking.
        val permission = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            Manifest.permission.READ_MEDIA_IMAGES
        } else {
            Manifest.permission.READ_EXTERNAL_STORAGE
        }
        if (checkSelfPermission(permission) != PackageManager.PERMISSION_GRANTED) {
            pendingScreenshotResult = result
            requestPermissions(arrayOf(permission), REQUEST_PHOTO_PERMISSION)
        } else {
            result.success(null)
        }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != REQUEST_PHOTO_PERMISSION) return
        val result = pendingScreenshotResult ?: return
        pendingScreenshotResult = null
        if (grantResults.firstOrNull() == PackageManager.PERMISSION_GRANTED) {
            result.success(queryLatestScreenshot())
        } else {
            result.error("PERMISSION_DENIED", "Photo access denied", null)
        }
    }

    private fun queryLatestScreenshot(): Map<String, Any?>? {
        val collection = MediaStore.Images.Media.EXTERNAL_CONTENT_URI
        val projection = arrayOf(MediaStore.Images.Media._ID, MediaStore.Images.Media.DISPLAY_NAME)
        // Screenshots live in a Screenshots bucket/path on stock Android and
        // most OEM ROMs; match either signal, newest first.
        val selection: String
        val args: Array<String>
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            selection = "${MediaStore.Images.Media.RELATIVE_PATH} LIKE ? OR " +
                "${MediaStore.Images.Media.BUCKET_DISPLAY_NAME} LIKE ?"
            args = arrayOf("%Screenshot%", "%Screenshot%")
        } else {
            @Suppress("DEPRECATION")
            selection = "${MediaStore.Images.Media.DATA} LIKE ?"
            args = arrayOf("%Screenshot%")
        }
        try {
            contentResolver.query(
                collection,
                projection,
                selection,
                args,
                "${MediaStore.Images.Media.DATE_ADDED} DESC"
            )?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val id = cursor.getLong(0)
                    val name = cursor.getString(1) ?: "screenshot.png"
                    val uri = Uri.withAppendedPath(collection, id.toString())
                    val image = readImage(uri)
                    if (image != null) {
                        return mapOf("name" to name, "bytes" to image["bytes"])
                    }
                }
            }
        } catch (e: Exception) {
            // Best effort only; the UI offers manual picking as fallback.
        }
        return null
    }

    // ------------------------------------------------------------ clipboard

    private fun clipboardImage(): Map<String, Any?>? {
        val clipboard = getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager
            ?: return null
        val clip: ClipData = clipboard.primaryClip ?: return null
        for (i in 0 until clip.itemCount) {
            val uri = clip.getItemAt(i).uri ?: continue
            val image = readImage(uri)
            if (image != null) {
                return mapOf("name" to "clipboard.png", "bytes" to image["bytes"])
            }
        }
        return null
    }

    companion object {
        private const val REQUEST_PHOTO_PERMISSION = 4711
        private const val MAX_IMAGE_BYTES = 64 * 1024 * 1024
    }
}
