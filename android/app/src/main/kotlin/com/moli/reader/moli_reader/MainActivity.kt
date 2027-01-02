package com.moli.reader.moli_reader

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.content.ContentValues
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.content.pm.ApplicationInfo
import android.net.Uri
import android.os.BatteryManager
import android.os.Build
import android.os.ParcelFileDescriptor
import android.os.SystemClock
import android.os.Environment
import android.provider.DocumentsContract
import android.provider.MediaStore
import android.provider.OpenableColumns
import android.system.ErrnoException
import android.system.Os
import android.system.OsConstants
import android.util.Log
import android.media.AudioManager
import android.speech.SpeechRecognizer
import android.view.KeyEvent
import android.view.WindowManager
import android.webkit.CookieManager
import android.widget.Toast
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream
import java.security.MessageDigest
import java.util.UUID
import java.util.concurrent.Executors

/**
 * Storage Access Framework bridge.
 *
 * In-app picks are validated and handed to Dart as pending candidates.
 * Dart takes the persistable grant and either imports by reference or
 * reports that the chosen location cannot be retained. It never makes
 * an app-private fallback copy.
 *
 * Files opened/shared from another app have only a transient sender
 * grant. They are written straight into the user's default import
 * folder (a persisted ACTION_OPEN_DOCUMENT_TREE grant, see the
 * import_dir channel); the first third-party import asks for that
 * folder once, and cancelling — or any write failure — falls back
 * to a copy under filesDir/incoming_books/ so the book still
 * imports. Only the saved copy (tree document or internal file) is
 * delivered for import, never the transient source URI.
 *
 * Limits: at most [maxPickCount] files per pick/share, at most
 * [maxFileBytes] per file and [maxBatchBytes] per batch. Picks are
 * isolated per file (1.0.9): a bad file yields an error entry for
 * that file only and never deletes the rest of the batch.
 *
 * The native_files channel also serves referenced documents for Dart:
 * checkUri / sha256Uri / sha256UriWithSize / openFd / closeFd /
 * releasePersistable / takePersistable / copyUriToTemp. Dart still
 * uses copyToTemp only as a short-lived parsing file for eager
 * formats, and must always delete it after parsing.
 */
class MainActivity : FlutterActivity() {
    private val channelName = "com.moli.reader/native_files"
    private val pickRequest = 41371
    private val importDirRequest = 41376
    private val createDocumentRequest = 41379
    // Same prefs/key the old folder-access gate used, so a folder the
    // user already granted becomes the third-party import default.
    private val importDirPrefs = "moli_folder_access"
    private val importDirUriKey = "tree_uri"

    /** One validated third-party source waiting to be written out. */
    private data class IncomingSource(
        val uri: Uri,
        val displayName: String,
        val size: Long
    )

    private data class TreeChild(
        val documentId: String,
        val name: String,
        val size: Long?
    )

    // Fds handed to Dart by openFd, kept alive here until closeFd.
    private val openFds = HashMap<Int, ParcelFileDescriptor>()
    private val io = Executors.newSingleThreadExecutor()

    private var incomingChannel: MethodChannel? = null
    private var saveChannel: MethodChannel? = null

    // Reader channel (1.0.9): volume-key page turns + keep screen
    // on, enabled by Dart only while the reader is visible.
    private var readerChannel: MethodChannel? = null
    @Volatile
    private var volumeKeyEnabled = false



    // 存图 permission wait (1.0.22, Android <= 9 only): the Dart
    // result plus payload held while the system permission dialog
    // is up; answered in onRequestPermissionsResult.
    private var pendingGalleryResult: MethodChannel.Result? = null
    private var pendingGalleryBytes: ByteArray? = null
    private var pendingGalleryName: String = "茉莉-分享卡.png"
    private var pendingGalleryMimeType: String = "image/png"
    private val galleryPermissionRequest = 41373

    companion object {
        // Pick/save state is process-static, not per-Activity: the
        // system picker and save dialog outlive an Activity
        // recreation (don't-keep-activities, uncovered config
        // changes), and the result is delivered to the *new*
        // Activity instance. Instance fields made onPickResult see
        // pendingResult == null and drop the result, leaving the
        // Dart pickBooks() Future hanging forever (1.0.11).
        private var pendingResult: MethodChannel.Result? = null
        private var pendingResultEngine: FlutterEngine? = null
        // The import-folder picker outlives an Activity recreation
        // just like the system picker. Keep the waiting Dart result
        // and any third-party batch that triggered the picker
        // process-static so a recreated Activity still receives the
        // result and writes the batch (once, however many files).
        private var pendingImportDirResult: MethodChannel.Result? = null
        private var pendingIncomingBatch: MutableList<IncomingSource>? = null
        // Backup save picker (ACTION_CREATE_DOCUMENT): same
        // process-static rationale as pendingResult above.
        private var pendingCreateDocumentResult: MethodChannel.Result? = null
        private var pendingCreateDocumentName: String? = null

        private const val TAG = "MoliImport"
        private const val maxPickCount = 50
        private const val maxFileBytes = 600L * 1024 * 1024
        private const val maxExtensionBytes = 2L * 1024 * 1024
        private const val maxBatchBytes = 2L * 1024 * 1024 * 1024
    }

    // Cold-start predictive back (1.0.21). Device evidence so
    // far, each step falsifying one axis: 1.0.18 same-mode
    // system-UI re-apply, 1.0.19 mode change + decorFits, and
    // 1.0.20 early setFrameworkHandlesBack(true) ~120ms after
    // the first frame ALL failed on the OPPO/ColorOS device —
    // after cold start only the reader previews, and entering
    // + leaving the reader once latches preview on app-wide.
    // Registration timing alone is therefore not the axis:
    // the callback is registered (early, and again on every
    // Navigator history change) yet the system gesture side
    // does not deliver progress until the reader has run.
    // What the reader does that detail/drawer pushes do not
    // is a burst of native window transactions while the
    // callback is registered: status-bar hide (insets),
    // FLAG_KEEP_SCREEN_ON, screenBrightness attrs relayout,
    // and the reverse on dispose. Note the latch survives
    // leaving the reader to the root page, where the
    // framework unregisters the callback, and re-registering
    // on the next push — so whatever the system side caches
    // is primed by transactions-while-registered and is not
    // reset by an unregister/register cycle.
    //
    // 1.0.21 therefore does two invisible things and leaves
    // registration strictly dynamic by route depth (the
    // 1.0.20 early registration is removed: it took over the
    // root page's system back-to-home preview, which the
    // user does not accept):
    //  1. Priming, once, on first window focus while still
    //     at the root (frameworkHandlesBack not true):
    //     register -> attrs relayout + insets request ->
    //     unregister, all synchronous in one decor post.
    //     The root page ends unregistered, so its back
    //     gesture is the system's own back-to-home preview.
    //  2. Refresh on every framework-handles-back=true
    //     notification (WidgetsApp sends one per Navigator
    //     history change, no dedupe; false at the root
    //     unregisters as stock): posted to the decor view,
    //     cycle the engine's own public unregister/register
    //     pair (forcing the window's
    //     OnBackInvokedCallbackInfo back through
    //     WindowManager), re-apply unchanged window
    //     attributes (relayout, no visual change) and
    //     re-request insets — while the secondary page is
    //     already top, before any swipe can start.
    // Same callback object, same PRIORITY_DEFAULT, framework
    // gesture handling untouched. If device logs show this
    // is more than needed, narrow refresh to false->true
    // transitions and/or drop priming; if it still fails,
    // the MoliBack timeline (debug builds) plus the Dart
    // delivery log in main.dart distinguish "system never
    // delivered start" from "framework did not claim".
    // Evidence: moli-reader-audit-ai/predictive-back-1021.md
    private var backRefreshPending = false
    private var backPrimingScheduled = false
    private var lastFrameworkHandlesBack: Boolean? = null
    private val backLogStartElapsed = SystemClock.elapsedRealtime()

    private val isDebuggable: Boolean
        get() = (applicationInfo.flags and
            ApplicationInfo.FLAG_DEBUGGABLE) != 0

    private fun logBack(event: String) {
        if (!isDebuggable) return
        try {
            val decor = window.decorView
            val attrs = window.attributes
            Log.i(
                "MoliBack",
                "t=${System.currentTimeMillis()} " +
                    "elapsed=${SystemClock.elapsedRealtime() - backLogStartElapsed}ms " +
                    "$event registered=${getBackCallbackState()} " +
                    "sdk=${Build.VERSION.SDK_INT} " +
                    "focus=${hasWindowFocus()} " +
                    "decorAttached=${decor.isAttachedToWindow} " +
                    "decor=${decor.width}x${decor.height} " +
                    "attrs=${attrs.width}x${attrs.height} " +
                    "flags=0x${attrs.flags.toString(16)}"
            )
        } catch (error: Exception) {
            Log.w("MoliBack", "logBack failed for $event", error)
        }
    }

    override fun setFrameworkHandlesBack(frameworkHandlesBack: Boolean) {
        val wasHandling = lastFrameworkHandlesBack
        lastFrameworkHandlesBack = frameworkHandlesBack
        logBack("setFrameworkHandlesBack($frameworkHandlesBack) pre")
        super.setFrameworkHandlesBack(frameworkHandlesBack)
        logBack("setFrameworkHandlesBack($frameworkHandlesBack) post")
        // batch237: refresh only on the false->true edge.
        // WidgetsApp re-sends true on EVERY Navigator history
        // change, and each refresh unregister/register cycle
        // resets the system gesture side; a cycle landing
        // around a swipe restart made the delivered progress
        // restart near zero, so the preview stayed tiny until
        // the app was restarted (occasional, all pages). The
        // latch only needs priming when handling first turns
        // on; later pushes keep the live callback untouched.
        if (frameworkHandlesBack && wasHandling != true) {
            scheduleBackCallbackRefresh()
        }
    }

    /**
     * One-shot latch priming at the root page: register,
     * run the reader-class window transactions, unregister.
     * Guarded so it can never unregister a callback the
     * framework wants live (user already pushed a page
     * before first focus / before the post runs).
     */
    private fun scheduleBackCallbackPriming() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return
        if (backPrimingScheduled) return
        backPrimingScheduled = true
        window.decorView.post {
            if (isFinishing || isDestroyed) {
                logBack("priming skipped: finishing/destroyed")
                return@post
            }
            if (lastFrameworkHandlesBack == true || getBackCallbackState()) {
                logBack("priming skipped: framework already handles back")
                return@post
            }
            logBack("priming start")
            registerOnBackInvokedCallback()
            window.attributes = window.attributes
            window.decorView.requestApplyInsets()
            unregisterOnBackInvokedCallback()
            logBack("priming done (root unregistered, system preview)")
        }
    }

    private fun scheduleBackCallbackRefresh() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return
        if (backRefreshPending) return
        backRefreshPending = true
        // Post, not inline: runs after the current frame's
        // traversal (and after attach, if the decor view is
        // not attached yet), never inside a gesture callback.
        window.decorView.post {
            backRefreshPending = false
            if (isFinishing || isDestroyed) {
                logBack("refresh skipped: finishing/destroyed")
                return@post
            }
            if (!getBackCallbackState()) {
                logBack("refresh skipped: not registered")
                return@post
            }
            logBack("refresh start")
            // Engine register/unregister are public and keep
            // hasRegisteredBackCallback consistent; unregister
            // first because register alone has no dedupe guard
            // (bytecode-verified, flutter.jar 3.50.4).
            unregisterOnBackInvokedCallback()
            registerOnBackInvokedCallback()
            window.attributes = window.attributes
            window.decorView.requestApplyInsets()
            logBack("refresh done")
        }
    }

    override fun onResume() {
        super.onResume()
        logBack("onResume")
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        logBack("onWindowFocusChanged($hasFocus)")
        if (hasFocus) scheduleBackCallbackPriming()
    }

    override fun onCreate(savedInstanceState: android.os.Bundle?) {
        super.onCreate(savedInstanceState)
        // Edge-to-edge at the window level from the first frame
        // (1.0.19 cold-start predictive back): Dart's
        // setEnabledSystemUIMode(edgeToEdge) before runApp races
        // window creation on ColorOS, and re-applying the same
        // mode is deduped platform-side; declaring decor-fits
        // false natively makes the gesture area correct before
        // any Dart call. API 30+; older versions keep the Dart
        // path only.
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            window.setDecorFitsSystemWindows(false)
        }
        logBack(
            "onCreate savedInstanceState=${savedInstanceState != null} " +
                "device=${Build.MANUFACTURER}/${Build.MODEL} " +
                "release=${Build.VERSION.RELEASE}"
        )
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        flutterEngine.platformViewsController.registry.registerViewFactory(
            "moli/video_view",
            VideoPlayerViewFactory(flutterEngine.dartExecutor.binaryMessenger)
        )
        // 视频原生视图预创建（batch258）：详情页先备好
        // MediaPlayer，首次进播放页不付构造开销。
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "com.moli.reader/video_prewarm"
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "prewarm" -> {
                    VideoPlayerView.prewarm(this)
                    result.success(null)
                }
                "releaseRetained" -> {
                    VideoPlayerView.releaseRetainedSession()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
        // Default folder for third-party (VIEW / SEND) imports.
        // getImportDir reports the saved tree grant; pickImportDir
        // always opens the folder picker so Settings can change it.
        // Permissions are only requested at point of use (TTS
        // prepare, gallery save), never at startup.
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "com.moli.reader/import_dir"
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "getImportDir" -> io.execute {
                    val info = importDirInfo()
                    runOnUiThread { result.success(info) }
                }
                "pickImportDir" -> pickImportDir(result)
                else -> result.notImplemented()
            }
        }
        // System HTTP proxy (generic capability, used by extension
        // requests and extension import downloads): the WebView picks
        // up Android's proxy by itself, but Dart's HttpClient does
        // not, so those requests would bypass a Wi-Fi / VPN system
        // proxy and go direct. Dart side: system_proxy.dart.
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "com.moli.reader/system_proxy"
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "getProxy" -> result.success(systemProxyInfo())
                else -> result.notImplemented()
            }
        }
        // Extension HTTP via native OkHttp: Dart HttpClient's TLS
        // fingerprint is blocked by some sites' WAF (ixdzs.tw 403
        // on device even via proxy with an okhttp UA). Dart side:
        // extension_http.dart.
        ExtensionHttpChannel.register(flutterEngine.dartExecutor.binaryMessenger)
        // Audio container bridge: foreground MediaPlayer service.
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "com.moli.reader/audio"
        ).setMethodCallHandler { call, result ->
            try {
                fun send(action: String, fill: Intent.() -> Unit = {}) {
                    if (Build.VERSION.SDK_INT >= 33 &&
                        checkSelfPermission(android.Manifest.permission.POST_NOTIFICATIONS) !=
                        PackageManager.PERMISSION_GRANTED
                    ) {
                        requestPermissions(
                            arrayOf(android.Manifest.permission.POST_NOTIFICATIONS),
                            41379
                        )
                    }
                    val intent = Intent(this, AudioPlaybackService::class.java)
                        .setAction(action)
                    intent.fill()
                    AudioPlaybackService.send(this, intent)
                }
                when (call.method) {
                    "play" -> {
                        send(AudioPlaybackService.ACTION_PLAY) {
                            putExtra(AudioPlaybackService.EXTRA_URL,
                                call.argument<String>("url"))
                            putExtra(AudioPlaybackService.EXTRA_FILE,
                                call.argument<String>("file"))
                            val headers = call.argument<Map<String, String>>("headers")
                                ?: emptyMap()
                            putExtra(AudioPlaybackService.EXTRA_HEADERS,
                                HashMap(headers))
                            putExtra(AudioPlaybackService.EXTRA_TITLE,
                                call.argument<String>("title") ?: "")
                            putExtra(AudioPlaybackService.EXTRA_BOOK,
                                call.argument<String>("bookTitle") ?: "")
                            putExtra(AudioPlaybackService.EXTRA_POSITION,
                                (call.argument<Number>("positionMs") ?: 0).toInt())
                            putExtra(AudioPlaybackService.EXTRA_SPEED,
                                (call.argument<Number>("speed") ?: 1.0).toDouble())
                            putExtra(AudioPlaybackService.EXTRA_COVER,
                                call.argument<ByteArray>("coverBytes"))
                            // 视频后台交接 CENC 加密流：key 透传服务起解密代理。
                            putExtra(AudioPlaybackService.EXTRA_DECRYPT_SCHEME,
                                call.argument<String>("decryptScheme") ?: "")
                            putExtra(AudioPlaybackService.EXTRA_DECRYPT_KEY,
                                call.argument<String>("decryptKey") ?: "")
                            putExtra(AudioPlaybackService.EXTRA_DECRYPT_KID,
                                call.argument<String>("decryptKid") ?: "")
                        }
                        result.success(true)
                    }
                    "attachVideo" -> {
                        send(AudioPlaybackService.ACTION_ATTACH_EXTERNAL) {
                            putExtra(AudioPlaybackService.EXTRA_TITLE,
                                call.argument<String>("title") ?: "")
                            putExtra(AudioPlaybackService.EXTRA_BOOK,
                                call.argument<String>("bookTitle") ?: "")
                            putExtra(AudioPlaybackService.EXTRA_COVER,
                                call.argument<ByteArray>("coverBytes"))
                            putExtra(AudioPlaybackService.EXTRA_SPEED,
                                (call.argument<Number>("speed") ?: 1.0).toDouble())
                        }
                        result.success(true)
                    }
                    "detachVideo" -> {
                        // 服务没在外部模式时不为 detach 误启前台服务闪通知。
                        if (AudioPlaybackService.snapshot()["external"] == true) {
                            send(AudioPlaybackService.ACTION_DETACH_EXTERNAL)
                        }
                        result.success(true)
                    }
                    "updateCover" -> {
                        send(AudioPlaybackService.ACTION_UPDATE_COVER) {
                            putExtra(AudioPlaybackService.EXTRA_COVER,
                                call.argument<ByteArray>("coverBytes"))
                        }
                        result.success(true)
                    }
                    "pause" -> { send(AudioPlaybackService.ACTION_PAUSE); result.success(true) }
                    "resume" -> { send(AudioPlaybackService.ACTION_RESUME); result.success(true) }
                    "stop" -> { send(AudioPlaybackService.ACTION_STOP); result.success(true) }
                    "seek" -> {
                        send(AudioPlaybackService.ACTION_SEEK) {
                            putExtra(AudioPlaybackService.EXTRA_POSITION,
                                (call.argument<Number>("positionMs") ?: 0).toInt())
                        }
                        result.success(true)
                    }
                    "setSpeed" -> {
                        send(AudioPlaybackService.ACTION_SPEED) {
                            putExtra(AudioPlaybackService.EXTRA_SPEED,
                                (call.argument<Number>("speed") ?: 1.0).toDouble())
                        }
                        result.success(true)
                    }
                    "setVolume" -> {
                        send(AudioPlaybackService.ACTION_VOLUME) {
                            putExtra(AudioPlaybackService.EXTRA_VOLUME,
                                (call.argument<Number>("volume") ?: 1.0).toDouble())
                        }
                        result.success(true)
                    }
                    // 系统语音识别只能听麦克风、不能转播放文件；
                    // 仅核查可用性，字幕走扩展 getSubtitles/内置字幕。
                    "asrCapability" -> result.success(mapOf(
                        "available" to SpeechRecognizer.isRecognitionAvailable(this),
                        "onDevice" to (Build.VERSION.SDK_INT >= 31 &&
                            SpeechRecognizer.isOnDeviceRecognitionAvailable(this)),
                        "fileInput" to false
                    ))
                    "snapshot" -> result.success(AudioPlaybackService.snapshot())
                    "consumeChapterDelta" ->
                        result.success(AudioPlaybackService.consumeChapterDelta())
                    else -> result.notImplemented()
                }
            } catch (e: Exception) {
                result.error("audio", e.message, null)
            }
        }
        // System TTS bridge: playback and lock-screen controls live in a
        // foreground service, so audio keeps going with the screen off.
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "com.moli.reader/tts"
        ).setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "prepare" -> {
                        if (Build.VERSION.SDK_INT >= 33 &&
                            checkSelfPermission(android.Manifest.permission.POST_NOTIFICATIONS) !=
                            PackageManager.PERMISSION_GRANTED
                        ) {
                            requestPermissions(
                                arrayOf(android.Manifest.permission.POST_NOTIFICATIONS),
                                41378
                            )
                        }
                        TtsPlaybackService.send(
                            this,
                            Intent(this, TtsPlaybackService::class.java)
                                .setAction(TtsPlaybackService.ACTION_PREPARE)
                        )
                        result.success(true)
                    }
                    "play" -> {
                        val chunks = call.argument<List<String>>("chunks") ?: emptyList()
                        val intent = Intent(this, TtsPlaybackService::class.java)
                            .setAction(TtsPlaybackService.ACTION_PLAY)
                            .putStringArrayListExtra(
                                TtsPlaybackService.EXTRA_CHUNKS,
                                ArrayList(chunks)
                            )
                            .putExtra(
                                TtsPlaybackService.EXTRA_TITLE,
                                call.argument<String>("title") ?: ""
                            )
                            .putExtra(
                                TtsPlaybackService.EXTRA_BOOK,
                                call.argument<String>("bookTitle") ?: ""
                            )
                            .putExtra(
                                TtsPlaybackService.EXTRA_INDEX,
                                (call.argument<Number>("index") ?: 0).toInt()
                            )
                            .putExtra(
                                TtsPlaybackService.EXTRA_SPEED,
                                (call.argument<Number>("speed") ?: 1.0).toDouble()
                            )
                            .putExtra(
                                TtsPlaybackService.EXTRA_VOICE,
                                call.argument<String>("voice") ?: ""
                            )
                            .putExtra(
                                TtsPlaybackService.EXTRA_COVER,
                                call.argument<ByteArray>("coverBytes")
                            )
                            .putStringArrayListExtra(
                                TtsPlaybackService.EXTRA_VOICES,
                                ArrayList(call.argument<List<String>>("voices") ?: emptyList())
                            )
                        TtsPlaybackService.send(this, intent)
                        result.success(true)
                    }
                    "playFile" -> {
                        val intent = Intent(this, TtsPlaybackService::class.java)
                            .setAction(TtsPlaybackService.ACTION_PLAY_FILE)
                            .putExtra(TtsPlaybackService.EXTRA_FILE, call.argument<String>("filePath") ?: "")
                            .putExtra(TtsPlaybackService.EXTRA_CHUNKS, call.argument<String>("text") ?: "")
                            .putExtra(TtsPlaybackService.EXTRA_TITLE, call.argument<String>("title") ?: "")
                            .putExtra(TtsPlaybackService.EXTRA_BOOK, call.argument<String>("bookTitle") ?: "")
                            .putExtra(TtsPlaybackService.EXTRA_SPEED, (call.argument<Number>("speed") ?: 1.0).toDouble())
                            .putExtra(TtsPlaybackService.EXTRA_COVER, call.argument<ByteArray>("coverBytes"))
                        TtsPlaybackService.send(this, intent)
                        result.success(true)
                    }
                    "pause" -> {
                        TtsPlaybackService.send(
                            this,
                            Intent(this, TtsPlaybackService::class.java)
                                .setAction(TtsPlaybackService.ACTION_PAUSE)
                        )
                        result.success(true)
                    }
                    "resume" -> {
                        TtsPlaybackService.send(
                            this,
                            Intent(this, TtsPlaybackService::class.java)
                                .setAction(TtsPlaybackService.ACTION_RESUME)
                        )
                        result.success(true)
                    }
                    "stop" -> {
                        TtsPlaybackService.send(
                            this,
                            Intent(this, TtsPlaybackService::class.java)
                                .setAction(TtsPlaybackService.ACTION_STOP)
                        )
                        result.success(true)
                    }
                    "setSpeed" -> {
                        TtsPlaybackService.send(
                            this,
                            Intent(this, TtsPlaybackService::class.java)
                                .setAction(TtsPlaybackService.ACTION_SPEED)
                                .putExtra(
                                    TtsPlaybackService.EXTRA_SPEED,
                                    (call.argument<Number>("speed") ?: 1.0).toDouble()
                                )
                        )
                        result.success(true)
                    }
                    "setVoice" -> {
                        TtsPlaybackService.send(
                            this,
                            Intent(this, TtsPlaybackService::class.java)
                                .setAction(TtsPlaybackService.ACTION_VOICE)
                                .putExtra(
                                    TtsPlaybackService.EXTRA_VOICE,
                                    call.argument<String>("voice") ?: ""
                                )
                        )
                        result.success(true)
                    }
                    "jump" -> {
                        TtsPlaybackService.send(
                            this,
                            Intent(this, TtsPlaybackService::class.java)
                                .setAction(TtsPlaybackService.ACTION_JUMP)
                                .putExtra(
                                    TtsPlaybackService.EXTRA_INDEX,
                                    (call.argument<Number>("index") ?: 0).toInt()
                                )
                        )
                        result.success(true)
                    }
                    "status" -> result.success(TtsPlaybackService.snapshot())
                    else -> result.notImplemented()
                }
            } catch (error: Throwable) {
                result.error("tts_error", error.message ?: "TTS unavailable", null)
            }
        }
        if (pendingResult != null && pendingResultEngine !== flutterEngine) {
            pendingResult = null
            pendingResultEngine = null
        }
        // Files opened/shared from other apps (VIEW / SEND intents).
        // Delivered to Dart as pending candidates (validate only, no
        // copy, no grant). Pending entries persist on disk so a cold
        // start that still has to show the welcome flow cannot lose
        // them.
        incomingChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "com.moli.reader/incoming_files"
        ).also { channel ->
            channel.setMethodCallHandler { call, result ->
                when (call.method) {
                    "takePending" -> result.success(takePendingIncoming())
                    else -> result.notImplemented()
                }
            }
        }
        saveChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "com.moli.reader/incoming_save"
        )
        handleIncomingIntent(intent)
        // Offline dictionary: hand the selected word to the system
        // dictionary app via ACTION_DEFINE. Returns false when no app
        // handles it so Dart can degrade to copy / in-book search.
        // No network is involved.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.moli.reader/dictionary")
            .setMethodCallHandler { call, result ->
                if (call.method == "define") {
                    val text = call.argument<String>("text")?.trim().orEmpty()
                    if (text.isEmpty()) {
                        result.success(false)
                    } else {
                        try {
                            val intent = Intent(Intent.ACTION_DEFINE).apply {
                                putExtra(Intent.EXTRA_TEXT, text)
                            }
                            if (intent.resolveActivity(packageManager) != null) {
                                startActivity(intent)
                                result.success(true)
                            } else {
                                result.success(false)
                            }
                        } catch (error: Exception) {
                            Log.w(TAG, "dictionary ACTION_DEFINE failed", error)
                            result.success(false)
                        }
                    }
                } else {
                    result.notImplemented()
                }
            }
        // App version for 设置 · 关于茉莉 (batch173): real
        // versionName/versionCode of the installed package.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.moli.reader/app_info")
            .setMethodCallHandler { call, result ->
                if (call.method == "getVersion") {
                    try {
                        val info = packageManager.getPackageInfo(packageName, 0)
                        result.success(info.versionName)
                    } catch (error: Exception) {
                        result.success(null)
                    }
                } else {
                    result.notImplemented()
                }
            }
        // WebView cookie readback (batch247): extension opens the
        // official login page in the built-in browser; after login
        // Dart reads the raw Cookie header here and syncs it into
        // that extension's jar. Raw header, not name/value pairs:
        // login tokens often contain '=' padding that pair parsing
        // in webview_flutter truncates.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.moli.reader/webview_cookies")
            .setMethodCallHandler { call, result ->
                if (call.method == "getCookie") {
                    val url = call.argument<String>("url")?.trim().orEmpty()
                    try {
                        val manager = CookieManager.getInstance()
                        manager.flush()
                        result.success(if (url.isEmpty()) null else manager.getCookie(url))
                    } catch (error: Exception) {
                        result.success(null)
                    }
                } else {
                    result.notImplemented()
                }
            }
        // System share sheet for highlights/notes/bookmarks: PNG
        // images only since batch235 (was text/plain).
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.moli.reader/share")
            .setMethodCallHandler { call, result ->
                if (call.method == "saveImageToGallery") {
                    val bytes = call.argument<ByteArray>("bytes")
                    val name = call.argument<String>("name")
                ?.takeIf { it.isNotBlank() } ?: "茉莉-分享卡.png"
                    val mimeType = call.argument<String>("mimeType")
                        ?.takeIf { it.isNotBlank() } ?: "image/png"
                    if (bytes == null || bytes.isEmpty()) {
                        result.success("failed")
                    } else if (Build.VERSION.SDK_INT < 29 &&
                        checkSelfPermission(
                            android.Manifest.permission.WRITE_EXTERNAL_STORAGE
                        ) != PackageManager.PERMISSION_GRANTED
                    ) {
                        // Android <= 9: ask directly (1.0.22 user
                        // call — needed permissions are requested,
                        // never silently failed). Android 10+
                        // MediaStore needs no permission.
                        pendingGalleryResult = result
                        pendingGalleryBytes = bytes
                        pendingGalleryName = name
                        pendingGalleryMimeType = mimeType
                        requestPermissions(
                            arrayOf(
                                android.Manifest.permission.WRITE_EXTERNAL_STORAGE
                            ),
                            galleryPermissionRequest
                        )
                    } else {
                        result.success(savePngToGallery(bytes, name, mimeType))
                    }
                } else if (call.method == "shareImages") {
                    // batch235: bookmarks/highlights/notes share as
                    // PNG images only (no text/txt path). Pages are
                    // written to cacheDir/share_cards and handed out
                    // through FileProvider with a read grant.
                    val images = call.argument<List<ByteArray>>("images")
                        ?.filter { it.isNotEmpty() }.orEmpty()
                    try {
                        if (images.isEmpty()) {
                            result.success(false)
                        } else {
                            val dir = File(cacheDir, "share_cards")
                            dir.mkdirs()
                            // Drop stale pages from earlier shares so
                            // the cache cannot grow without bound.
                            dir.listFiles()?.forEach { it.delete() }
                            val stamp = System.currentTimeMillis()
                            val uris = images.mapIndexed { index, bytes ->
                                val name = if (images.size == 1) {
                                    "茉莉-分享卡-$stamp.png"
                                } else {
                                    "茉莉-分享卡-$stamp-${index + 1}.png"
                                }
                                val file = File(dir, name)
                                file.writeBytes(bytes)
                                FileProvider.getUriForFile(
                                    this, "$packageName.fileprovider", file
                                )
                            }
                            val intent = if (uris.size == 1) {
                                Intent(Intent.ACTION_SEND).apply {
                                    type = "image/png"
                                    putExtra(Intent.EXTRA_STREAM, uris[0])
                                }
                            } else {
                                Intent(Intent.ACTION_SEND_MULTIPLE).apply {
                                    type = "image/png"
                                    putParcelableArrayListExtra(
                                        Intent.EXTRA_STREAM, ArrayList(uris)
                                    )
                                }
                            }
                            intent.addFlags(
                                Intent.FLAG_GRANT_READ_URI_PERMISSION
                            )
                            startActivity(
                                Intent.createChooser(intent, "分享图片")
                            )
                            result.success(true)
                        }
                    } catch (error: Exception) {
                        Log.w(TAG, "share sheet failed", error)
                        result.success(false)
                    }
                } else {
                    result.notImplemented()
                }
            }
        // Reader: setVolumeKeyTurn({'enabled': bool}) /
        // setKeepScreenOn({'enabled': bool}) from Dart; volume
        // presses go back as invokeMethod("volumeKey", "next" |
        // "prev") — VOLUME_DOWN = next page, VOLUME_UP = previous.
        // Dart side: _readerChannel in reader_screen.dart.
        readerChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "com.moli.reader/reader"
        ).also { channel ->
            channel.setMethodCallHandler { call, result ->
                val enabled =
                    (call.arguments as? Map<*, *>)?.get("enabled") as? Boolean
                when (call.method) {
                    "setVolumeKeyTurn" -> {
                        volumeKeyEnabled = enabled ?: false
                        result.success(null)
                    }
                    "setKeepScreenOn" -> {
                        if (enabled == true) {
                            window.addFlags(
                                WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON
                            )
                        } else {
                            window.clearFlags(
                                WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON
                            )
                        }
                        result.success(null)
                    }
                    "setBrightness" -> {
                        val value = when (val args = call.arguments) {
                            is Number -> args.toDouble()
                            is Map<*, *> -> (args["value"] as? Number)?.toDouble()
                            else -> null
                        }
                        if (value == null) {
                            result.success(false)
                        } else {
                            val attrs = window.attributes
                            attrs.screenBrightness =
                                if (value < 0) {
                                    WindowManager.LayoutParams.BRIGHTNESS_OVERRIDE_NONE
                                } else {
                                    value.coerceIn(0.01, 1.0).toFloat()
                                }
                            window.attributes = attrs
                            result.success(true)
                        }
                    }
                    "batteryPercent" -> {
                        // Header/footer {电量图标} (1.0.10): 0..100,
                        // or null when unknown so Dart renders no
                        // battery segment instead of a fake level.
                        // BATTERY_PROPERTY_CAPACITY needs no
                        // permission; the sticky broadcast is the
                        // fallback for devices that report unknown.
                        val manager = getSystemService(
                            Context.BATTERY_SERVICE
                        ) as? BatteryManager
                        var level = manager?.getIntProperty(
                            BatteryManager.BATTERY_PROPERTY_CAPACITY
                        ) ?: -1
                        if (level !in 0..100) {
                            val intent = registerReceiver(
                                null,
                                IntentFilter(Intent.ACTION_BATTERY_CHANGED)
                            )
                            val raw = intent?.getIntExtra(
                                BatteryManager.EXTRA_LEVEL,
                                -1
                            ) ?: -1
                            val scale = intent?.getIntExtra(
                                BatteryManager.EXTRA_SCALE,
                                -1
                            ) ?: -1
                            level = if (raw >= 0 && scale > 0) {
                                raw * 100 / scale
                            } else {
                                -1
                            }
                        }
                        result.success(
                            if (level in 0..100) level else null
                        )
                    }
                    else -> result.notImplemented()
                }
            }
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "pickBooks" -> {
                        if (pendingResult != null) {
                            result.error("busy", "文件选择器正在打开", null)
                            return@setMethodCallHandler
                        }
                        pendingResult = result
                        pendingResultEngine = flutterEngine
                        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                            addCategory(Intent.CATEGORY_OPENABLE)
                            type = "*/*"
                            putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
                            addFlags(
                                Intent.FLAG_GRANT_READ_URI_PERMISSION or
                                    Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION
                            )
                        }
                        try {
                            startActivityForResult(intent, pickRequest)
                        } catch (error: Exception) {
                            Log.w(TAG, "pickBooks: picker launch failed", error)
                            pendingResult = null
                            pendingResultEngine = null
                            result.error("unavailable", error.message, null)
                        }
                    }
                    "checkUri" -> {
                        val uri = call.argument<String>("uri")?.let { Uri.parse(it) }
                        if (uri == null) {
                            result.success(null)
                        } else {
                            io.execute {
                                val info = checkUri(uri)
                                runOnUiThread { result.success(info) }
                            }
                        }
                    }
                    "sha256Uri" -> {
                        val uri = call.argument<String>("uri")?.let { Uri.parse(it) }
                        if (uri == null) {
                            result.success(null)
                        } else {
                            io.execute {
                                val digest = try {
                                    sha256Uri(uri)
                                } catch (error: Exception) {
                                    Log.w(TAG, "sha256Uri failed", error)
                                    null
                                }
                                runOnUiThread { result.success(digest) }
                            }
                        }
                    }
                    "sha256UriWithSize" -> {
                        val uri = call.argument<String>("uri")?.let { Uri.parse(it) }
                        if (uri == null) {
                            result.success(
                                mapOf<String, Any?>(
                                    "digest" to null,
                                    "size" to 0L,
                                    "error" to "unreadable"
                                )
                            )
                        } else {
                            io.execute {
                                val info = sha256UriWithSize(uri)
                                runOnUiThread { result.success(info) }
                            }
                        }
                    }
                    "openFd" -> {
                        val uri = call.argument<String>("uri")?.let { Uri.parse(it) }
                        if (uri == null) {
                            result.success(null)
                        } else {
                            io.execute {
                                val info = try {
                                    openFd(uri)
                                } catch (error: Exception) {
                                    Log.w(TAG, "openFd failed", error)
                                    null
                                }
                                runOnUiThread { result.success(info) }
                            }
                        }
                    }
                    "closeFd" -> {
                        val fd = call.argument<Number>("fd")?.toInt()
                        if (fd != null && fd >= 0) {
                            try {
                                synchronized(openFds) { openFds.remove(fd) }
                                    ?.close()
                            } catch (error: Exception) {
                                // Already closed; nothing to do.
                                Log.w(TAG, "closeFd failed", error)
                            }
                        }
                        result.success(null)
                    }
                    "releasePersistable" -> {
                        val uri = call.argument<String>("uri")?.let { Uri.parse(it) }
                        if (uri != null) {
                            try {
                                contentResolver.releasePersistableUriPermission(
                                    uri,
                                    Intent.FLAG_GRANT_READ_URI_PERMISSION
                                )
                            } catch (error: Exception) {
                                // Never held / already released.
                                Log.w(TAG, "releasePersistable failed", error)
                            }
                        }
                        result.success(null)
                    }
                    "copyUriToTemp" -> {
                        val uri = call.argument<String>("uri")?.let { Uri.parse(it) }
                        val name = call.argument<String>("name") ?: "book.txt"
                        if (uri == null) {
                            result.success(null)
                        } else {
                            io.execute {
                                var destination: File? = null
                                val path = try {
                                    val target = File(
                                        incomingDir(),
                                        "${UUID.randomUUID()}_${safeName(name)}"
                                    )
                                    destination = target
                                    val total = copyUriToFile(
                                        uri,
                                        target,
                                        maxFileBytes
                                    )
                                    if (total == 0L) {
                                        target.delete()
                                        null
                                    } else {
                                        target.absolutePath
                                    }
                                } catch (error: Exception) {
                                    Log.w(TAG, "copyUriToTemp failed", error)
                                    destination?.delete()
                                    null
                                }
                                runOnUiThread { result.success(path) }
                            }
                        }
                    }
                    // 1.1.0 import consent: Dart has just asked the user
                    // "reference the original file (no copy)". Only
                    // after that explicit choice does a persistable
                    // URI grant get taken for a pending candidate.
                    "takePersistable" -> {
                        val uri = call.argument<String>("uri")?.let { Uri.parse(it) }
                        if (uri == null) {
                            result.success(false)
                        } else {
                            io.execute {
                                val granted = takePersistable(uri)
                                runOnUiThread { result.success(granted) }
                            }
                        }
                    }
                    // Backup export save picker. file_selector's
                    // Android implementation has no getSaveLocation,
                    // so Dart asks us to run ACTION_CREATE_DOCUMENT
                    // and later stream the finished ZIP into the
                    // chosen document. Answers the content URI
                    // string, or null when the user cancels.
                    "createDocument" -> {
                        if (pendingCreateDocumentResult != null) {
                            result.error("busy", "保存位置选择器正在打开", null)
                            return@setMethodCallHandler
                        }
                        val suggestedName =
                            call.argument<String>("suggestedName")
                                ?.takeIf { it.isNotBlank() } ?: "茉莉-完整备份.zip"
                        val mimeType =
                            call.argument<String>("mimeType")
                                ?.takeIf { it.isNotBlank() }
                                ?: "application/octet-stream"
                        val intent = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                            addCategory(Intent.CATEGORY_OPENABLE)
                            type = mimeType
                            putExtra(Intent.EXTRA_TITLE, suggestedName)
                            addFlags(
                                Intent.FLAG_GRANT_READ_URI_PERMISSION or
                                    Intent.FLAG_GRANT_WRITE_URI_PERMISSION or
                                    Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION
                            )
                        }
                        pendingCreateDocumentResult = result
                        pendingCreateDocumentName = suggestedName
                        try {
                            startActivityForResult(intent, createDocumentRequest)
                        } catch (error: Exception) {
                            Log.w(TAG, "createDocument: picker launch failed", error)
                            pendingCreateDocumentResult = null
                            pendingCreateDocumentName = null
                            result.error(
                                "create_document_unavailable",
                                error.message ?: error.javaClass.simpleName,
                                null
                            )
                        }
                    }
                    "copyFileToUri" -> {
                        val sourcePath = call.argument<String>("sourcePath")
                        val uri = call.argument<String>("uri")?.let { Uri.parse(it) }
                        if (sourcePath.isNullOrBlank() || uri == null) {
                            result.error(
                                "copy_failed",
                                "缺少源文件或保存位置",
                                null
                            )
                        } else {
                            io.execute {
                                try {
                                    copyFileToUri(File(sourcePath), uri)
                                    runOnUiThread { result.success(true) }
                                } catch (error: Exception) {
                                    Log.w(TAG, "copyFileToUri failed", error)
                                    runOnUiThread {
                                        result.error(
                                            "copy_failed",
                                            error.message
                                                ?: error.javaClass.simpleName,
                                            null
                                        )
                                    }
                                }
                            }
                        }
                    }
                    // Removes the empty/partial document created at
                    // pick time when the export then fails.
                    "deleteDocument" -> {
                        val uri = call.argument<String>("uri")?.let { Uri.parse(it) }
                        if (uri == null) {
                            result.success(false)
                        } else {
                            io.execute {
                                val deleted = try {
                                    DocumentsContract.deleteDocument(
                                        contentResolver,
                                        uri
                                    )
                                } catch (error: Exception) {
                                    Log.w(TAG, "deleteDocument failed", error)
                                    false
                                }
                                runOnUiThread { result.success(deleted) }
                            }
                        }
                    }
                    else -> result.notImplemented()
                }
            }
    }

    /**
     * System HTTP proxy as Android itself sees it, in priority order:
     * 1. LinkProperties.httpProxy of the active network — this is where a
     *    Wi-Fi proxy and a VPN's VpnService.Builder.setHttpProxy (Clash/
     *    Mihomo "system proxy" mode) actually land. http.proxyHost is
     *    usually empty for both, which is why the old read missed them.
     * 2. ProxySelector, scanning every entry and taking only HTTP type:
     *    the first entry is often DIRECT, and a SOCKS entry must not be
     *    handed to Dart as if it were an HTTP proxy.
     * 3. JVM http(s).proxyHost properties (legacy fallback).
     * A TUN-only VPN exposes none of these; that is expected — its
     * traffic is captured at the IP layer and Dart sockets already go
     * through it (Fake-IP DNS answers are preferred on the Dart side).
     */
    private fun systemProxyInfo(): Map<String, Any?> {
        fun prop(key: String): String =
            try { System.getProperty(key)?.trim().orEmpty() } catch (_: Exception) { "" }

        // 1. Active-network LinkProperties (Wi-Fi proxy / VPN httpProxy).
        try {
            val cm = getSystemService(Context.CONNECTIVITY_SERVICE)
                as? android.net.ConnectivityManager
            val network = cm?.activeNetwork
            val proxyInfo = network?.let { cm.getLinkProperties(it)?.httpProxy }
            if (proxyInfo != null) {
                val host = proxyInfo.host?.trim().orEmpty()
                if (host.isNotEmpty() && proxyInfo.port > 0) {
                    return mapOf(
                        "host" to host,
                        "port" to proxyInfo.port,
                        "nonProxyHosts" to proxyInfo.exclusionList.joinToString("|"),
                        "source" to "系统网络代理",
                        "type" to "http"
                    )
                }
                if (proxyInfo.pacFileUrl != null) {
                    return mapOf(
                        "host" to null,
                        "port" to 0,
                        "nonProxyHosts" to "",
                        "source" to "系统网络代理",
                        "type" to "pac"
                    )
                }
            }
        } catch (_: Exception) {
            // ConnectivityManager unavailable: fall through.
        }

        // 2. ProxySelector: first HTTP entry, skipping DIRECT/SOCKS.
        try {
            val proxies = java.net.ProxySelector.getDefault()
                ?.select(java.net.URI("https://example.com"))
                .orEmpty()
            for (proxy in proxies) {
                if (proxy.type() != java.net.Proxy.Type.HTTP) continue
                val address = proxy.address() as? java.net.InetSocketAddress
                    ?: continue
                val host = address.hostString?.trim().orEmpty()
                if (host.isNotEmpty() && address.port > 0) {
                    return mapOf(
                        "host" to host,
                        "port" to address.port,
                        "nonProxyHosts" to prop("http.nonProxyHosts"),
                        "source" to "ProxySelector",
                        "type" to "http"
                    )
                }
            }
        } catch (_: Exception) {
            // ProxySelector unavailable: JVM properties remain.
        }

        // 3. JVM properties.
        val propHost = prop("http.proxyHost").ifBlank { prop("https.proxyHost") }
        if (propHost.isNotBlank()) {
            val propPort = prop("http.proxyPort")
                .ifBlank { prop("https.proxyPort") }
                .toIntOrNull() ?: 8080
            return mapOf(
                "host" to propHost,
                "port" to propPort,
                "nonProxyHosts" to prop("http.nonProxyHosts"),
                "source" to "系统属性",
                "type" to "http"
            )
        }
        return mapOf(
            "host" to null,
            "port" to 0,
            "nonProxyHosts" to "",
            "source" to "",
            "type" to "none"
        )
    }

    /**
 * Saves a PNG into Pictures/茉莉 via MediaStore (1.0.22).
     * Android 10+ needs no permission; older versions reach here
     * only with WRITE_EXTERNAL_STORAGE granted. Returns "saved",
     * "permissionDenied" or "failed" for the Dart toast.
     */
    private fun savePngToGallery(
        bytes: ByteArray,
        name: String,
        mimeType: String = "image/png"
    ): String {
        return try {
            val resolver = contentResolver
            if (Build.VERSION.SDK_INT >= 29) {
                val values = ContentValues().apply {
                    put(MediaStore.Images.Media.DISPLAY_NAME, name)
                    put(MediaStore.Images.Media.MIME_TYPE, mimeType)
                    put(
                        MediaStore.Images.Media.RELATIVE_PATH,
        Environment.DIRECTORY_PICTURES + "/茉莉"
                    )
                    put(MediaStore.Images.Media.IS_PENDING, 1)
                }
                val uri = resolver.insert(
                    MediaStore.Images.Media.EXTERNAL_CONTENT_URI, values
                ) ?: return "failed"
                try {
                    resolver.openOutputStream(uri)?.use { it.write(bytes) }
                        ?: return "failed"
                } catch (error: Exception) {
                    resolver.delete(uri, null, null)
                    throw error
                }
                values.clear()
                values.put(MediaStore.Images.Media.IS_PENDING, 0)
                resolver.update(uri, values, null, null)
                "saved"
            } else {
                val dir = File(
                    Environment.getExternalStoragePublicDirectory(
                        Environment.DIRECTORY_PICTURES
                    ),
                "茉莉"
                )
                if (!dir.exists() && !dir.mkdirs()) return "failed"
                var file = File(dir, name)
                var suffix = 1
                while (file.exists()) {
                    val dot = name.lastIndexOf('.')
                    val stem = if (dot > 0) name.substring(0, dot) else name
                    val ext = if (dot > 0) name.substring(dot) else ""
                    file = File(dir, "$stem-$suffix$ext")
                    suffix++
                }
                FileOutputStream(file).use { it.write(bytes) }
                val values = ContentValues().apply {
                    put(MediaStore.Images.Media.DISPLAY_NAME, file.name)
                    put(MediaStore.Images.Media.MIME_TYPE, mimeType)
                    put(MediaStore.Images.Media.DATA, file.absolutePath)
                }
                resolver.insert(
                    MediaStore.Images.Media.EXTERNAL_CONTENT_URI, values
                )
                "saved"
            }
        } catch (error: SecurityException) {
            Log.w(TAG, "gallery save denied", error)
            "permissionDenied"
        } catch (error: Exception) {
            Log.w(TAG, "gallery save failed", error)
            "failed"
        }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != galleryPermissionRequest) return
        val result = pendingGalleryResult
        val bytes = pendingGalleryBytes
        val name = pendingGalleryName
        val mimeType = pendingGalleryMimeType
        pendingGalleryResult = null
        pendingGalleryBytes = null
        if (result == null) return
        val granted = grantResults.isNotEmpty() &&
            grantResults[0] == PackageManager.PERMISSION_GRANTED
        if (granted && bytes != null) {
            result.success(savePngToGallery(bytes, name, mimeType))
        } else {
            result.success("permissionDenied")
        }
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        when (requestCode) {
            pickRequest -> onPickResult(resultCode, data)
            importDirRequest -> onImportDirResult(resultCode, data)
            createDocumentRequest -> onCreateDocumentResult(resultCode, data)
            else -> super.onActivityResult(requestCode, resultCode, data)
        }
    }

    private fun onPickResult(resultCode: Int, data: Intent?) {
        val result = pendingResult
        pendingResult = null
        pendingResultEngine = null
        if (resultCode != Activity.RESULT_OK || data == null) {
            result?.success(emptyList<Map<String, Any>>())
            return
        }
        val uris = ArrayList<Uri>()
        val clip = data.clipData
        if (clip != null) {
            for (index in 0 until clip.itemCount) {
                clip.getItemAt(index).uri?.let { uris.add(it) }
            }
        } else {
            data.data?.let { uris.add(it) }
        }
        if (uris.isEmpty()) {
            result?.success(emptyList<Map<String, Any>>())
            return
        }
        if (uris.size > maxPickCount) {
            if (result != null) {
                result.error(
                    "too_many",
                    "一次最多导入 $maxPickCount 个文件，请分批选择",
                    null
                )
            } else {
                toast("一次最多导入 $maxPickCount 个文件，请分批选择")
            }
            return
        }
        if (result == null) {
            // Orphan result: the process (and with it the Dart
            // future) died while the picker was open, so nobody is
            // awaiting this pick any more. The user still chose
            // these files — route them through the pending-incoming
            // channel instead of silently dropping them (1.0.11).
            prepareImportCandidates(
                uris,
                onError = { message -> toast(message) },
                onDone = { picked, failures ->
                    deliverIncoming(picked)
                    failures.firstOrNull()?.let {
                        toast(it["error"] as? String ?: "所选文件无法导入")
                    }
                }
            )
            return
        }
        val reply = result
        prepareImportCandidates(
            uris,
            onError = { message ->
                runOnUiThread { reply.error("copy_failed", message, null) }
            },
            onDone = { picked, failures ->
                // No native failure toast: Dart merges each error
                // entry into the import outcomes and announces the
                // summary once (1.0.9 integration wiring).
                val entries =
                    ArrayList<Map<String, Any>>(picked.size + failures.size)
                entries.addAll(picked)
                entries.addAll(failures)
                runOnUiThread { reply.success(entries) }
            }
        )
    }

    private fun isSupportedBookFileName(lower: String): Boolean =
        lower.endsWith(".txt") || lower.endsWith(".epub") ||
            lower.endsWith(".md") || lower.endsWith(".markdown") ||
            lower.endsWith(".mdown") || lower.endsWith(".mkd") ||
            lower.endsWith(".mobi") || lower.endsWith(".azw") ||
            lower.endsWith(".azw3")

    // 本地媒体：音频/视频进播放器、漫画（cbz/zip/图片）进漫画
    // 容器，与 Dart kLocalMediaTypeByExtension 同口径。
    private val localMediaExtensions = listOf(
        ".mp3", ".m4a", ".m4b", ".aac", ".ogg", ".opus", ".flac",
        ".wav", ".amr",
        ".mp4", ".m4v", ".webm", ".mkv", ".mov", ".ts", ".3gp",
        ".cbz", ".zip", ".jpg", ".jpeg", ".png", ".webp", ".gif",
        ".bmp", ".avif"
    )

    private fun isLocalMediaFileName(lower: String): Boolean =
        localMediaExtensions.any { lower.endsWith(it) }

    private fun isSupportedLocalFileName(lower: String): Boolean =
        isSupportedBookFileName(lower) || isLocalMediaFileName(lower)

    // 音频/视频可引用原文件播放（长期授权）；漫画图片解出落
    // 应用内，不需要长期授权。
    private fun isReferenceableLocalFile(lower: String): Boolean =
        lower.endsWith(".epub") ||
            listOf(
                ".mp3", ".m4a", ".m4b", ".aac", ".ogg", ".opus",
                ".flac", ".wav", ".amr",
                ".mp4", ".m4v", ".webm", ".mkv", ".mov", ".ts", ".3gp"
            ).any { lower.endsWith(it) }

    // .txt stays a book (ambiguous); only .js/.mjs/.javascript route
    // to the extension import confirmation, never auto-installed.
    private fun isExtensionFileName(lower: String): Boolean =
        lower.endsWith(".js") || lower.endsWith(".mjs") ||
            lower.endsWith(".javascript")

    /**
     * Some share targets hand out a display name without a suffix while
     * the intent MIME (or the provider's own type) still says what the
     * book is. Keep the previous 1.0.x behaviour: append the matching
     * suffix instead of rejecting the file as an unknown format.
     */
    private fun fileNameWithMimeFallback(displayName: String, mimeType: String?): String {
        if (isSupportedLocalFileName(displayName.lowercase()) ||
            isExtensionFileName(displayName.lowercase())) return displayName
        val mime = mimeType?.lowercase().orEmpty()
        val suffix = when {
            mime.contains("epub") -> ".epub"
            mime.contains("mobi8") || mime.contains("azw3") -> ".azw3"
            mime.contains("mobipocket") ||
                mime.contains("x-mobi") ||
                mime.contains("amazon.ebook") -> ".mobi"
            mime.contains("javascript") -> ".js"
            mime.contains("markdown") -> ".md"
            mime == "audio/mpeg" -> ".mp3"
            mime == "audio/mp4" || mime == "audio/x-m4a" -> ".m4a"
            mime == "audio/aac" -> ".aac"
            mime == "audio/ogg" -> ".ogg"
            mime == "audio/opus" -> ".opus"
            mime == "audio/flac" || mime == "audio/x-flac" -> ".flac"
            mime == "audio/wav" || mime == "audio/x-wav" -> ".wav"
            mime == "video/mp4" -> ".mp4"
            mime == "video/webm" -> ".webm"
            mime == "video/x-matroska" -> ".mkv"
            mime == "video/quicktime" -> ".mov"
            mime == "video/mp2t" -> ".ts"
            mime == "video/3gpp" -> ".3gp"
            mime == "application/vnd.comicbook+zip" -> ".cbz"
            mime == "application/zip" -> ".zip"
            mime == "image/jpeg" -> ".jpg"
            mime == "image/png" -> ".png"
            mime == "image/webp" -> ".webp"
            mime == "image/gif" -> ".gif"
            mime == "image/bmp" -> ".bmp"
            mime == "image/avif" -> ".avif"
            mime.startsWith("text/") -> ".txt"
            else -> return displayName
        }
        return displayName + suffix
    }

    /**
     * 1.1.0 import consent: validate only — no copy and no persistable
     * grant is taken here. Each importable document comes back as a
     * pending candidate (path empty, uri set, pending=true;
     * referenceable=true only for EPUB). Dart asks the user whether to
     * reference the original file or make an app-private copy, and only
     * the chosen action runs. A candidate already covered by a
     * persisted grant comes back with persistable=true so a repeated
     * import does not ask again.
     */
    private fun prepareImportCandidates(
        uris: List<Uri>,
        fallbackMime: String? = null,
        onError: (String) -> Unit,
        onDone: (List<Map<String, Any>>, List<Map<String, Any>>) -> Unit
    ) {
        io.execute {
            val picked = ArrayList<Map<String, Any>>()
            val failures = ArrayList<Map<String, Any>>()
            fun fail(name: String, code: String, message: String) {
                failures.add(
                    mapOf(
                        "path" to "",
                        "uri" to "",
                        "persistable" to false,
                        "name" to name,
                        "size" to 0L,
                        "error" to message,
                        "errorCode" to code
                    )
                )
            }
            var batchBytes = 0L
            for (uri in uris) {
                val displayName = fileNameWithMimeFallback(
                    queryDisplayName(uri),
                    contentResolver.getType(uri) ?: fallbackMime
                )
                val lower = displayName.lowercase()
                val isExtension = isExtensionFileName(lower)
                if (!isExtension && !isSupportedLocalFileName(lower)) {
                    fail(
                        displayName,
                        "unsupported",
                        "「$displayName」不是支持的书籍、音频、视频、漫画或 JS 扩展格式，已跳过"
                    )
                    continue
                }
                try {
                    val declaredSize = querySize(uri)
                    val cap = if (isExtension) maxExtensionBytes else maxFileBytes
                    if (declaredSize != null && declaredSize > cap) {
                        fail(
                            displayName,
                            "too_large",
                            "「$displayName」太大了（超过 ${cap / (1024 * 1024)} MB），已跳过"
                        )
                        continue
                    }
                    if (declaredSize != null &&
                        batchBytes + declaredSize > maxBatchBytes
                    ) {
                        fail(
                            displayName,
                            "batch_too_large",
                            "这批文件总大小超过 ${maxBatchBytes / (1024 * 1024)} MB，「$displayName」已跳过，请分批导入"
                        )
                        continue
                    }
                    // The transient read grant (picker or share intent)
                    // is enough to probe readability now. A third-party
                    // provider that never granted read access surfaces
                    // here instead of after the consent dialog.
                    if (!canReadIncomingUri(uri)) {
                        fail(
                            displayName,
                            "unreadable",
                            "「$displayName」无法读取，来源应用可能未授予读取权限，已跳过"
                        )
                        continue
                    }
                    val size = declaredSize ?: 0L
                    batchBytes += size
                    val referenceable = isReferenceableLocalFile(lower)
                    picked.add(
                        mapOf(
                            // No local copy yet: this is only a
                            // candidate waiting for Dart's answer.
                            "path" to "",
                            "uri" to uri.toString(),
                            // Already-covered referenced file keeps its
                            // persisted grant so a repeated pick imports
                            // silently.
                            "persistable" to
                                (referenceable && hasPersistable(uri)),
                            "pending" to true,
                            // EPUB/音频/视频引用原文件；其余解析或
                            // 解图落应用内，不留长期授权。
                            "referenceable" to referenceable,
                            "kind" to if (isExtension) "extension" else "book",
                            "name" to displayName,
                            "size" to size
                        )
                    )
                } catch (error: Exception) {
                    // Per-file failure: log (no URI/path), record an
                    // error entry, keep going with the rest.
                    Log.w(TAG, "pick: one file failed (${lower.substringAfterLast('.', "?")})", error)
                    fail(
                        displayName,
                        "unreadable",
                        "「$displayName」读取失败，已跳过，请确认文件完整后重试"
                    )
                }
            }
            onDone(picked, failures)
        }
    }

    private fun incomingDir(): File {
        val incoming = File(filesDir, "import_incoming").apply { mkdirs() }
        // Remove orphaned temporary copies from interrupted earlier picks.
        val cutoff = System.currentTimeMillis() - 24 * 60 * 60 * 1000L
        incoming.listFiles()
            ?.filter { it.isFile && it.lastModified() < cutoff }
            ?.forEach { it.delete() }
        return incoming
    }

    private fun safeName(displayName: String): String =
        displayName.replace(Regex("[\\\\/:*?\"<>|\\u0000-\\u001F]"), "_")

    /**
     * Streams [uri] into [destination] with a hard byte cap. Returns the
     * byte count; throws on open failure or when the cap is exceeded
     * (the partial file is the caller's to delete).
     */
    private fun copyUriToFile(uri: Uri, destination: File, maxBytes: Long): Long {
        val input = contentResolver.openInputStream(uri)
            ?: throw IllegalStateException("无法打开所选文件")
        var total = 0L
        input.use { source ->
            FileOutputStream(destination).use { target ->
                val buffer = ByteArray(256 * 1024)
                while (true) {
                    val read = source.read(buffer)
                    if (read < 0) break
                    total += read
                    if (total > maxBytes) {
                        throw IllegalStateException(
                            "文件太大了（超过 ${maxBytes / (1024 * 1024)} MB），已停止导入"
                        )
                    }
                    target.write(buffer, 0, read)
                }
            }
        }
        return total
    }

    private fun queryDisplayName(uri: Uri): String {
        var name: String? = null
        try {
            contentResolver.query(
                uri,
                arrayOf(OpenableColumns.DISPLAY_NAME),
                null,
                null,
                null
            )?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val column = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    if (column >= 0) name = cursor.getString(column)
                }
            }
        } catch (error: Exception) {
            // Fall through to the path segment.
            Log.w(TAG, "queryDisplayName failed", error)
        }
        return name?.takeIf { it.isNotBlank() }
            ?: uri.lastPathSegment?.substringAfterLast('/')
            ?: "book_${System.currentTimeMillis()}"
    }

    /**
     * Declared document size, or null when the provider does not
     * report one. Some providers omit SIZE (or report 0) for large
     * files, so fall back to the file descriptor's stat size; a
     * remaining null/0 means "unknown", never "empty" — emptiness
     * is only proven by counting bytes while reading (1.0.7).
     */
    private fun querySize(uri: Uri): Long? {
        val declared = try {
            contentResolver.query(
                uri,
                arrayOf(OpenableColumns.SIZE),
                null,
                null,
                null
            )?.use { cursor ->
                if (!cursor.moveToFirst()) return@use null
                val column = cursor.getColumnIndex(OpenableColumns.SIZE)
                if (column < 0 || cursor.isNull(column)) null else cursor.getLong(column)
            }
        } catch (error: Exception) {
            Log.w(TAG, "querySize: SIZE column query failed", error)
            null
        }
        if (declared != null && declared > 0L) return declared
        return try {
            contentResolver.openFileDescriptor(uri, "r")?.use { pfd ->
                pfd.statSize.takeIf { it > 0L }
            }
        } catch (error: Exception) {
            Log.w(TAG, "querySize: stat fallback failed", error)
            null
        }
    }

    /**
     * Takes a persistable read permission for [uri]. Returns false when
     * the grant is not persistable (typical for VIEW/SEND shares, whose
     * senders rarely offer it) — those files are written into the
     * default import folder instead, and the saved document is
     * referenced through the tree grant.
     */
    private fun takePersistable(uri: Uri): Boolean {
        return try {
            contentResolver.takePersistableUriPermission(
                uri,
                Intent.FLAG_GRANT_READ_URI_PERMISSION
            )
            hasPersistable(uri)
        } catch (error: Exception) {
            Log.w(TAG, "takePersistable refused", error)
            false
        }
    }

    private fun hasPersistable(uri: Uri): Boolean {
        return try {
            contentResolver.persistedUriPermissions.any {
                it.uri == uri && it.isReadPermission
            }
        } catch (error: Exception) {
            Log.w(TAG, "hasPersistable query failed", error)
            false
        }
    }

    // ---- Default import folder (third-party VIEW / SEND) ----

    private fun savedImportDirUri(): Uri? {
        val saved = getSharedPreferences(importDirPrefs, Context.MODE_PRIVATE)
            .getString(importDirUriKey, null) ?: return null
        return try {
            Uri.parse(saved)
        } catch (error: Exception) {
            Log.w(TAG, "saved import folder URI unreadable", error)
            null
        }
    }

    /** Persisted read+write grant still held for this exact tree URI. */
    private fun hasImportDirGrant(uri: Uri): Boolean = try {
        contentResolver.persistedUriPermissions.any {
            it.uri == uri && it.isReadPermission && it.isWritePermission
        }
    } catch (error: Exception) {
        Log.w(TAG, "import folder grant query failed", error)
        false
    }

    private fun treeDocumentUri(treeUri: Uri): Uri =
        DocumentsContract.buildDocumentUriUsingTree(
            treeUri,
            DocumentsContract.getTreeDocumentId(treeUri)
        )

    /** DISPLAY_NAME of one document, or null when it cannot be read. */
    private fun queryDocumentDisplayName(uri: Uri): String? = try {
        contentResolver.query(
            uri,
            arrayOf(DocumentsContract.Document.COLUMN_DISPLAY_NAME),
            null,
            null,
            null
        )?.use { cursor ->
            if (!cursor.moveToFirst()) {
                null
            } else {
                val column = cursor.getColumnIndex(
                    DocumentsContract.Document.COLUMN_DISPLAY_NAME
                )
                if (column < 0) null else cursor.getString(column)
            }
        }?.takeIf { it.isNotBlank() }
    } catch (error: Exception) {
        Log.w(TAG, "document display name query failed", error)
        null
    }

    private fun importDirDisplayName(treeUri: Uri): String =
        queryDocumentDisplayName(treeDocumentUri(treeUri))
            ?: Uri.decode(treeUri.lastPathSegment.orEmpty())
                .substringAfterLast(':')
                .substringAfterLast('/')
                .ifBlank { "导入文件夹" }

    /**
     * {uri, name, valid} for Dart. valid means the persisted
     * read+write grant is still held AND the tree root still
     * answers a query (folder deleted / provider gone reads as
     * invalid, so the next third-party import asks again).
     * Binder work: call off the main thread.
     */
    private fun importDirInfo(): Map<String, Any> {
        val uri = savedImportDirUri()
            ?: return mapOf("uri" to "", "name" to "", "valid" to false)
        val queriedName = queryDocumentDisplayName(treeDocumentUri(uri))
        return mapOf(
            "uri" to uri.toString(),
            "name" to (queriedName ?: importDirDisplayName(uri)),
            "valid" to (hasImportDirGrant(uri) && queriedName != null)
        )
    }

    /** The saved tree URI when it can be written to right now. */
    private fun validImportDirUri(): Uri? {
        val uri = savedImportDirUri() ?: return null
        if (!hasImportDirGrant(uri)) return null
        // A revoked grant already failed above; a deleted folder
        // keeps its grant but stops answering, so probe the root.
        if (queryDocumentDisplayName(treeDocumentUri(uri)) == null) return null
        return uri
    }

    /**
     * Backup save picker result: cancel answers null, success
     * answers the created document's content URI. The document
     * already exists (empty) at this point; Dart streams the ZIP
     * into it via copyFileToUri, or deletes it if export fails.
     */
    private fun onCreateDocumentResult(resultCode: Int, data: Intent?) {
        val result = pendingCreateDocumentResult
        pendingCreateDocumentResult = null
        val suggestedName = pendingCreateDocumentName
        pendingCreateDocumentName = null
        if (resultCode != Activity.RESULT_OK) {
            result?.success(null)
            return
        }
        val uri = data?.data
        if (uri == null) {
            result?.error(
                "create_document_no_uri",
                "系统未返回保存位置",
                null
            )
            return
        }
        // Keep the grant across an Activity recreation during the
        // (possibly long) compression; not every provider offers a
        // persistable grant, and the transient one still covers
        // this session, so refusal is not fatal.
        try {
            contentResolver.takePersistableUriPermission(
                uri,
                Intent.FLAG_GRANT_READ_URI_PERMISSION or
                    Intent.FLAG_GRANT_WRITE_URI_PERMISSION
            )
        } catch (error: Exception) {
            Log.w(TAG, "createDocument persistable grant refused", error)
        }
        // Providers rewrite the suggested name's suffix to the
        // canonical extension of the MIME they were given:
        // text/javascript -> ".javascript" on ColorOS,
        // application/octet-stream -> ".bin" (batch212's
        // workaround, seen on device), image/jpeg -> ".jpg",
        // and some append instead of replacing ("name.js.bin").
        // Undo exactly that suffix rewrite for every export
        // (extensions, rules, backup/layout ZIPs, text, images)
        // so the file keeps its real extension. A name whose
        // stem the user typed themselves is left alone, as is a
        // duplicate suffix the provider added ("name (1).js").
        var finalUri = uri
        if (suggestedName != null) {
            val displayName = queryDocumentDisplayName(uri)
            if (displayName != null && displayName != suggestedName &&
                isSuffixRewrite(displayName, suggestedName)) {
                try {
                    DocumentsContract.renameDocument(
                        contentResolver, uri, suggestedName
                    )?.let { finalUri = it }
                } catch (error: Exception) {
                    Log.w(TAG, "createDocument rename back failed", error)
                }
            }
        }
        result?.success(finalUri.toString())
    }

    /**
     * True when [displayName] is [suggestedName] with only its
     * suffix rewritten by the provider: same stem, different
     * extension ("x.js" -> "x.bin" / "x.javascript"), the
     * extension stripped ("x.js" -> "x"), or a canonical
     * extension appended ("x.js" -> "x.js.bin").
     */
    private fun isSuffixRewrite(
        displayName: String,
        suggestedName: String
    ): Boolean {
        if (displayName.startsWith("$suggestedName.")) return true
        val dot = suggestedName.lastIndexOf('.')
        if (dot <= 0) return false
        val stem = suggestedName.substring(0, dot)
        if (displayName == stem) return true
        val displayDot = displayName.lastIndexOf('.')
        return displayDot > 0 &&
            displayName.substring(0, displayDot) == stem &&
            !displayName.substring(displayDot + 1)
                .equals(suggestedName.substring(dot + 1), ignoreCase = true)
    }

    /** Streams [source] into [uri] in chunks; throws on short copy. */
    private fun copyFileToUri(source: File, uri: Uri) {
        if (!source.isFile) {
            throw IllegalStateException("备份临时文件不存在")
        }
        val expected = source.length()
        val output = contentResolver.openOutputStream(uri, "wt")
            ?: throw IllegalStateException("无法打开保存位置写入")
        var copied = 0L
        source.inputStream().use { input ->
            output.use { out ->
                val buffer = ByteArray(256 * 1024)
                while (true) {
                    val read = input.read(buffer)
                    if (read < 0) break
                    out.write(buffer, 0, read)
                    copied += read
                }
                out.flush()
            }
        }
        if (copied != expected) {
            throw IllegalStateException(
                "写入不完整（$copied/$expected 字节）"
            )
        }
    }

    /**
     * Settings "change folder": always opens the tree picker.
     * Success answers {uri, name, valid:true}, cancel answers null.
     * If a third-party batch is already waiting on the picker, this
     * call just joins that same picker instead of opening a second.
     */
    private fun pickImportDir(result: MethodChannel.Result) {
        if (pendingImportDirResult != null) {
            result.error(
                "folder_request_in_progress",
                "已经有一个文件夹选择窗口正在进行",
                null
            )
            return
        }
        pendingImportDirResult = result
        if (pendingIncomingBatch == null && !launchImportDirPicker()) {
            pendingImportDirResult = null
            result.error("folder_picker_unavailable", "无法打开文件夹选择器", null)
        }
    }

    /** Opens ACTION_OPEN_DOCUMENT_TREE; false when it cannot launch. */
    private fun launchImportDirPicker(): Boolean {
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
            addFlags(
                Intent.FLAG_GRANT_READ_URI_PERMISSION or
                    Intent.FLAG_GRANT_WRITE_URI_PERMISSION or
                    Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION or
                    Intent.FLAG_GRANT_PREFIX_URI_PERMISSION
            )
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                savedImportDirUri()?.let {
                    putExtra(DocumentsContract.EXTRA_INITIAL_URI, it)
                }
            }
        }
        return try {
            @Suppress("DEPRECATION")
            startActivityForResult(intent, importDirRequest)
            true
        } catch (error: Exception) {
            Log.w(TAG, "import folder picker launch failed", error)
            false
        }
    }

    /**
     * Folder-picker result, shared by Settings (pickImportDir) and
     * a waiting third-party batch. A chosen folder is persisted as
     * the new default and the batch is written into it; cancelling
     * answers null to Dart and the batch falls back to app-internal
     * storage so the shared books still import.
     */
    private fun onImportDirResult(resultCode: Int, data: Intent?) {
        val result = pendingImportDirResult
        pendingImportDirResult = null
        val batch = pendingIncomingBatch
        pendingIncomingBatch = null
        val uri = data?.data
        if (resultCode != Activity.RESULT_OK || uri == null) {
            result?.success(null)
            if (batch != null) {
                io.execute { writeIncomingBatch(batch, null) }
            }
            return
        }
        val retained = try {
            contentResolver.takePersistableUriPermission(
                uri,
                Intent.FLAG_GRANT_READ_URI_PERMISSION or
                    Intent.FLAG_GRANT_WRITE_URI_PERMISSION
            )
            hasImportDirGrant(uri)
        } catch (error: Exception) {
            Log.w(TAG, "import folder persistable grant refused", error)
            false
        }
        if (!retained) {
            // Not persistable: do not pretend it is the default.
            io.execute {
                val name = importDirDisplayName(uri)
                runOnUiThread {
                    result?.success(
                        mapOf(
                            "uri" to uri.toString(),
                            "name" to name,
                            "valid" to false
                        )
                    )
                }
                if (batch != null) writeIncomingBatch(batch, null)
            }
            return
        }
        getSharedPreferences(importDirPrefs, Context.MODE_PRIVATE)
            .edit()
            .putString(importDirUriKey, uri.toString())
            .apply()
        io.execute {
            val name = importDirDisplayName(uri)
            runOnUiThread {
                result?.success(
                    mapOf(
                        "uri" to uri.toString(),
                        "name" to name,
                        "valid" to true
                    )
                )
            }
            if (batch != null) writeIncomingBatch(batch, uri)
        }
    }

    /** Existence/readability/size of a referenced document. */
    private fun checkUri(uri: Uri): Map<String, Any> {
        val size = querySize(uri) ?: 0L
        var readable = false
        try {
            contentResolver.openFileDescriptor(uri, "r")?.use {
                readable = true
            }
        } catch (error: Exception) {
            Log.w(TAG, "checkUri: document not readable", error)
            readable = false
        }
        return mapOf(
            "exists" to readable,
            "readable" to readable,
            "size" to size,
            "persistable" to hasPersistable(uri)
        )
    }

    /** Streaming SHA-256 of a referenced document (dedupe/rebind). */
    private fun sha256Uri(uri: Uri): String? =
        sha256UriWithSize(uri)["digest"] as String?

    /**
     * Streaming SHA-256 plus the byte count actually read. The
     * counted size is authoritative: a provider-reported SIZE of 0
     * must not reject a large book as empty, and empty / oversize /
     * unreadable stay distinguishable for Dart's user message
     * instead of collapsing into one null (1.0.7).
     */
    private fun sha256UriWithSize(uri: Uri): Map<String, Any?> {
        val input = try {
            contentResolver.openInputStream(uri)
        } catch (error: Exception) {
            Log.w(TAG, "sha256UriWithSize: open failed", error)
            null
        } ?: return mapOf(
            "digest" to null, "size" to 0L, "error" to "unreadable"
        )
        val digest = MessageDigest.getInstance("SHA-256")
        var total = 0L
        try {
            input.use { source ->
                val buffer = ByteArray(256 * 1024)
                while (true) {
                    val read = source.read(buffer)
                    if (read < 0) break
                    total += read
                    if (total > maxFileBytes) {
                        return mapOf(
                            "digest" to null,
                            "size" to total,
                            "error" to "too_large"
                        )
                    }
                    digest.update(buffer, 0, read)
                }
            }
        } catch (error: Exception) {
            Log.w(TAG, "sha256UriWithSize: read failed after $total bytes", error)
            return mapOf(
                "digest" to null, "size" to total, "error" to "unreadable"
            )
        }
        if (total == 0L) {
            return mapOf("digest" to null, "size" to 0L, "error" to "empty")
        }
        return mapOf(
            "digest" to digest.digest().joinToString("") { "%02x".format(it) },
            "size" to total,
            "error" to null
        )
    }

    /**
     * Opens a file descriptor for [uri] and returns the descriptor
     * number so Dart can seek inside the user's document without
     * copying it. Dart reads the descriptor itself with pread
     * (FdFileHandle); it must never reopen /proc/self/fd/N by
     * path — Android refuses that for documents outside app
     * storage (scoped storage / SELinux), which is exactly what
     * made every referenced EPUB fall back to an app-storage copy
     * in 1.0.7 (1.0.8 fix). Seekability is probed with lseek:
     * pipe-backed providers (some cloud apps) report
     * seekable=false and Dart refuses the reference with a clear
     * message instead of failing mid-book.
     */
    private fun openFd(uri: Uri): Map<String, Any>? {
        val pfd = contentResolver.openFileDescriptor(uri, "r") ?: return null
        val fd = pfd.fd
        var seekable = false
        var size = 0L
        try {
            size = Os.fstat(pfd.fileDescriptor).st_size
            Os.lseek(pfd.fileDescriptor, 0L, OsConstants.SEEK_CUR)
            seekable = true
        } catch (error: ErrnoException) {
            Log.w(TAG, "openFd: document not seekable (errno ${error.errno})")
            seekable = false
        } catch (error: Exception) {
            Log.w(TAG, "openFd: seek probe failed", error)
            seekable = false
        }
        if (size <= 0L) size = querySize(uri) ?: 0L
        // Keep the descriptor alive until Dart calls closeFd;
        // Dart duplicates it for its own reads, but the original
        // must stay open for the duplicate to remain valid.
        synchronized(openFds) { openFds[fd] = pfd }
        return mapOf(
            "fd" to fd,
            "seekable" to seekable,
            "size" to size
        )
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleIncomingIntent(intent)
    }

    private fun pendingFile(): File = File(filesDir, "incoming_pending.tsv")

    // Pending entries: path \t name \t size \t uri \t persistable \t
    // pending \t referenceable. A 1.1.0 pending candidate has an empty
    // path, a content:// uri and pending=1; referenceable=1 marks EPUB
    // (the only format truly referenced from the user's file).
    // Older rows without the last two columns still parse.
    private fun readPending(): MutableList<Map<String, Any>> {
        val file = pendingFile()
        if (!file.exists()) return mutableListOf()
        return file.readLines().mapNotNull { line ->
            val parts = line.split("\t")
            if (parts.size < 3) null
            else mapOf<String, Any>(
                "path" to parts[0],
                "name" to parts[1],
                "size" to (parts[2].toLongOrNull() ?: 0L),
                "uri" to (parts.getOrNull(3) ?: ""),
                "persistable" to (parts.getOrNull(4) == "1"),
                "pending" to (parts.getOrNull(5) == "1"),
                "referenceable" to (parts.getOrNull(6) == "1"),
                "kind" to (parts.getOrNull(7) ?: "book")
            )
        }.toMutableList()
    }

    private fun writePending(entries: List<Map<String, Any>>) {
        val file = pendingFile()
        if (entries.isEmpty()) {
            file.delete()
            return
        }
        // Every field is flattened: readLines() also splits on \r,
        // so a shared file name containing a carriage return used
        // to split one pending record into two corrupt rows and
        // silently lose the book (1.0.11).
        fun flat(value: Any?): String = (value?.toString() ?: "")
            .replace("\t", " ").replace("\n", " ").replace("\r", " ")
        file.writeText(entries.joinToString("\n") { entry ->
            val persistable = if (entry["persistable"] == true) "1" else "0"
            val pending = if (entry["pending"] == true) "1" else "0"
            val referenceable = if (entry["referenceable"] == true) "1" else "0"
            "${flat(entry["path"])}\t${flat(entry["name"])}\t${entry["size"]}" +
                "\t${flat(entry["uri"])}\t$persistable\t$pending\t$referenceable" +
                "\t${flat(entry["kind"] ?: "book")}"
        })
    }

    private fun takePendingIncoming(): List<Map<String, Any>> {
        val entries = readPending().filter {
            val path = it["path"] as? String ?: ""
            val uri = it["uri"] as? String ?: ""
            (path.isNotEmpty() && File(path).exists()) || uri.isNotEmpty()
        }
        writePending(emptyList())
        return entries
    }

    /** Queues copied files for Dart and pushes them if it is listening. */
    private fun deliverIncoming(copied: List<Map<String, Any>>) {
        if (copied.isEmpty()) return
        val pending = readPending()
        pending.addAll(copied)
        writePending(pending)
        runOnUiThread {
            val channel = incomingChannel ?: return@runOnUiThread
            val toDeliver = takePendingIncoming()
            if (toDeliver.isEmpty()) return@runOnUiThread
            channel.invokeMethod("files", toDeliver, object : MethodChannel.Result {
                override fun success(result: Any?) {}
                override fun error(code: String, message: String?, details: Any?) {
                    // Dart not listening yet (e.g. welcome flow):
                    // keep the files pending for takePending.
                    val restored = readPending()
                    restored.addAll(toDeliver)
                    writePending(restored)
                }
                override fun notImplemented() {
                    val restored = readPending()
                    restored.addAll(toDeliver)
                    writePending(restored)
                }
            })
        }
    }

    private fun toast(message: String) {
        runOnUiThread { Toast.makeText(this, message, Toast.LENGTH_LONG).show() }
    }

    /** The MIME used when creating a book document in the import folder. */
    private fun mimeForBookFileName(name: String): String {
        val lower = name.lowercase()
        return when {
            lower.endsWith(".js") || lower.endsWith(".mjs") ||
                lower.endsWith(".javascript") -> "text/javascript"
            lower.endsWith(".epub") -> "application/epub+zip"
            lower.endsWith(".txt") -> "text/plain"
            lower.endsWith(".md") || lower.endsWith(".markdown") ||
                lower.endsWith(".mdown") || lower.endsWith(".mkd") -> "text/markdown"
            lower.endsWith(".azw3") -> "application/vnd.amazon.mobi8-ebook"
            lower.endsWith(".mobi") || lower.endsWith(".azw") ->
                "application/x-mobipocket-ebook"
            lower.endsWith(".mp3") -> "audio/mpeg"
            lower.endsWith(".m4a") || lower.endsWith(".m4b") -> "audio/mp4"
            lower.endsWith(".aac") -> "audio/aac"
            lower.endsWith(".ogg") -> "audio/ogg"
            lower.endsWith(".opus") -> "audio/opus"
            lower.endsWith(".flac") -> "audio/flac"
            lower.endsWith(".wav") -> "audio/wav"
            lower.endsWith(".mp4") || lower.endsWith(".m4v") -> "video/mp4"
            lower.endsWith(".webm") -> "video/webm"
            lower.endsWith(".mkv") -> "video/x-matroska"
            lower.endsWith(".mov") -> "video/quicktime"
            lower.endsWith(".ts") -> "video/mp2t"
            lower.endsWith(".3gp") -> "video/3gpp"
            lower.endsWith(".cbz") -> "application/vnd.comicbook+zip"
            lower.endsWith(".zip") -> "application/zip"
            lower.endsWith(".jpg") || lower.endsWith(".jpeg") -> "image/jpeg"
            lower.endsWith(".png") -> "image/png"
            lower.endsWith(".webp") -> "image/webp"
            lower.endsWith(".gif") -> "image/gif"
            lower.endsWith(".bmp") -> "image/bmp"
            lower.endsWith(".avif") -> "image/avif"
            else -> "application/octet-stream"
        }
    }

    private fun reportSaveEvent(kind: String, name: String, message: String? = null) {
        runOnUiThread {
            saveChannel?.invokeMethod(
                "saveEvent",
                mapOf(
                    "kind" to kind,
                    "name" to name,
                    "message" to message
                )
            )
        }
    }

    /**
     * File name safe to create inside a folder: path separators and
     * other hostile characters are flattened (no traversal out of
     * the chosen tree), leading dots dropped, length capped while
     * keeping the book extension.
     */
    private fun sanitizeIncomingName(displayName: String): String {
        var cleaned = safeName(displayName).trim().trimStart('.').trim()
        if (!isSupportedLocalFileName(cleaned.lowercase()) &&
            !isExtensionFileName(cleaned.lowercase())) {
            val ext = displayName.substringAfterLast('.', "")
                .lowercase()
                .filter { it.isLetterOrDigit() }
            cleaned = if (ext.isEmpty()) "book.txt" else "book.$ext"
        }
        if (cleaned.length > 180) {
            val dot = cleaned.lastIndexOf('.')
            val ext = if (dot > 0) cleaned.substring(dot) else ""
            cleaned = cleaned.substring(0, 180 - ext.length).trim() + ext
        }
        return cleaned
    }

    /** Children of the tree root, grouped by lower-cased name. */
    private fun listTreeChildren(treeUri: Uri): Map<String, List<TreeChild>> {
        val childrenUri = DocumentsContract.buildChildDocumentsUriUsingTree(
            treeUri,
            DocumentsContract.getTreeDocumentId(treeUri)
        )
        fun query(withSize: Boolean): Map<String, List<TreeChild>> {
            val columns = if (withSize) {
                arrayOf(
                    DocumentsContract.Document.COLUMN_DOCUMENT_ID,
                    DocumentsContract.Document.COLUMN_DISPLAY_NAME,
                    DocumentsContract.Document.COLUMN_SIZE
                )
            } else {
                arrayOf(
                    DocumentsContract.Document.COLUMN_DOCUMENT_ID,
                    DocumentsContract.Document.COLUMN_DISPLAY_NAME
                )
            }
            val grouped = HashMap<String, MutableList<TreeChild>>()
            contentResolver.query(childrenUri, columns, null, null, null)
                ?.use { cursor ->
                    val idColumn = cursor.getColumnIndex(
                        DocumentsContract.Document.COLUMN_DOCUMENT_ID
                    )
                    val nameColumn = cursor.getColumnIndex(
                        DocumentsContract.Document.COLUMN_DISPLAY_NAME
                    )
                    val sizeColumn = cursor.getColumnIndex(
                        DocumentsContract.Document.COLUMN_SIZE
                    )
                    while (cursor.moveToNext()) {
                        if (idColumn < 0 || nameColumn < 0) break
                        val documentId = cursor.getString(idColumn) ?: continue
                        val name = cursor.getString(nameColumn) ?: continue
                        val size = if (sizeColumn >= 0 &&
                            !cursor.isNull(sizeColumn)
                        ) {
                            cursor.getLong(sizeColumn)
                        } else {
                            null
                        }
                        grouped.getOrPut(name.lowercase()) { ArrayList() }
                            .add(TreeChild(documentId, name, size))
                    }
                } ?: throw IllegalStateException("无法读取导入文件夹")
            return grouped
        }
        return try {
            query(withSize = true)
        } catch (error: Exception) {
            // A provider that rejects the SIZE column still lists
            // names; without sizes, same-name files are renamed
            // instead of reused.
            Log.w(TAG, "tree children SIZE query failed, retrying", error)
            query(withSize = false)
        }
    }

    private fun incomingEntry(
        path: String,
        uri: String,
        persistable: Boolean,
        referenceable: Boolean,
        name: String,
        size: Long,
        kind: String = "book"
    ): Map<String, Any> = mapOf(
        "path" to path,
        "uri" to uri,
        "persistable" to persistable,
        "pending" to false,
        "referenceable" to referenceable,
        "name" to name,
        "size" to size,
        "kind" to kind
    )

    /**
     * Writes one source into the default import folder. A same-name
     * file of the same size is reused as-is (re-sharing a book does
     * not duplicate it); a same-name file of a different size keeps
     * both by writing 名(1).ext, 名(2).ext, … The tree grant covers
     * the child document, so the delivered entry is persistable and
     * EPUB stays referenceable. Throws on any failure; the caller
     * falls back to app-internal storage. IO thread only.
     */
    private fun writeToImportDir(
        source: IncomingSource,
        treeUri: Uri
    ): Map<String, Any> {
        val sanitized = sanitizeIncomingName(source.displayName)
        val sourceSize = source.size.takeIf { it > 0L } ?: querySize(source.uri)
        val children = listTreeChildren(treeUri)
        val dot = sanitized.lastIndexOf('.')
        val stem = if (dot > 0) sanitized.substring(0, dot) else sanitized
        val ext = if (dot > 0) sanitized.substring(dot) else ""
        var candidate: String? = null
        for (suffix in 0..999) {
            val name = if (suffix == 0) sanitized else "$stem($suffix)$ext"
            val existing = children[name.lowercase()].orEmpty()
            if (existing.isEmpty()) {
                candidate = name
                break
            }
            val reusable = existing.firstOrNull {
                sourceSize != null && sourceSize > 0L && it.size == sourceSize
            }
            if (reusable != null) {
                val uri = DocumentsContract.buildDocumentUriUsingTree(
                    treeUri,
                    reusable.documentId
                )
                return incomingEntry(
                    path = "",
                    uri = uri.toString(),
                    persistable = true,
                    referenceable =
                        isReferenceableLocalFile(reusable.name.lowercase()),
                    name = reusable.name,
                    size = reusable.size ?: sourceSize ?: 0L
                )
            }
        }
        val targetName = candidate
            ?: throw IllegalStateException("导入文件夹里同名文件太多")
        val created = DocumentsContract.createDocument(
            contentResolver,
            treeDocumentUri(treeUri),
            mimeForBookFileName(targetName),
            targetName
        ) ?: throw IllegalStateException("无法在导入文件夹里创建文件")
        var total = 0L
        try {
            val input = contentResolver.openInputStream(source.uri)
                ?: throw IllegalStateException("无法读取来源文件")
            input.use { stream ->
                val output = contentResolver.openOutputStream(created, "wt")
                    ?: throw IllegalStateException("无法打开导入文件夹里的文件")
                output.use { target ->
                    val buffer = ByteArray(256 * 1024)
                    while (true) {
                        val read = stream.read(buffer)
                        if (read < 0) break
                        total += read
                        if (total > maxFileBytes) {
                            throw IllegalStateException(
                                "文件太大了（超过 ${maxFileBytes / (1024 * 1024)} MB），请换一个不超过上限的文件"
                            )
                        }
                        target.write(buffer, 0, read)
                    }
                }
            }
            if (total <= 0L) throw IllegalStateException("来源文件为空或无法读取")
        } catch (error: Exception) {
            // Do not leave a truncated book in the user's folder.
            try {
                DocumentsContract.deleteDocument(contentResolver, created)
            } catch (cleanupError: Exception) {
                Log.w(TAG, "partial import-folder file cleanup failed", cleanupError)
            }
            throw error
        }
        // Some providers rename on create; report the real name.
        val actualName = queryDocumentDisplayName(created)
            ?.let { safeName(it).trim().trimStart('.').trim() }
            ?.takeIf { it.isNotBlank() }
            ?: targetName
        return incomingEntry(
            path = "",
            uri = created.toString(),
            persistable = true,
            referenceable = isReferenceableLocalFile(actualName.lowercase()),
            name = actualName,
            size = total
        )
    }

    /**
     * App-internal fallback copy under filesDir/incoming_books/
     * with a unique file name. Not referenceable: Dart imports it
     * from the path. Throws on failure. IO thread only.
     */
    private fun writeToInternalDir(source: IncomingSource): Map<String, Any> {
        val dir = File(filesDir, "incoming_books").apply { mkdirs() }
        if (!dir.isDirectory) throw IllegalStateException("无法创建应用内导入目录")
        val sanitized = sanitizeIncomingName(source.displayName)
        val dot = sanitized.lastIndexOf('.')
        val stem = if (dot > 0) sanitized.substring(0, dot) else sanitized
        val ext = if (dot > 0) sanitized.substring(dot) else ""
        var destination = File(
            dir,
            "${stem}_${UUID.randomUUID().toString().take(8)}$ext"
        )
        while (destination.exists()) {
            destination = File(
                dir,
                "${stem}_${UUID.randomUUID().toString().take(8)}$ext"
            )
        }
        val total = try {
            val copied = copyUriToFile(source.uri, destination, maxFileBytes)
            if (copied <= 0L) throw IllegalStateException("来源文件为空或无法读取")
            copied
        } catch (error: Exception) {
            destination.delete()
            throw error
        }
        return incomingEntry(
            path = destination.absolutePath,
            uri = "",
            persistable = false,
            referenceable = false,
            name = sanitized,
            size = total
        )
    }

    /** Extension script copy awaiting Dart confirmation. IO only. */
    private fun writeExtensionInternal(source: IncomingSource): Map<String, Any> {
        val dir = File(filesDir, "incoming_extensions").apply { mkdirs() }
        val sanitized = sanitizeIncomingName(source.displayName)
        val dot = sanitized.lastIndexOf('.')
        val stem = if (dot > 0) sanitized.substring(0, dot) else sanitized
        val ext = if (dot > 0) sanitized.substring(dot) else ".js"
        val destination = File(
            dir, "${stem}_${UUID.randomUUID().toString().take(8)}$ext"
        )
        val total = try {
            val copied = copyUriToFile(source.uri, destination, maxExtensionBytes)
            if (copied <= 0L) throw IllegalStateException("来源文件为空或无法读取")
            copied
        } catch (error: Exception) {
            destination.delete()
            throw error
        }
        return incomingEntry(
            path = destination.absolutePath,
            uri = "",
            persistable = false,
            referenceable = false,
            name = sanitized,
            size = total,
            kind = "extension"
        )
    }

    /**
     * Writes a whole third-party batch: straight into the default
     * import folder when [treeUri] is given, otherwise (no folder
     * chosen, grant gone, or a folder write failed) into
     * app-internal storage, so a shared book is never lost to a
     * cancelled picker. Each finished file is delivered and
     * reported on the incoming_save channel at once. IO thread only.
     */
    private fun writeIncomingBatch(
        sources: List<IncomingSource>,
        treeUri: Uri?
    ) {
        var savedToFolder = 0
        var savedInternal = 0
        var lastSavedName = ""
        for (source in sources) {
            var entry: Map<String, Any>? = null
            var internal = false
            if (treeUri != null) {
                try {
                    entry = writeToImportDir(source, treeUri)
                } catch (error: Exception) {
                    Log.w(TAG, "import-folder write failed, falling back", error)
                }
            }
            if (entry == null) {
                try {
                    entry = writeToInternalDir(source)
                    internal = true
                } catch (error: Exception) {
                    Log.w(TAG, "internal incoming copy failed", error)
                    val detail = error.message?.takeIf { it.isNotBlank() }
                        ?: "请从书架手动导入"
                    val message =
                        "保存「${source.displayName}」失败：$detail"
                    toast(message)
                    reportSaveEvent("failed", source.displayName, message)
                    continue
                }
            }
            deliverIncoming(listOf(entry))
            val name = entry["name"] as? String ?: source.displayName
            lastSavedName = name
            if (internal) {
                savedInternal++
                reportSaveEvent("saved", name, "已保存到应用内")
            } else {
                savedToFolder++
                reportSaveEvent("saved", name)
            }
        }
        val saved = savedToFolder + savedInternal
        when {
            saved == 0 -> Unit
            savedInternal == saved ->
                toast("已保存到应用内，正在导入")
            savedInternal > 0 ->
                toast("已保存 $saved 本（$savedInternal 本在应用内），正在导入")
            saved == 1 -> toast("已保存「$lastSavedName」，正在导入")
            else -> toast("已保存 $saved 本，正在导入")
        }
    }

    /** VIEW / SEND / SEND_MULTIPLE entry point (cold and hot start). */
    private fun handleIncomingIntent(intent: Intent?) {
        if (intent == null) return
        // Read the declared MIME before the intent is consumed below.
        val sharedMime = intent.type
        val uris = ArrayList<Uri>()
        when (intent.action) {
            Intent.ACTION_VIEW -> intent.data?.let { uris.add(it) }
            Intent.ACTION_SEND -> {
                @Suppress("DEPRECATION")
                val uri = if (Build.VERSION.SDK_INT >= 33) {
                    intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
                } else {
                    intent.getParcelableExtra<Uri>(Intent.EXTRA_STREAM)
                }
                uri?.let { uris.add(it) }
            }
            Intent.ACTION_SEND_MULTIPLE -> {
                @Suppress("DEPRECATION")
                val list = if (Build.VERSION.SDK_INT >= 33) {
                    intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM, Uri::class.java)
                } else {
                    intent.getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM)
                }
                list?.let { uris.addAll(it) }
            }
            else -> return
        }
        if (uris.isEmpty()) {
            // Some senders only populate ClipData and leave EXTRA_STREAM
            // empty. Both forms are covered by the temporary read grant.
            val clip = intent.clipData
            if (clip != null) {
                for (index in 0 until clip.itemCount) {
                    clip.getItemAt(index).uri?.let { uris.add(it) }
                }
            }
        }
        if (uris.isEmpty()) return
        // Consume the intent so a configuration change / relaunch does
        // not import the same file twice.
        intent.action = Intent.ACTION_MAIN
        intent.data = null
        intent.removeExtra(Intent.EXTRA_STREAM)
        // content:// (normal) and file:// (some file managers,
        // ColorOS included) only; http:// is never followed.
        val contentUris = uris.filter { it.scheme == "content" || it.scheme == "file" }
        if (contentUris.size < uris.size) {
            toast("只支持通过文件管理器或分享打开的本地文件")
        }
        if (contentUris.isEmpty()) return
        if (contentUris.size > maxPickCount) {
            toast("一次最多导入 $maxPickCount 个文件，已只处理前 $maxPickCount 个")
        }
        // VIEW / SEND grants are transient. Validate the sources,
        // then write them into the default import folder; only the
        // saved copy is delivered to Dart. With no usable default
        // folder the user picks one once for the whole batch, and
        // cancelling falls back to app-internal storage.
        val sources = contentUris.take(maxPickCount)
        prepareImportCandidates(
            sources,
            fallbackMime = sharedMime,
            onError = { message ->
                runOnUiThread { toast(message) }
            },
            onDone = { picked, failures ->
                fun sourceOf(entry: Map<String, Any>): IncomingSource? {
                    val uri = entry["uri"] as? String ?: return null
                    val name = entry["name"] as? String ?: return null
                    return IncomingSource(
                        uri = Uri.parse(uri),
                        displayName = name,
                        size = (entry["size"] as? Number)?.toLong() ?: 0L
                    )
                }
                val extensionSources = picked
                    .filter { it["kind"] == "extension" }
                    .mapNotNull { sourceOf(it) }
                if (extensionSources.isNotEmpty()) {
                    // Copy into app-private storage (2MB cap) and let
                    // Dart ask for confirmation; never auto-install.
                    val copied = ArrayList<Map<String, Any>>()
                    for (source in extensionSources) {
                        try {
                            copied.add(writeExtensionInternal(source))
                        } catch (error: Exception) {
                            Log.w(TAG, "extension copy failed", error)
                            runOnUiThread {
                                toast("扩展文件「${source.displayName}」读取失败，已跳过")
                            }
                        }
                    }
                    if (copied.isNotEmpty()) deliverIncoming(copied)
                }
                val incoming = picked
                    .filter { it["kind"] != "extension" }
                    .mapNotNull { sourceOf(it) }
                runOnUiThread {
                    failures.firstOrNull()?.let {
                        toast(it["error"] as? String ?: "所选文件无法导入")
                    }
                }
                if (incoming.isEmpty()) return@prepareImportCandidates
                // Still on the IO thread: probing the saved grant
                // and writing the batch are binder/file work.
                val treeUri = validImportDirUri()
                if (treeUri != null) {
                    writeIncomingBatch(incoming, treeUri)
                } else {
                    runOnUiThread {
                        val waiting = pendingIncomingBatch
                        if (waiting != null) {
                            // Picker already open for an earlier
                            // batch: this one joins it, still a
                            // single folder choice.
                            waiting.addAll(incoming)
                            return@runOnUiThread
                        }
                        pendingIncomingBatch = incoming.toMutableList()
                        toast("选择第三方导入的保存文件夹")
                        if (!launchImportDirPicker()) {
                            val batch = pendingIncomingBatch
                            pendingIncomingBatch = null
                            if (batch != null) {
                                io.execute { writeIncomingBatch(batch, null) }
                            }
                        }
                    }
                }
            }
        )
    }

    private fun canReadIncomingUri(uri: Uri): Boolean = try {
        val stream = contentResolver.openInputStream(uri) ?: return false
        stream.use { it.read() }
        true
    } catch (error: Exception) {
        Log.w(TAG, "incoming source is not readable", error)
        false
    }

    /**
     * Volume-key page turns: only while Dart has enabled them
     * (reader visible + setting on). Both DOWN and UP are consumed
     * so the system volume UI never appears while turning; the event
     * fires once per physical press (holding the key does not
     * auto-repeat page turns). Dart answers whether it consumed the
     * press: menu/sheet/selection open (1.0.10) answers false and the
     * key then adjusts the volume naturally instead of turning a
     * page. When disabled, keys fall through untouched.
     */
    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        if (volumeKeyEnabled &&
            (event.keyCode == KeyEvent.KEYCODE_VOLUME_DOWN ||
                event.keyCode == KeyEvent.KEYCODE_VOLUME_UP)
        ) {
            if (event.action == KeyEvent.ACTION_DOWN &&
                event.repeatCount == 0
            ) {
                val down = event.keyCode == KeyEvent.KEYCODE_VOLUME_DOWN
                val channel = readerChannel
                if (channel == null) {
                    adjustVolume(down)
                } else {
                    channel.invokeMethod(
                        "volumeKey",
                        if (down) "next" else "prev",
                        object : MethodChannel.Result {
                            override fun success(result: Any?) {
                                if (result != true) adjustVolume(down)
                            }

                            override fun error(
                                code: String,
                                message: String?,
                                details: Any?
                            ) {
                                adjustVolume(down)
                            }

                            override fun notImplemented() {
                                adjustVolume(down)
                            }
                        }
                    )
                }
            }
            return true
        }
        return super.dispatchKeyEvent(event)
    }

    /** Natural volume behaviour for an unconsumed volume key. */
    private fun adjustVolume(down: Boolean) {
        val audio = getSystemService(Context.AUDIO_SERVICE) as? AudioManager
            ?: return
        audio.adjustStreamVolume(
            AudioManager.STREAM_MUSIC,
            if (down) {
                AudioManager.ADJUST_LOWER
            } else {
                AudioManager.ADJUST_RAISE
            },
            AudioManager.FLAG_SHOW_UI
        )
    }

    override fun onDestroy() {
        // Never leak volume interception / keep-screen-on past
        // the activity, even if Dart forgot to disable them.
        volumeKeyEnabled = false
        window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        synchronized(openFds) {
            openFds.values.forEach {
                try {
                    it.close()
                } catch (error: Exception) {
                    // Best effort.
                    Log.w(TAG, "onDestroy: fd close failed", error)
                }
            }
            openFds.clear()
        }
        io.shutdown()
        super.onDestroy()
    }
}
