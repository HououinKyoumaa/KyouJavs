package com.kyouma.kyoucodej.kyoucodej

import android.app.PictureInPictureParams
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.media.AudioManager
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import android.provider.Settings
import android.util.Rational
import android.view.WindowManager
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream

class MainActivity : FlutterFragmentActivity() {
    private val MEDIA_CHANNEL = "com.kyouma.kyoucodej/media"
    private val UPDATER_CHANNEL = "com.kyouma.kyoucodej/updater"
    private val CONTROLS_CHANNEL = "com.kyouma.kyoucodej/player_controls"
    private val PIP_CHANNEL = "com.kyouma.kyoucodej/pip"
    private val PRIVACY_CHANNEL = "com.kyouma.kyoucodej/privacy"

    private var pipChannel: MethodChannel? = null

    override fun onPictureInPictureModeChanged(
        isInPictureInPictureMode: Boolean,
        newConfig: Configuration
    ) {
        super.onPictureInPictureModeChanged(isInPictureInPictureMode, newConfig)
        pipChannel?.invokeMethod("onPiPModeChanged", isInPictureInPictureMode)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger

        // 1. Media Channel (Save HD Cover & External Player)
        MethodChannel(messenger, MEDIA_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "saveImageToGallery" -> {
                    val bytes = call.argument<ByteArray>("bytes")
                    val filename = call.argument<String>("filename") ?: "KyouCodeJ_cover.jpg"
                    if (bytes == null) {
                        result.error("NO_BYTES", "No image bytes provided", null)
                        return@setMethodCallHandler
                    }
                    try {
                        val savedPath = saveImageBytes(bytes, filename)
                        result.success(savedPath)
                    } catch (e: Exception) {
                        result.error("SAVE_ERROR", e.message, null)
                    }
                }
                "openExternalPlayer" -> {
                    val url = call.argument<String>("url")
                    val referer = call.argument<String>("referer") ?: "https://jav.guru/"
                    val userAgent = call.argument<String>("userAgent") ?: "Mozilla/5.0"
                    val title = call.argument<String>("title") ?: "KyouCodeJ"
                    if (url.isNullOrEmpty()) {
                        result.error("NO_URL", "Empty video url", null)
                        return@setMethodCallHandler
                    }
                    try {
                        val uri = Uri.parse(url)
                        val headers = arrayOf("Referer", referer, "User-Agent", userAgent)
                        val intent = Intent(Intent.ACTION_VIEW).apply {
                            setDataAndType(uri, "video/*")
                            putExtra("title", title)
                            putExtra("headers", headers)
                            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        }
                        startActivity(Intent.createChooser(intent, "Reproducir con..."))
                        result.success(true)
                    } catch (e: Exception) {
                        result.error("INTENT_ERROR", e.message, null)
                    }
                }
                else -> result.notImplemented()
            }
        }

        // 2. Privacy Channel (FLAG_SECURE when app lock is enabled)
        MethodChannel(messenger, PRIVACY_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "setSecureFlag" -> {
                    val enabled = call.argument<Boolean>("enabled") ?: false
                    runOnUiThread {
                        if (enabled) {
                            window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
                        } else {
                            window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
                        }
                    }
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }

        // 3. Picture-in-Picture Channel
        val pChannel = MethodChannel(messenger, PIP_CHANNEL)
        pipChannel = pChannel
        pChannel.setMethodCallHandler { call, result ->
            when (call.method) {
                "enterPiP" -> {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                        try {
                            val builder = PictureInPictureParams.Builder()
                                .setAspectRatio(Rational(16, 9))
                            enterPictureInPictureMode(builder.build())
                            result.success(true)
                        } catch (e: Exception) {
                            result.success(false)
                        }
                    } else {
                        result.success(false)
                    }
                }
                else -> result.notImplemented()
            }
        }

        // 4. Native Player Controls Channel (Brightness & Volume Gestures)
        MethodChannel(messenger, CONTROLS_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "getBrightness" -> {
                    val current = window.attributes.screenBrightness
                    if (current >= 0f) {
                        result.success(current.toDouble())
                    } else {
                        val sysBrightness = try {
                            Settings.System.getInt(
                                contentResolver,
                                Settings.System.SCREEN_BRIGHTNESS
                            ) / 255.0
                        } catch (_: Exception) {
                            0.5
                        }
                        result.success(sysBrightness.coerceIn(0.05, 1.0))
                    }
                }
                "setBrightness" -> {
                    val value = (call.argument<Double>("value") ?: 0.5).toFloat().coerceIn(0.02f, 1.0f)
                    val params = window.attributes
                    params.screenBrightness = value
                    window.attributes = params
                    result.success(true)
                }
                "resetBrightness" -> {
                    val params = window.attributes
                    params.screenBrightness = WindowManager.LayoutParams.BRIGHTNESS_OVERRIDE_NONE
                    window.attributes = params
                    result.success(true)
                }
                "getVolume" -> {
                    try {
                        val audioManager = getSystemService(Context.AUDIO_SERVICE) as AudioManager
                        val max = audioManager.getStreamMaxVolume(AudioManager.STREAM_MUSIC).coerceAtLeast(1)
                        val cur = audioManager.getStreamVolume(AudioManager.STREAM_MUSIC)
                        result.success(cur.toDouble() / max.toDouble())
                    } catch (_: Exception) {
                        result.success(0.5)
                    }
                }
                "setVolume" -> {
                    try {
                        val value = (call.argument<Double>("value") ?: 0.5).coerceIn(0.0, 1.0)
                        val audioManager = getSystemService(Context.AUDIO_SERVICE) as AudioManager
                        val max = audioManager.getStreamMaxVolume(AudioManager.STREAM_MUSIC).coerceAtLeast(1)
                        val target = (value * max).toInt().coerceIn(0, max)
                        audioManager.setStreamVolume(AudioManager.STREAM_MUSIC, target, 0)
                        result.success(true)
                    } catch (_: Exception) {
                        result.success(false)
                    }
                }
                else -> result.notImplemented()
            }
        }

        // 5. App Updater Channel (GitHub OTA + FileProvider Installer)
        MethodChannel(messenger, UPDATER_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "getAppInfo" -> {
                    val pInfo = try {
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                            packageManager.getPackageInfo(
                                packageName,
                                PackageManager.PackageInfoFlags.of(0)
                            )
                        } else {
                            @Suppress("DEPRECATION")
                            packageManager.getPackageInfo(packageName, 0)
                        }
                    } catch (_: Exception) {
                        null
                    }
                    val versionName = pInfo?.versionName ?: "2.0.0"
                    val versionCode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                        pInfo?.longVersionCode ?: 3L
                    } else {
                        @Suppress("DEPRECATION")
                        (pInfo?.versionCode ?: 3).toLong()
                    }
                    result.success(
                        mapOf(
                            "packageName" to applicationContext.packageName,
                            "versionName" to versionName,
                            "versionCode" to versionCode
                        )
                    )
                }
                "getCacheDir" -> {
                    try {
                        val dir = applicationContext.externalCacheDir ?: applicationContext.cacheDir
                        result.success(dir.absolutePath)
                    } catch (e: Exception) {
                        result.error("CACHE_DIR_ERROR", e.message, null)
                    }
                }
                "installApk" -> {
                    val filePath = call.argument<String>("filePath")
                    if (filePath.isNullOrEmpty()) {
                        result.error("INVALID_PATH", "filePath no proporcionado", null)
                        return@setMethodCallHandler
                    }
                    val file = File(filePath)
                    if (!file.exists()) {
                        result.error("FILE_NOT_FOUND", "El APK no existe: $filePath", null)
                        return@setMethodCallHandler
                    }
                    try {
                        val authority = "${applicationContext.packageName}.fileprovider"
                        val uri = FileProvider.getUriForFile(this, authority, file)
                        val intent = Intent(Intent.ACTION_VIEW).apply {
                            setDataAndType(uri, "application/vnd.android.package-archive")
                            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_GRANT_READ_URI_PERMISSION
                        }
                        startActivity(intent)
                        result.success(true)
                    } catch (e: Exception) {
                        result.error("INSTALL_ERROR", e.message, null)
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun saveImageBytes(bytes: ByteArray, filename: String): String {
        val resolver = applicationContext.contentResolver
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val contentValues = ContentValues().apply {
                put(MediaStore.MediaColumns.DISPLAY_NAME, filename)
                put(MediaStore.MediaColumns.MIME_TYPE, "image/jpeg")
                put(MediaStore.MediaColumns.RELATIVE_PATH, Environment.DIRECTORY_PICTURES + "/KyouCodeJ")
                put(MediaStore.MediaColumns.IS_PENDING, 1)
            }
            val uri = resolver.insert(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, contentValues)
                ?: throw Exception("No se pudo crear el archivo en MediaStore")
            resolver.openOutputStream(uri)?.use { out ->
                out.write(bytes)
                out.flush()
            }
            contentValues.clear()
            contentValues.put(MediaStore.MediaColumns.IS_PENDING, 0)
            resolver.update(uri, contentValues, null, null)
            return "Galería (Pictures/KyouCodeJ/$filename)"
        } else {
            val dir = File(
                Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_PICTURES),
                "KyouCodeJ"
            )
            if (!dir.exists()) dir.mkdirs()
            val file = File(dir, filename)
            FileOutputStream(file).use { out ->
                out.write(bytes)
                out.flush()
            }
            return file.absolutePath
        }
    }
}
