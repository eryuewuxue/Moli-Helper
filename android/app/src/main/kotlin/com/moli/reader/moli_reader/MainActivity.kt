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
import android.provider.MediaStore
import android.provider.OpenableColumns
import android.system.ErrnoException
import android.system.Os
import android.system.OsConstants
import android.util.Log
import android.media.AudioManager
import android.view.KeyEvent
import android.view.WindowManager
import android.widget.Toast
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream
import java.security.MessageDigest
import java.util.UUID
import java.util.concurrent.Executors

/**
 * Storage Access Framework bridge (1.1.0 import consent).
 *
 * Every import source — in-app pick (ACTION_OPEN_DOCUMENT), a
 * VIEW/SEND share and the "replace unreadable source" picker — goes
 * through ONE flow: this activity only validates the URIs and hands
 * them to Dart as pending candidates (no copy, no persistable grant).
 * Dart then explains the choice to the user:
 *  - "reference the original": takePersistable(uri) and import by URI.
 *    Only EPUB is truly referenced (read chapter-by-chapter from the
 *    user's file, no copy); TXT / Markdown / MOBI / AZW3 are parsed
 *    into SQLite and keep no copy either, so they need no long-lived
 *    grant;
 *  - "copy one": copyUriToTemp(uri) is imported from an app-private
 *    copy (EPUB keeps that copy; other formats parse it away);
 *  - "cancel": nothing is read or stored.
 * A candidate that already has a persisted grant (persistable=true)
 * is imported directly without asking again.
 *
 * The old ACTION_CREATE_DOCUMENT save round-trip (queueIncomingSaves /
 * startNextSave / onSaveResult) was unreachable and has been removed.
 *
 * Limits: at most [maxPickCount] files per pick/share, at most
 * [maxFileBytes] per file and [maxBatchBytes] per batch. Picks are
 * isolated per file (1.0.9): a bad file yields an error entry for
 * that file only and never deletes the rest of the batch.
 *
 * The native_files channel also serves referenced documents for Dart:
 * checkUri / sha256Uri / sha256UriWithSize / openFd / closeFd /
 * releasePersistable / takePersistable / copyUriToTemp (the copy the
 * user chose, or the copy fallback when a document cannot be read in
 * place).
 */
class MainActivity : FlutterActivity() {
    private val channelName = "com.moli.reader/native_files"
    private val pickRequest = 41371
    private val incomingPickRequest = 41374

    // Fds handed to Dart by openFd, kept alive here until closeFd.
    private val openFds = HashMap<Int, ParcelFileDescriptor>()
    private val io = Executors.newSingleThreadExecutor()

    private var incomingChannel: MethodChannel? = null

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
    // First-start permission prompt: answered in
    // onRequestPermissionsResult after the reader taps 「进入茉莉」.
    private val startupPermissionRequest = 41375
    private var pendingStartupPermissionResult: MethodChannel.Result? = null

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
        private var awaitingIncomingPick = false

        private const val TAG = "MoliImport"
        private const val maxPickCount = 50
        private const val maxFileBytes = 600L * 1024 * 1024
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
        lastFrameworkHandlesBack = frameworkHandlesBack
        logBack("setFrameworkHandlesBack($frameworkHandlesBack) pre")
        super.setFrameworkHandlesBack(frameworkHandlesBack)
        logBack("setFrameworkHandlesBack($frameworkHandlesBack) post")
        if (frameworkHandlesBack) scheduleBackCallbackRefresh()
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
        // First-start runtime permissions. Only permissions that are
        // actually used on this Android version are requested:
        // notifications on 13+, legacy external storage on 9 and below.
        // API 29–32 need neither for SAF import or MediaStore image saves.
        // Dart calls this once after the final welcome-button tap.
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "com.moli.reader/startup_permissions"
        ).setMethodCallHandler { call, result ->
            if (call.method != "request") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            val required = ArrayList<String>()
            if (Build.VERSION.SDK_INT >= 33) {
                if (checkSelfPermission(android.Manifest.permission.POST_NOTIFICATIONS) !=
                    PackageManager.PERMISSION_GRANTED
                ) {
                    required.add(android.Manifest.permission.POST_NOTIFICATIONS)
                }
            } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M &&
                Build.VERSION.SDK_INT <= Build.VERSION_CODES.P
            ) {
                if (checkSelfPermission(android.Manifest.permission.WRITE_EXTERNAL_STORAGE) !=
                    PackageManager.PERMISSION_GRANTED
                ) {
                    required.add(android.Manifest.permission.WRITE_EXTERNAL_STORAGE)
                }
            }
            if (required.isEmpty()) {
                result.success(emptyMap<String, Boolean>())
            } else if (pendingStartupPermissionResult != null) {
                result.error(
                    "permission_request_in_progress",
                    "已经有一个权限请求正在进行",
                    null
                )
            } else {
                pendingStartupPermissionResult = result
                requestPermissions(required.toTypedArray(), startupPermissionRequest)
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
        // System share sheet for highlights/notes/bookmarks (1.0.4).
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
                } else if (call.method == "shareText") {
                    val text = call.argument<String>("text").orEmpty()
                    try {
                        val intent = Intent(Intent.ACTION_SEND).apply {
                            type = "text/plain"
                            putExtra(Intent.EXTRA_TEXT, text)
                        }
                        startActivity(Intent.createChooser(intent, "分享"))
                        result.success(true)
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
                    else -> result.notImplemented()
                }
            }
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
        if (requestCode == startupPermissionRequest) {
            val result = pendingStartupPermissionResult
            pendingStartupPermissionResult = null
            if (result != null) {
                val answered = HashMap<String, Boolean>()
                for (index in permissions.indices) {
                    answered[permissions[index]] =
                        grantResults.getOrNull(index) == PackageManager.PERMISSION_GRANTED
                }
                result.success(answered)
            }
            return
        }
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
            incomingPickRequest -> onIncomingReplacePickResult(resultCode, data)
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
                    "一次最多导入 $maxPickCount 本书，请分批选择",
                    null
                )
            } else {
                toast("一次最多导入 $maxPickCount 本书，请分批选择")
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

    /**
     * Some share targets hand out a display name without a suffix while
     * the intent MIME (or the provider's own type) still says what the
     * book is. Keep the previous 1.0.x behaviour: append the matching
     * suffix instead of rejecting the file as an unknown format.
     */
    private fun fileNameWithMimeFallback(displayName: String, mimeType: String?): String {
        if (isSupportedBookFileName(displayName.lowercase())) return displayName
        val mime = mimeType?.lowercase().orEmpty()
        val suffix = when {
            mime.contains("epub") -> ".epub"
            mime.contains("mobi8") || mime.contains("azw3") -> ".azw3"
            mime.contains("mobipocket") ||
                mime.contains("x-mobi") ||
                mime.contains("amazon.ebook") -> ".mobi"
            mime.contains("markdown") -> ".md"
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
                if (!isSupportedBookFileName(lower)) {
                    fail(
                        displayName,
                        "unsupported",
                        "「$displayName」不是支持的电子书格式，已跳过"
                    )
                    continue
                }
                try {
                    val declaredSize = querySize(uri)
                    if (declaredSize != null && declaredSize > maxFileBytes) {
                        fail(
                            displayName,
                            "too_large",
                            "「$displayName」太大了（超过 ${maxFileBytes / (1024 * 1024)} MB），已跳过"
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
                    val isEpub = lower.endsWith(".epub")
                    picked.add(
                        mapOf(
                            // No local copy yet: this is only a
                            // candidate waiting for Dart's answer.
                            "path" to "",
                            "uri" to uri.toString(),
                            // Already-covered EPUB keeps its persisted
                            // grant so a repeated pick imports silently.
                            "persistable" to (isEpub && hasPersistable(uri)),
                            "pending" to true,
                            // Only EPUB can stay referenced (read from
                            // the user's file chapter by chapter).
                            "referenceable" to isEpub,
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
     * senders rarely offer it) — those files go through the save flow
     * instead, and the saved document is referenced.
     */
    private fun takePersistable(uri: Uri): Boolean {
        return try {
            contentResolver.takePersistableUriPermission(
                uri,
                Intent.FLAG_GRANT_READ_URI_PERMISSION
            )
            true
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
                "referenceable" to (parts.getOrNull(6) == "1")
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
                "\t${flat(entry["uri"])}\t$persistable\t$pending\t$referenceable"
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
        // content:// only (manifest already filters VIEW; SEND extras
        // are not scheme-filtered, so re-check here). A file:// or
        // http:// reference is never followed into the importer.
        val contentUris = uris.filter { it.scheme == "content" }
        if (contentUris.size < uris.size) {
            toast("只支持通过文件管理器或分享打开的本地书籍文件")
        }
        if (contentUris.isEmpty()) return
        if (contentUris.size > maxPickCount) {
            toast("一次最多导入 $maxPickCount 本书，已只处理前 $maxPickCount 本")
        }
        // A share/open intent already carries the document the user
        // picked. 1.1.0: do NOT copy and do NOT take a persistable
        // grant here — hand the URIs to Dart as pending candidates and
        // let the user choose "reference the original" or "copy one"
        // (same consent flow as the in-app picker).
        val sources = contentUris.take(maxPickCount)
        prepareImportCandidates(
            sources,
            fallbackMime = sharedMime,
            onError = { message ->
                runOnUiThread {
                    toast(message)
                }
            },
            onDone = { picked, failures ->
                if (picked.isNotEmpty()) deliverIncoming(picked)
                runOnUiThread {
                    if (picked.isEmpty() && failures.isNotEmpty()) {
                        // Some third-party FileProviders forget to attach
                        // FLAG_GRANT_READ_URI_PERMISSION. No app can bypass
                        // that refusal; ask the system picker for a fresh
                        // readable grant instead of failing outright.
                        launchIncomingReplacePicker("来源应用未授予读取权限，请从系统选择器选中该书")
                    } else {
                        failures.firstOrNull()?.let {
                            toast(it["error"] as? String ?: "所选文件无法导入")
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

    private fun launchIncomingReplacePicker(message: String? = null) {
        if (awaitingIncomingPick) return
        awaitingIncomingPick = true
        message?.let(::toast)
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
            @Suppress("DEPRECATION")
            startActivityForResult(intent, incomingPickRequest)
        } catch (error: Exception) {
            awaitingIncomingPick = false
            Log.w(TAG, "fallback picker launch failed", error)
            toast("无法打开系统文件选择器，请从书架手动导入")
        }
    }

    private fun onIncomingReplacePickResult(resultCode: Int, data: Intent?) {
        awaitingIncomingPick = false
        if (resultCode != Activity.RESULT_OK || data == null) {
            toast("已取消导入")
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
            toast("没有选择可导入的文件")
            return
        }
        val selected = uris.take(maxPickCount)
        if (uris.size > maxPickCount) {
            toast("一次最多导入 $maxPickCount 本书，已只处理前 $maxPickCount 本")
        }
        prepareImportCandidates(
            selected,
            onError = { message ->
                runOnUiThread {
                    toast(message)
                }
            },
            onDone = { picked, failures ->
                deliverIncoming(picked)
                runOnUiThread {
                    if (failures.isNotEmpty() && picked.isEmpty()) {
                        failures.firstOrNull()?.let {
                            toast(it["error"] as? String ?: "所选文件无法导入")
                        }
                    }
                }
            }
        )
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
