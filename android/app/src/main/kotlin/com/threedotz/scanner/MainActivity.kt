package com.threedotz.scanner

import android.content.ClipData
import android.content.ClipDescription
import android.content.ClipboardManager
import android.content.Context
import android.net.Uri
import android.graphics.BitmapFactory
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.PersistableBundle
import android.view.WindowManager
import androidx.activity.result.contract.ActivityResultContracts
import com.google.mlkit.vision.common.InputImage
import com.google.mlkit.vision.text.TextRecognition
import com.google.mlkit.vision.text.latin.TextRecognizerOptions
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.UUID
import java.util.concurrent.Executors

// FlutterFragmentActivity: local_auth's BiometricPrompt needs a FragmentActivity.
class MainActivity : FlutterFragmentActivity() {
    // Bundled Latin model: ships inside the APK, never downloaded, works offline.
    private val recognizer by lazy { TextRecognition.getClient(TextRecognizerOptions.DEFAULT_OPTIONS) }
    private val mainHandler = Handler(Looper.getMainLooper())
    private var clearClipboard: Runnable? = null
    private val io = Executors.newSingleThreadExecutor()
    private var pendingPick: MethodChannel.Result? = null

    // System "open document" picker (Storage Access Framework): access to the
    // one chosen file only, no storage permission. Registered at construction
    // time, as the Activity Result API requires.
    private val openDocument = registerForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
        val result = pendingPick ?: return@registerForActivityResult
        pendingPick = null
        if (uri == null) {
            result.success(null)
        } else {
            copyToCache(uri, result)
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        // Secure before the first frame, so no screenshot, screen recording or
        // recents thumbnail can capture document content during startup.
        window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        super.onCreate(savedInstanceState)
    }

    override fun onDestroy() {
        io.shutdown()
        recognizer.close()
        super.onDestroy()
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger

        MethodChannel(messenger, SECURE_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "setSecure" -> {
                    if (call.argument<Boolean>("enabled") == true) {
                        window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
                    } else {
                        window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
                    }
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }

        // Dart: lib/features/ocr/ocr_engine.dart
        MethodChannel(messenger, OCR_CHANNEL).setMethodCallHandler { call, result ->
            if (call.method != "recognize") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            val bytes = call.argument<ByteArray>("image")
            val bitmap = bytes?.let { BitmapFactory.decodeByteArray(it, 0, it.size) }
            if (bitmap == null) {
                result.error("ocr_failed", "Undecodable image", null)
                return@setMethodCallHandler
            }
            val w = bitmap.width.toDouble()
            val h = bitmap.height.toDouble()
            // Pages are stored upright (orientation baked in), so rotation 0.
            recognizer.process(InputImage.fromBitmap(bitmap, 0))
                .addOnSuccessListener { text ->
                    val lines = text.textBlocks.flatMap { it.lines }.mapNotNull { line ->
                        val box = line.boundingBox ?: return@mapNotNull null
                        mapOf(
                            "text" to line.text,
                            "left" to box.left / w,
                            "top" to box.top / h,
                            "width" to box.width() / w,
                            "height" to box.height() / h,
                        )
                    }
                    bitmap.recycle()
                    result.success(mapOf("lines" to lines))
                }
                .addOnFailureListener { e ->
                    bitmap.recycle()
                    result.error("ocr_failed", e.javaClass.simpleName, null)
                }
        }

        // Dart: lib/core/files/file_picker.dart
        MethodChannel(messenger, FILES_CHANNEL).setMethodCallHandler { call, result ->
            if (call.method != "pickFile") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            if (pendingPick != null) {
                result.error("busy", "picker already open", null)
                return@setMethodCallHandler
            }
            pendingPick = result
            openDocument.launch(arrayOf("*/*"))
        }

        // Dart: lib/core/security/sensitive_clipboard.dart
        MethodChannel(messenger, CLIPBOARD_CHANNEL).setMethodCallHandler { call, result ->
            if (call.method != "copySensitive") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            val text = call.argument<String>("text") ?: ""
            val seconds = call.argument<Int>("clearAfterSeconds") ?: 60
            copySensitive(text, seconds)
            result.success(null)
        }
    }

    /** Copies the picked document into the app's cache (off the main thread). */
    private fun copyToCache(uri: Uri, result: MethodChannel.Result) {
        io.execute {
            try {
                val dir = File(cacheDir, "picked").apply { mkdirs() }
                val target = File(dir, UUID.randomUUID().toString())
                contentResolver.openInputStream(uri).use { input ->
                    requireNotNull(input) { "cannot open" }
                    target.outputStream().use { input.copyTo(it) }
                }
                mainHandler.post { result.success(target.absolutePath) }
            } catch (e: Exception) {
                mainHandler.post { result.error("pick_failed", e.javaClass.simpleName, null) }
            }
        }
    }

    private fun copySensitive(text: String, clearAfterSeconds: Int) {
        val clipboard = getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
        val clip = ClipData.newPlainText("", text)
        // Android 13+: hides the content from the clipboard preview overlay and
        // keyboard suggestions. (The constant only exists from API 33; the raw
        // key is honoured there and ignored on older versions.)
        clip.description.extras = PersistableBundle().apply {
            putBoolean(
                if (Build.VERSION.SDK_INT >= 33) ClipDescription.EXTRA_IS_SENSITIVE
                else "android.content.extra.IS_SENSITIVE",
                true,
            )
        }
        clipboard.setPrimaryClip(clip)

        clearClipboard?.let { mainHandler.removeCallbacks(it) }
        val clear = Runnable {
            // Only clear if the clipboard still holds what we put there.
            val current = clipboard.primaryClip?.takeIf { it.itemCount > 0 }?.getItemAt(0)?.text
            if (current?.toString() == text) {
                if (Build.VERSION.SDK_INT >= 28) {
                    clipboard.clearPrimaryClip()
                } else {
                    clipboard.setPrimaryClip(ClipData.newPlainText("", ""))
                }
            }
        }
        clearClipboard = clear
        mainHandler.postDelayed(clear, clearAfterSeconds * 1000L)
    }

    private companion object {
        const val SECURE_CHANNEL = "com.threedotz.scanner/secure_window"
        const val OCR_CHANNEL = "com.threedotz.scanner/ocr"
        const val CLIPBOARD_CHANNEL = "com.threedotz.scanner/clipboard"
        const val FILES_CHANNEL = "com.threedotz.scanner/files"
    }
}
