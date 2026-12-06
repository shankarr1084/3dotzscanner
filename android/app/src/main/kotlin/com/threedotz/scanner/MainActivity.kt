package com.threedotz.scanner

import android.Manifest
import android.content.ActivityNotFoundException
import android.content.ClipData
import android.content.ClipDescription
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Color
import android.graphics.ImageDecoder
import android.graphics.pdf.LoadParams
import android.graphics.pdf.PdfRenderer
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.CancellationSignal
import android.os.Handler
import android.os.Looper
import android.os.ParcelFileDescriptor
import android.os.PersistableBundle
import android.print.PageRange
import android.print.PrintAttributes
import android.print.PrintDocumentAdapter
import android.print.PrintDocumentInfo
import android.print.PrintManager
import android.provider.OpenableColumns
import android.util.Log
import android.view.WindowManager
import androidx.activity.result.contract.ActivityResultContracts
import com.google.mlkit.common.MlKitException
import com.google.mlkit.vision.barcode.common.Barcode
import com.google.mlkit.vision.codescanner.GmsBarcodeScannerOptions
import com.google.mlkit.vision.codescanner.GmsBarcodeScanning
import com.google.mlkit.vision.common.InputImage
import com.google.mlkit.vision.documentscanner.GmsDocumentScannerOptions
import com.google.mlkit.vision.documentscanner.GmsDocumentScanning
import com.google.android.gms.common.moduleinstall.ModuleInstall
import com.google.android.gms.common.moduleinstall.ModuleInstallRequest
import com.google.mlkit.vision.text.TextRecognition
import com.google.mlkit.vision.text.TextRecognizer
import com.google.mlkit.vision.text.chinese.ChineseTextRecognizerOptions
import com.google.mlkit.vision.text.devanagari.DevanagariTextRecognizerOptions
import com.google.mlkit.vision.text.japanese.JapaneseTextRecognizerOptions
import com.google.mlkit.vision.text.korean.KoreanTextRecognizerOptions
import com.google.mlkit.vision.text.latin.TextRecognizerOptions
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileOutputStream
import java.util.Locale
import java.util.UUID
import org.json.JSONObject
import java.util.concurrent.Executors

// FlutterFragmentActivity: local_auth's BiometricPrompt needs a FragmentActivity.
class MainActivity : FlutterFragmentActivity() {
    // Latin: bundled model, ships inside the APK, works offline. Other
    // scripts: models installed by Google Play services on request (see
    // prepareOcr). One recognizer per script, created on first use.
    private val recognizers = HashMap<String, TextRecognizer>()

    private fun recognizerFor(language: String?): TextRecognizer {
        val script = resolveScript(language)
        return recognizers.getOrPut(script) {
            when (script) {
                "chinese" -> TextRecognition.getClient(ChineseTextRecognizerOptions.Builder().build())
                "devanagari" -> TextRecognition.getClient(DevanagariTextRecognizerOptions.Builder().build())
                "japanese" -> TextRecognition.getClient(JapaneseTextRecognizerOptions.Builder().build())
                "korean" -> TextRecognition.getClient(KoreanTextRecognizerOptions.Builder().build())
                else -> TextRecognition.getClient(TextRecognizerOptions.DEFAULT_OPTIONS)
            }
        }
    }

    /** "auto": the script of the device language, else Latin. */
    private fun resolveScript(language: String?): String = when (language) {
        null, "auto" -> when (Locale.getDefault().language) {
            "zh" -> "chinese"
            "ja" -> "japanese"
            "ko" -> "korean"
            "hi", "mr", "ne", "sa", "kok", "mai", "bho", "doi" -> "devanagari"
            else -> "latin"
        }
        else -> language
    }
    private val mainHandler = Handler(Looper.getMainLooper())
    private var clearClipboard: Runnable? = null
    private val io = Executors.newSingleThreadExecutor()
    private var pendingPick: MethodChannel.Result? = null
    private var pendingCamera: MethodChannel.Result? = null

    // The document scanner's fallback (used when Google's scanner is not
    // available) opens the camera app, which Android refuses unless the
    // CAMERA permission this app declares has been granted.
    private val requestCamera = registerForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        pendingCamera?.success(granted)
        pendingCamera = null
    }
    private var pendingPickMany: MethodChannel.Result? = null
    private var filesChannel: MethodChannel? = null

    // Files shared into the app, copied to cache/incoming; taken by Dart
    // (takeIncoming). Only touched on the main thread.
    private val incoming = mutableListOf<Map<String, String?>>()

    // Open PDFs for import, by handle. Only touched on the `io` thread:
    // PdfRenderer is not thread-safe.
    private val pdfDocs = HashMap<Int, Pair<ParcelFileDescriptor, PdfRenderer>>()
    private var nextPdfHandle = 1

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

    // Several documents at once (PDFs/images to import), same privacy model.
    private val openDocuments = registerForActivityResult(ActivityResultContracts.OpenMultipleDocuments()) { uris ->
        val result = pendingPickMany ?: return@registerForActivityResult
        pendingPickMany = null
        if (uris.isEmpty()) {
            result.success(null)
        } else {
            copyAllToCache(uris, result)
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        CrashRecorder.install(File(filesDir, NATIVE_CRASH_FILE))
        // Secure before the first frame, so no screenshot, screen recording or
        // recents thumbnail can capture document content during startup.
        window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        super.onCreate(savedInstanceState)
        // A fresh process: copies left by a previous one (crash, kill before
        // import) are stale. Queued before any new copy on the same thread.
        if (savedInstanceState == null) {
            io.execute { File(cacheDir, INCOMING_DIR).deleteRecursively() }
        }
        handleIncoming(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleIncoming(intent)
    }

    /**
     * Share / Open-with: copies the shared PDFs and images into the app's
     * cache while the sender's read grant is valid, then tells Dart. Only
     * content:// URIs from other apps are accepted (no file:// paths, which
     * could point into this app's own private storage).
     */
    private fun handleIncoming(intent: Intent?) {
        if (intent == null || intent.getBooleanExtra(EXTRA_HANDLED, false)) return
        val uris: List<Uri> = when (intent.action) {
            Intent.ACTION_SEND -> listOfNotNull(streamExtra(intent))
            Intent.ACTION_SEND_MULTIPLE -> streamListExtra(intent)
            Intent.ACTION_VIEW -> listOfNotNull(intent.data)
            else -> emptyList()
        }.filter { it.scheme == "content" && it.authority?.startsWith(packageName) != true }
            .take(MAX_INCOMING)
        // Don't import the same intent again after a configuration change or
        // when the activity is recreated.
        intent.putExtra(EXTRA_HANDLED, true)
        if (uris.isEmpty()) return
        io.execute {
            val dir = File(cacheDir, INCOMING_DIR).apply { mkdirs() }
            val copied = uris.mapNotNull { uri ->
                val target = File(dir, UUID.randomUUID().toString())
                try {
                    contentResolver.openInputStream(uri).use { input ->
                        requireNotNull(input) { "cannot open" }
                        target.outputStream().use { input.copyTo(it) }
                    }
                    mapOf("path" to target.absolutePath, "name" to displayName(uri))
                } catch (e: Exception) {
                    target.delete()
                    null
                }
            }
            mainHandler.post {
                incoming.addAll(copied)
                filesChannel?.invokeMethod("incomingAvailable", null)
            }
        }
    }

    @Suppress("DEPRECATION")
    private fun streamExtra(intent: Intent): Uri? =
        if (Build.VERSION.SDK_INT >= 33) {
            intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
        } else {
            intent.getParcelableExtra(Intent.EXTRA_STREAM)
        }

    @Suppress("DEPRECATION")
    private fun streamListExtra(intent: Intent): List<Uri> =
        if (Build.VERSION.SDK_INT >= 33) {
            intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM, Uri::class.java)
        } else {
            intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM)
        } ?: emptyList()

    override fun onDestroy() {
        io.execute {
            for ((pfd, renderer) in pdfDocs.values) {
                renderer.close()
                pfd.close()
            }
            pdfDocs.clear()
        }
        io.shutdown()
        recognizers.values.forEach { it.close() }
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
            if (call.method == "prepare") {
                prepareOcr(call.argument<String>("language"), result)
                return@setMethodCallHandler
            }
            if (call.method != "recognize") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            val recognizer = recognizerFor(call.argument<String>("language"))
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
                    // Model still being installed by Play services: not a
                    // failure of this page; try again later.
                    val code = if (e is MlKitException && e.errorCode == MlKitException.UNAVAILABLE) {
                        "model_unavailable"
                    } else {
                        "ocr_failed"
                    }
                    result.error(code, e.javaClass.simpleName, null)
                }
        }

        // Dart: lib/core/files/file_picker.dart
        val files = MethodChannel(messenger, FILES_CHANNEL)
        filesChannel = files
        files.setMethodCallHandler { call, result ->
            if (call.method == "takeIncoming") {
                result.success(incoming.toList())
                incoming.clear()
                return@setMethodCallHandler
            }
            if (pendingPick != null || pendingPickMany != null) {
                result.error("busy", "picker already open", null)
                return@setMethodCallHandler
            }
            when (call.method) {
                "pickFile" -> {
                    pendingPick = result
                    openDocument.launch(arrayOf("*/*"))
                }
                "pickFiles" -> {
                    val types = call.argument<List<String>>("mimeTypes") ?: listOf("*/*")
                    pendingPickMany = result
                    openDocuments.launch(types.toTypedArray())
                }
                else -> result.notImplemented()
            }
        }

        // Dart: lib/features/import/pdf_renderer.dart
        MethodChannel(messenger, PDF_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "open" -> {
                    val path = call.argument<String>("path")
                    val password = call.argument<String>("password")
                    if (path == null) {
                        result.error("open_failed", "no path", null)
                        return@setMethodCallHandler
                    }
                    io.execute { openPdf(path, password, result) }
                }
                "render" -> {
                    val handle = call.argument<Int>("handle") ?: -1
                    val index = call.argument<Int>("index") ?: -1
                    val maxSide = call.argument<Int>("maxSide") ?: 2000
                    io.execute { renderPdfPage(handle, index, maxSide, result) }
                }
                "close" -> {
                    val handle = call.argument<Int>("handle") ?: -1
                    io.execute {
                        pdfDocs.remove(handle)?.let { (pfd, renderer) ->
                            renderer.close()
                            pfd.close()
                        }
                        mainHandler.post { result.success(null) }
                    }
                }
                "decodeImage" -> {
                    val path = call.argument<String>("path")
                    val maxSide = call.argument<Int>("maxSide") ?: 4000
                    if (path == null) {
                        result.error("decode_failed", "no path", null)
                        return@setMethodCallHandler
                    }
                    io.execute { decodeImage(path, maxSide, result) }
                }
                else -> result.notImplemented()
            }
        }

        // Dart: lib/features/qr/qr_scanner.dart
        MethodChannel(messenger, QR_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "scan" -> scanCode(result)
                "open" -> {
                    val url = call.argument<String>("url")
                    val uri = url?.let { Uri.parse(it) }
                    if (uri == null || uri.scheme?.lowercase() !in OPENABLE_SCHEMES) {
                        result.error("bad_url", null, null)
                        return@setMethodCallHandler
                    }
                    try {
                        startActivity(Intent(Intent.ACTION_VIEW, uri))
                        result.success(null)
                    } catch (e: ActivityNotFoundException) {
                        result.error("no_app", null, null)
                    }
                }
                else -> result.notImplemented()
            }
        }

        // Dart: lib/features/print/print_service.dart
        MethodChannel(messenger, PRINT_CHANNEL).setMethodCallHandler { call, result ->
            if (call.method != "printPdf") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            val bytes = call.argument<ByteArray>("pdf")
            val name = call.argument<String>("jobName") ?: "Document"
            if (bytes == null) {
                result.error("print_failed", "no data", null)
                return@setMethodCallHandler
            }
            try {
                val printManager = getSystemService(Context.PRINT_SERVICE) as PrintManager
                printManager.print(name, PdfBytesAdapter(bytes, name) { result.success(null) }, null)
            } catch (e: Exception) {
                result.error("print_failed", e.javaClass.simpleName, null)
            }
        }

        // Dart: lib/features/scan/cunning_page_capture.dart
        MethodChannel(messenger, CAMERA_CHANNEL).setMethodCallHandler { call, result ->
            if (call.method == "googleScannerStatus") {
                // The scanner plugin silently switches to its fallback when
                // Google's scanner can't start; this reports why (null: OK).
                try {
                    GmsDocumentScanning.getClient(GmsDocumentScannerOptions.Builder().build())
                        .getStartScanIntent(this)
                        .addOnSuccessListener { result.success(null) }
                        .addOnFailureListener { e -> result.success("${e.javaClass.simpleName}: ${e.message}") }
                } catch (e: Exception) {
                    result.success("${e.javaClass.simpleName}: ${e.message}")
                }
                return@setMethodCallHandler
            }
            if (call.method != "requestPermission") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            if (checkSelfPermission(Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED) {
                result.success(true)
            } else if (pendingCamera != null) {
                result.error("busy", null, null)
            } else {
                pendingCamera = result
                requestCamera.launch(Manifest.permission.CAMERA)
            }
        }

        // Dart: lib/core/logging/error_log.dart (DeviceInfo)
        MethodChannel(messenger, DIAGNOSTICS_CHANNEL).setMethodCallHandler { call, result ->
            if (call.method != "info") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            @Suppress("DEPRECATION")
            val pkg = packageManager.getPackageInfo(packageName, 0)
            @Suppress("DEPRECATION")
            val build = if (Build.VERSION.SDK_INT >= 28) pkg.longVersionCode else pkg.versionCode.toLong()
            result.success(
                mapOf(
                    "appVersion" to "${pkg.versionName} ($build)",
                    "model" to "${Build.MANUFACTURER} ${Build.MODEL}",
                    "os" to "Android ${Build.VERSION.RELEASE} (API ${Build.VERSION.SDK_INT})",
                ),
            )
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

    /**
     * Copies every picked document into the app's cache (off the main thread)
     * and returns [{path, name}]. On failure, copies made so far are deleted.
     */
    private fun copyAllToCache(uris: List<Uri>, result: MethodChannel.Result) {
        io.execute {
            val copied = mutableListOf<File>()
            try {
                val dir = File(cacheDir, "picked").apply { mkdirs() }
                val out = uris.map { uri ->
                    val target = File(dir, UUID.randomUUID().toString())
                    copied.add(target)
                    contentResolver.openInputStream(uri).use { input ->
                        requireNotNull(input) { "cannot open" }
                        target.outputStream().use { input.copyTo(it) }
                    }
                    mapOf("path" to target.absolutePath, "name" to displayName(uri))
                }
                mainHandler.post { result.success(out) }
            } catch (e: Exception) {
                copied.forEach { it.delete() }
                mainHandler.post { result.error("pick_failed", e.javaClass.simpleName, null) }
            }
        }
    }

    private fun displayName(uri: Uri): String? = try {
        contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
            ?.use { c -> if (c.moveToFirst()) c.getString(0) else null }
    } catch (e: Exception) {
        null
    }

    // ---- PDF import (android.graphics.pdf: part of the OS, no PDFium copy) ----

    private fun openPdf(path: String, password: String?, result: MethodChannel.Result) {
        var pfd: ParcelFileDescriptor? = null
        try {
            pfd = ParcelFileDescriptor.open(File(path), ParcelFileDescriptor.MODE_READ_ONLY)
            val renderer = if (password != null && Build.VERSION.SDK_INT >= 35) {
                PdfRenderer(pfd, LoadParams.Builder().setPassword(password).build())
            } else {
                PdfRenderer(pfd)
            }
            val handle = nextPdfHandle++
            pdfDocs[handle] = pfd to renderer
            val count = renderer.pageCount
            mainHandler.post { result.success(mapOf("handle" to handle, "pageCount" to count)) }
        } catch (e: SecurityException) {
            // Password-protected. Opening those needs LoadParams (Android 15+).
            pfd?.close()
            val code = when {
                Build.VERSION.SDK_INT < 35 -> "password_unsupported"
                password == null -> "password_required"
                else -> "wrong_password"
            }
            mainHandler.post { result.error(code, null, null) }
        } catch (e: Exception) {
            pfd?.close()
            mainHandler.post { result.error("open_failed", e.javaClass.simpleName, null) }
        }
    }

    private fun renderPdfPage(handle: Int, index: Int, maxSide: Int, result: MethodChannel.Result) {
        val renderer = pdfDocs[handle]?.second
        if (renderer == null || index < 0 || index >= renderer.pageCount) {
            mainHandler.post { result.error("render_failed", "bad page", null) }
            return
        }
        try {
            val jpeg = renderer.openPage(index).use { page ->
                // page.width/height are in points (1/72 in).
                val scale = maxSide.toFloat() / maxOf(page.width, page.height)
                val w = maxOf(1, (page.width * scale).toInt())
                val h = maxOf(1, (page.height * scale).toInt())
                val bitmap = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
                bitmap.eraseColor(Color.WHITE) // transparent PDFs would turn black in JPEG
                page.render(bitmap, null, null, PdfRenderer.Page.RENDER_MODE_FOR_PRINT)
                toJpeg(bitmap)
            }
            mainHandler.post { result.success(jpeg) }
        } catch (e: Exception) {
            mainHandler.post { result.error("render_failed", e.javaClass.simpleName, null) }
        }
    }

    /**
     * Asks Google Play services to install the model for [language] (Latin is
     * bundled). Replies true once installed, false if the download is still
     * running; the indexer retries pending pages later.
     */
    private fun prepareOcr(language: String?, result: MethodChannel.Result) {
        if (resolveScript(language) == "latin") {
            result.success(true)
            return
        }
        val request = ModuleInstallRequest.newBuilder()
            .addApi(recognizerFor(language))
            .build()
        ModuleInstall.getClient(this).installModules(request)
            .addOnSuccessListener { response -> result.success(response.areModulesAlreadyInstalled()) }
            .addOnFailureListener { e -> result.error("install_failed", e.javaClass.simpleName, null) }
    }

    /** Google code scanner: its own camera UI, no camera permission needed. */
    private fun scanCode(result: MethodChannel.Result) {
        var replied = false
        fun reply(block: () -> Unit) {
            if (!replied) {
                replied = true
                block()
            }
        }
        val options = GmsBarcodeScannerOptions.Builder()
            .setBarcodeFormats(Barcode.FORMAT_ALL_FORMATS)
            .enableAutoZoom()
            .build()
        GmsBarcodeScanning.getClient(this, options).startScan()
            .addOnSuccessListener { barcode ->
                reply {
                    result.success(
                        mapOf(
                            "value" to (barcode.rawValue ?: ""),
                            "format" to barcodeFormatName(barcode.format),
                        ),
                    )
                }
            }
            .addOnCanceledListener { reply { result.success(null) } }
            .addOnFailureListener { e ->
                val code = if (e is MlKitException && e.errorCode == MlKitException.UNAVAILABLE) {
                    "unavailable" // module still downloading in Play services
                } else {
                    "scan_failed"
                }
                reply { result.error(code, e.javaClass.simpleName, null) }
            }
    }

    private fun barcodeFormatName(format: Int): String = when (format) {
        Barcode.FORMAT_QR_CODE -> "QR"
        Barcode.FORMAT_AZTEC -> "Aztec"
        Barcode.FORMAT_DATA_MATRIX -> "DataMatrix"
        Barcode.FORMAT_PDF417 -> "PDF417"
        Barcode.FORMAT_EAN_13 -> "EAN-13"
        Barcode.FORMAT_EAN_8 -> "EAN-8"
        Barcode.FORMAT_UPC_A -> "UPC-A"
        Barcode.FORMAT_UPC_E -> "UPC-E"
        Barcode.FORMAT_CODE_128 -> "Code 128"
        Barcode.FORMAT_CODE_39 -> "Code 39"
        Barcode.FORMAT_CODE_93 -> "Code 93"
        Barcode.FORMAT_CODABAR -> "Codabar"
        Barcode.FORMAT_ITF -> "ITF"
        else -> ""
    }

    /** Image formats Dart's decoder can't read (e.g. HEIC), upright, as JPEG. */
    private fun decodeImage(path: String, maxSide: Int, result: MethodChannel.Result) {
        try {
            val bitmap = if (Build.VERSION.SDK_INT >= 28) {
                // ImageDecoder applies the EXIF orientation itself.
                ImageDecoder.decodeBitmap(ImageDecoder.createSource(File(path))) { decoder, info, _ ->
                    val s = info.size
                    val scale = minOf(1f, maxSide.toFloat() / maxOf(s.width, s.height))
                    decoder.setTargetSize(
                        maxOf(1, (s.width * scale).toInt()),
                        maxOf(1, (s.height * scale).toInt()),
                    )
                    decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
                }
            } else {
                BitmapFactory.decodeFile(path) ?: throw IllegalArgumentException("undecodable")
            }
            val jpeg = toJpeg(bitmap)
            mainHandler.post { result.success(jpeg) }
        } catch (e: Exception) {
            mainHandler.post { result.error("decode_failed", e.javaClass.simpleName, null) }
        }
    }

    private fun toJpeg(bitmap: Bitmap): ByteArray {
        val out = ByteArrayOutputStream()
        bitmap.compress(Bitmap.CompressFormat.JPEG, 92, out)
        bitmap.recycle()
        return out.toByteArray()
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
        const val PDF_CHANNEL = "com.threedotz.scanner/pdf"
        const val PRINT_CHANNEL = "com.threedotz.scanner/print"
        const val QR_CHANNEL = "com.threedotz.scanner/qr"
        const val DIAGNOSTICS_CHANNEL = "com.threedotz.scanner/diagnostics"
        const val CAMERA_CHANNEL = "com.threedotz.scanner/camera"

        /** Read by ErrorLog (Dart) at the next start; see CrashRecorder. */
        const val NATIVE_CRASH_FILE = "native_crash.jsonl"
        const val INCOMING_DIR = "incoming"
        const val EXTRA_HANDLED = "com.threedotz.scanner.HANDLED"
        const val MAX_INCOMING = 100

        /** Links a scanned code may open in another app. */
        val OPENABLE_SCHEMES = setOf("http", "https", "mailto", "tel", "sms", "geo")
    }
}

/**
 * Hands an in-memory PDF to the Android print framework. The bytes are only
 * written to the descriptor the print spooler provides (no file of ours), and
 * zeroed when the print dialog closes. [done] is called exactly once then.
 */
private class PdfBytesAdapter(
    private val pdf: ByteArray,
    private val name: String,
    private val done: () -> Unit,
) : PrintDocumentAdapter() {
    override fun onLayout(
        oldAttributes: PrintAttributes?,
        newAttributes: PrintAttributes,
        cancellationSignal: CancellationSignal,
        callback: LayoutResultCallback,
        extras: Bundle?,
    ) {
        if (cancellationSignal.isCanceled) {
            callback.onLayoutCancelled()
            return
        }
        val info = PrintDocumentInfo.Builder(name)
            .setContentType(PrintDocumentInfo.CONTENT_TYPE_DOCUMENT)
            .build()
        callback.onLayoutFinished(info, oldAttributes == null)
    }

    override fun onWrite(
        pages: Array<out PageRange>,
        destination: ParcelFileDescriptor,
        cancellationSignal: CancellationSignal,
        callback: WriteResultCallback,
    ) {
        try {
            FileOutputStream(destination.fileDescriptor).use { it.write(pdf) }
            if (cancellationSignal.isCanceled) {
                callback.onWriteCancelled()
            } else {
                callback.onWriteFinished(arrayOf(PageRange.ALL_PAGES))
            }
        } catch (e: Exception) {
            callback.onWriteFailed(e.javaClass.simpleName)
        }
    }

    override fun onFinish() {
        pdf.fill(0)
        done()
    }
}

/**
 * Records crashes in Kotlin/Java code (which end the process before Dart
 * can see them) to [file], one JSON line each, then lets Android handle the
 * crash as usual. Dart's ErrorLog imports and deletes the file at the next
 * start. Stays on the device; shared only by the user.
 */
private class CrashRecorder(
    private val file: File,
    private val previous: Thread.UncaughtExceptionHandler?,
) : Thread.UncaughtExceptionHandler {
    override fun uncaughtException(thread: Thread, error: Throwable) {
        try {
            if (!file.exists() || file.length() < MAX_BYTES) {
                val line = JSONObject()
                    .put("t", System.currentTimeMillis())
                    .put("type", error.javaClass.name)
                    .put("msg", error.message ?: "")
                    .put("stack", Log.getStackTraceString(error).take(MAX_STACK))
                file.appendText(line.toString() + "\n")
            }
        } catch (_: Throwable) {
            // Never let recording hide the original crash.
        }
        previous?.uncaughtException(thread, error)
    }

    companion object {
        private const val MAX_BYTES = 64_000L
        private const val MAX_STACK = 6_000

        fun install(file: File) {
            val current = Thread.getDefaultUncaughtExceptionHandler()
            if (current is CrashRecorder) return
            Thread.setDefaultUncaughtExceptionHandler(CrashRecorder(file, current))
        }
    }
}
