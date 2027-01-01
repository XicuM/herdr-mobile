package dev.herdr.herdr_mobile

import android.Manifest
import android.app.Activity
import android.app.AlarmManager
import android.app.Application
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.RemoteInput
import android.app.Service
import android.content.ActivityNotFoundException
import android.content.ContentResolver
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.graphics.BitmapFactory
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.media.RingtoneManager
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.os.SystemClock
import android.provider.Settings
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import android.speech.tts.Voice
import android.view.textclassifier.TextClassificationManager
import android.view.textclassifier.TextLanguage
import androidx.core.content.FileProvider
import com.google.android.gms.common.moduleinstall.ModuleInstall
import com.google.android.gms.common.moduleinstall.ModuleInstallRequest
import com.google.mlkit.vision.barcode.common.Barcode
import com.google.mlkit.vision.codescanner.GmsBarcodeScannerOptions
import com.google.mlkit.vision.codescanner.GmsBarcodeScanning
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterEngineCache
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.Locale
import java.util.concurrent.Executors

/**
 * Runs the Flutter engine with the process instead of the activity, so the Dart side keeps its bridge
 * connection, and keeps raising alerts, after the activity is closed. [StatusService] keeps the process
 * alive while Dart reports a status; Dart drives everything here through the "herdr/android" channel.
 */
class HerdrApp : Application() {
    lateinit var channel: MethodChannel
    var activity: Activity? = null
    var askPending = false
    var serviceRunning = false
    private var status: Pair<String, String>? = null
    internal var dartReady = false
    private var pendingOpen: Map<String, String?>? = null
    private val nm get() = getSystemService(NOTIFICATION_SERVICE) as NotificationManager

    override fun onCreate() {
        super.onCreate()
        if (Build.VERSION.SDK_INT >= 26) {
            // Remove legacy channels to ensure custom sounds and importance take effect
            for (legacy in listOf("blocked", "finished", "blocked_v2", "finished_v2")) {
                nm.deleteNotificationChannel(legacy)
            }

            createChannels()
        }
        val engine = FlutterEngine(this)
        channel = MethodChannel(engine.dartExecutor.binaryMessenger, "herdr/android")
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "ready" -> { dartReady = true; flushOpen(); flushShared(); flushReplies() }
                "labels" -> setLabels(call.arguments<Map<String, String>>()!!)
                "status" -> setStatus(call.argument<String>("title")?.let { it to call.argument<String>("text")!! })
                "alert" -> alert(
                    call.argument<String>("key")!!, call.argument<String>("title")!!, call.argument<String>("text")!!,
                    call.argument<String>("place")!!, call.argument<String>("machine")!!, call.argument<String>("pane")!!,
                    call.argument<Boolean>("urgent")!!, call.argument<ByteArray>("icon"),
                    call.argument<String>("delivery"), call.argument<String>("action"),
                    call.argument<Boolean>("reply") == true, call.argument<Boolean>("update") == true,
                    call.argument<String>("speak"),
                )
                "deliveriesDir" -> return@setMethodCallHandler result.success(
                    File(cacheDir, "deliveries").apply { mkdirs() }.path)
                // Never in a backup, whatever the manifest says.
                "privateDir" -> return@setMethodCallHandler result.success(noBackupFilesDir.path)
                "openFile" -> return@setMethodCallHandler openFile(
                    call.argument<String>("path")!!, call.argument<String>("mime")!!, result)
                "shareFile" -> return@setMethodCallHandler shareFile(
                    call.argument<String>("path")!!, call.argument<String>("mime")!!, result)
                "shareText" -> return@setMethodCallHandler shareText(call.argument<String>("text")!!, result)
                "openUrl" -> return@setMethodCallHandler openUrl(
                    call.argument<String>("url")!!, result)
                "cancel" -> call.argument<String>("key")?.let {
                    alerts.remove(it)
                    nm.cancel(it.hashCode())
                }
                "sound" -> playSound(call.argument<Boolean>("urgent") == true)
                "awake" -> awake.acquire(30_000)
                "speak" -> speak(call.argument<String>("key")!!, call.argument<String>("text")!!)
                "stopSpeaking" -> stopSpeaking()
                "retryIn" -> retryIn(call.argument<Number>("ms")!!.toLong())
                "askPermissions" -> askPermissions()
                "askBattery" -> askBattery()
                "openNotificationSettings" -> openNotificationSettings()
                "isIgnoringBatteryOptimizations" -> return@setMethodCallHandler result.success(isIgnoringBatteryOptimizations())
                "pickFiles" -> return@setMethodCallHandler pickFiles(
                    result,
                    mime = call.argument<String>("mime") ?: "*/*",
                    multiple = call.argument<Boolean>("multiple") ?: true,
                )
                "scan" -> return@setMethodCallHandler scan(result)
                // Material You's accent, from the wallpaper (Android 12+).
                "sdk" -> return@setMethodCallHandler result.success(Build.VERSION.SDK_INT)
                "systemColor" -> return@setMethodCallHandler result.success(
                    if (Build.VERSION.SDK_INT >= 31) getColor(android.R.color.system_accent1_500) else null)
                // The whole of it, as `CorePalette.fromList` reads it: five palettes, tones 1000 down to 0.
                "systemPalette" -> return@setMethodCallHandler result.success(
                    if (Build.VERSION.SDK_INT >= 31) systemPalette() else null)
                else -> return@setMethodCallHandler result.notImplemented()
            }
            result.success(null)
        }
        engine.dartExecutor.executeDartEntrypoint(DartExecutor.DartEntrypoint.createDefault())
        FlutterEngineCache.getInstance().put(ENGINE, engine)
        watchNetworks()
    }

    private val main = Handler(Looper.getMainLooper())

    /**
     * Tells Dart of each network the phone gets, so it dials again after a time without one. A request has
     * NOT_VPN by default, so these are the networks under a VPN, whose own stays up without them.
     */
    private fun watchNetworks() {
        val request = NetworkRequest.Builder().addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET).build()
        getSystemService(ConnectivityManager::class.java)?.registerNetworkCallback(
            request, object : ConnectivityManager.NetworkCallback() {
                override fun onAvailable(network: Network) {
                    main.post { if (dartReady) channel.invokeMethod("network", null) }
                }
            })
    }

    private val retry = AlarmManager.OnAlarmListener { if (dartReady) channel.invokeMethod("retry", null) }

    /** Tells Dart to dial again in [ms], more or less, even if the phone sleeps until then. */
    private fun retryIn(ms: Long) {
        val alarms = getSystemService(AlarmManager::class.java) ?: return
        alarms.cancel(retry)
        alarms.setWindow(AlarmManager.ELAPSED_REALTIME_WAKEUP, SystemClock.elapsedRealtime() + ms, ms / 3, "retry", retry, main)
    }

    /** Keeps the phone up from a turn's end until its reply has been read aloud. */
    private val awake by lazy {
        getSystemService(PowerManager::class.java)
            .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "herdr:speech").apply { setReferenceCounted(false) }
    }
    private val audio by lazy { getSystemService(AudioManager::class.java) }
    private val speechAudio = AudioAttributes.Builder()
        .setUsage(AudioAttributes.USAGE_MEDIA).setContentType(AudioAttributes.CONTENT_TYPE_SPEECH).build()
    private var focus: AudioFocusRequest? = null
    private val onFocus = AudioManager.OnAudioFocusChangeListener {
        // A call, or something else played: it isn't talked over, nor picked up again halfway.
        if (it == AudioManager.AUDIOFOCUS_LOSS || it == AudioManager.AUDIOFOCUS_LOSS_TRANSIENT) spoken()
    }
    private var tts: TextToSpeech? = null
    private var ttsReady = false
    private var defaultVoice: Voice? = null
    private data class AlertRecord(
        val key: String, val title: String, val text: String, val place: String,
        val machine: String, val pane: String, val urgent: Boolean, val iconBytes: ByteArray?,
        val delivery: String?, val action: String?, val reply: Boolean, val speak: String,
    )
    private val alerts = mutableMapOf<String, AlertRecord>()

    private var speech: Pair<String, String>? = null // whose is read, and what
    private var speechId = 0
    private val speechWorker = Executors.newSingleThreadExecutor {
        Thread(it, "herdr-tts-lang").apply { isDaemon = true }
    }

    /** Reads [text] aloud with the phone's own engine, instead of what it was reading; `spoken` tells Dart it ended. */
    private fun speak(key: String, text: String) {
        val prev = speech?.first
        speech = key to text
        speechId++
        if (prev != null && prev != key) refreshAlert(prev)
        refreshAlert(key)
        awake.acquire(600_000)
        if (ttsReady) return say()
        if (tts != null) return // starting: it says the latest
        tts = TextToSpeech(this) { status -> main.post {
            if (status != TextToSpeech.SUCCESS) {
                tts?.shutdown()
                tts = null
                spoken("This phone has no text-to-speech engine: set one up in Android's settings.")
            } else {
                ttsReady = true
                defaultVoice = runCatching { tts?.defaultVoice }.getOrNull()
                tts?.setAudioAttributes(speechAudio)
                tts?.setOnUtteranceProgressListener(object : UtteranceProgressListener() {
                    override fun onStart(id: String) {}
                    override fun onDone(id: String) { main.post { if (id == "$speechId last") spoken() } }
                    @Deprecated("Deprecated in Java")
                    override fun onError(id: String) = onError(id, TextToSpeech.ERROR)
                    override fun onError(id: String, code: Int) {
                        main.post {
                            if (id.startsWith("$speechId ")) spoken("The phone's text-to-speech failed ($code).")
                        }
                    }
                })
                say()
            }
        } }
    }

    private fun say() {
        val text = speech?.second ?: return
        val id = speechId
        if (Build.VERSION.SDK_INT < 29) return speakNow(id, text, null)
        speechWorker.execute {
            val lang = detectLanguage(text)
            main.post { if (id == speechId) speakNow(id, text, lang) }
        }
    }

    private fun detectLanguage(text: String): Locale? {
        if (Build.VERSION.SDK_INT < 29) return null
        return runCatching {
            val tcm = getSystemService(TextClassificationManager::class.java) ?: return null
            val sample = text.trim().take(1000)
            if (sample.isEmpty()) return null
            val detected = tcm.textClassifier.detectLanguage(TextLanguage.Request.Builder(sample).build())
            if (detected.localeHypothesisCount == 0) return null
            val top = detected.getLocale(0)
            if (detected.getConfidenceScore(top) < 0.5f) return null
            val locale = top.toLocale()
            if (locale.language.isEmpty() || locale.language == "und") null else locale
        }.getOrNull()
    }

    private fun applyLanguage(tts: TextToSpeech, lang: Locale?) {
        val fallback = runCatching { tts.defaultVoice }.getOrNull() ?: defaultVoice
        if (lang != null && lang.language != fallback?.locale?.language) {
            if (tts.setLanguage(lang) >= TextToSpeech.LANG_AVAILABLE) return
        }
        // Restore the default voice/language so a previous utterance's language doesn't stick.
        if (fallback != null) {
            tts.voice = fallback
        } else {
            tts.language = Locale.getDefault()
        }
    }

    private fun speakNow(id: Int, text: String, lang: Locale?) {
        val tts = tts ?: return
        if (!ttsReady) return
        if (!takeFocus()) return spoken() // in a call
        applyLanguage(tts, lang)
        // A line each, which gives it its pauses, none longer than the engine takes.
        val parts = text.lines().flatMap { it.chunked(TextToSpeech.getMaxSpeechInputLength() - 1) }
        parts.forEachIndexed { i, part ->
            val queued = tts.speak(
                part, if (i == 0) TextToSpeech.QUEUE_FLUSH else TextToSpeech.QUEUE_ADD, null,
                "$id ${if (i == parts.lastIndex) "last" else i}")
            if (queued != TextToSpeech.SUCCESS) {
                // Its engine was updated or stopped: the next one starts it again.
                tts.shutdown()
                this.tts = null
                ttsReady = false
                defaultVoice = null
                return spoken("The phone's text-to-speech stopped. Try again.")
            }
        }
    }

    private fun takeFocus(): Boolean {
        val granted = if (Build.VERSION.SDK_INT >= 26) {
            val request = focus ?: AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_MAY_DUCK)
                .setAudioAttributes(speechAudio).setOnAudioFocusChangeListener(onFocus, main).build().also { focus = it }
            audio.requestAudioFocus(request)
        } else {
            @Suppress("DEPRECATION")
            audio.requestAudioFocus(onFocus, AudioManager.STREAM_MUSIC, AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_MAY_DUCK)
        }
        return granted == AudioManager.AUDIOFOCUS_REQUEST_GRANTED
    }

    private fun stopSpeaking() {
        val prev = speech?.first
        speech = null
        speechId++
        if (prev != null) refreshAlert(prev)
        if (ttsReady) tts?.stop()
        if (Build.VERSION.SDK_INT >= 26) {
            focus?.let { audio.abandonAudioFocusRequest(it) }
        } else {
            @Suppress("DEPRECATION")
            audio.abandonAudioFocus(onFocus)
        }
        if (awake.isHeld) awake.release()
    }

    /** Reads the reply held by the alert for [key], updating its button to Stop reading. */
    fun speakAlert(key: String) {
        val text = alerts[key]?.speak ?: return
        if (dartReady) channel.invokeMethod("speaking", mapOf("key" to key))
        speak(key, text)
    }

    /** Stops speech from an alert's Stop reading button. */
    fun stopAlertSpeech() {
        spoken()
    }

    private fun refreshAlert(key: String) {
        val r = alerts[key] ?: return
        alert(
            r.key, r.title, r.text, r.place, r.machine, r.pane,
            r.urgent, r.iconBytes, r.delivery, r.action, r.reply, update = true, speak = r.speak,
        )
    }

    /** The reading ended, by itself or for [error]. */
    private fun spoken(error: String? = null) {
        val key = speech?.first ?: return
        stopSpeaking()
        channel.invokeMethod("spoken", mapOf("key" to key, "error" to error))
    }

    private var pick: MethodChannel.Result? = null

    /** Opens the system's file picker for one or more files; [MainActivity] reads what it picks and answers through [picked]. */
    private fun pickFiles(result: MethodChannel.Result, mime: String = "*/*", multiple: Boolean = true) {
        val activity = activity ?: return result.error("pick", "the app isn't on screen", null)
        picked { it.success(emptyList<Any>()) }
        pick = result
        try {
            @Suppress("DEPRECATION")
            val intent = Intent(Intent.ACTION_OPEN_DOCUMENT)
                .addCategory(Intent.CATEGORY_OPENABLE)
                .setType(mime)
            if (multiple) intent.putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
            activity.startActivityForResult(intent, PICK_FILE)
        } catch (e: ActivityNotFoundException) {
            picked { it.error("pick", "no file picker on this phone", null) }
        }
    }

    /** Answers the pick Dart waits for, if any, once. */
    fun picked(answer: (MethodChannel.Result) -> Unit) {
        val result = pick ?: return
        pick = null
        answer(result)
    }

    /** A QR code's text, read by Play services' own scanner (no camera permission here); null if cancelled. */
    private fun scan(result: MethodChannel.Result) {
        val activity = activity ?: return result.error("scan", "The app isn't on screen", null)
        val options = GmsBarcodeScannerOptions.Builder().setBarcodeFormats(Barcode.FORMAT_QR_CODE).build()
        val scanner = GmsBarcodeScanning.getClient(activity, options)
        // An APK from GitHub isn't installed by Play, so Play services may not have fetched the scanner yet.
        ModuleInstall.getClient(this).installModules(ModuleInstallRequest.newBuilder().addApi(scanner).build())
            .onSuccessTask { scanner.startScan() }
            .addOnSuccessListener { result.success(it.rawValue) }
            .addOnCanceledListener { result.success(null) }
            .addOnFailureListener { result.error("scan", it.message, null) }
    }

    /** Shows [status] (title, text) in the ongoing notification, starting the service; null stops it. */
    private fun setStatus(status: Pair<String, String>?) {
        // The same status again still restarts a service the system has stopped.
        if (status == this.status && (status == null || serviceRunning)) return
        this.status = status
        val service = Intent(this, StatusService::class.java)
        if (status == null) {
            stopService(service)
        } else if (serviceRunning) {
            nm.notify(STATUS_ID, statusNotification())
        } else {
            // Not allowed from the background on Android 12+; the next status retries.
            try {
                if (Build.VERSION.SDK_INT >= 26) startForegroundService(service) else startService(service)
            } catch (e: Exception) {
                this.status = null
            }
        }
    }

    /** The words Dart gave for what Android writes itself, in the app's language. */
    private var labels: Map<String, String> = emptyMap()
    private fun label(key: String, english: String) = labels[key] ?: english

    private fun setLabels(given: Map<String, String>) {
        if (given == labels) return
        labels = given
        if (Build.VERSION.SDK_INT >= 26) createChannels()
        if (serviceRunning) nm.notify(STATUS_ID, statusNotification())
    }

    /** Making a channel again only changes its name. */
    @android.annotation.TargetApi(26)
    private fun createChannels() {
        val audioAttributes = AudioAttributes.Builder()
            .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
            .setUsage(AudioAttributes.USAGE_NOTIFICATION)
            .build()

        val blockedSound = Uri.parse("${ContentResolver.SCHEME_ANDROID_RESOURCE}://$packageName/${R.raw.herdr_blocked}")
        val doneSound = Uri.parse("${ContentResolver.SCHEME_ANDROID_RESOURCE}://$packageName/${R.raw.herdr_done}")

        val blockedChannel = NotificationChannel(BLOCKED, label("blocked", "Agent needs you"), NotificationManager.IMPORTANCE_HIGH).apply {
            setSound(blockedSound, audioAttributes)
            enableVibration(true)
        }
        val finishedChannel = NotificationChannel(FINISHED, label("finished", "Agent finished"), NotificationManager.IMPORTANCE_HIGH).apply {
            setSound(doneSound, audioAttributes)
            enableVibration(true)
        }

        nm.createNotificationChannels(listOf(
            NotificationChannel(STATUS, label("status", "Connection"), NotificationManager.IMPORTANCE_MIN),
            blockedChannel,
            finishedChannel,
            NotificationChannel(FILES, label("files", "Files from agents"), NotificationManager.IMPORTANCE_HIGH),
        ))
    }

    @Suppress("DEPRECATION")
    fun statusNotification(): Notification = builder(STATUS)
        .setContentTitle(status?.first ?: "Herdr Mobile")
        .setContentText(status?.second)
        // A line per machine, shown when expanded.
        .setStyle(Notification.BigTextStyle().bigText(status?.second))
        .setOngoing(true)
        .setContentIntent(openIntent(STATUS_ID, null, null))
        .addAction(Notification.Action.Builder(0, label("disconnect", "Disconnect"), PendingIntent.getService(this, 0,
            Intent(this, StatusService::class.java).setAction(DISCONNECT),
            if (Build.VERSION.SDK_INT >= 23) PendingIntent.FLAG_IMMUTABLE else 0)).build())
        .build()

    /**
     * Opens a downloaded file (in the cache's deliveries folder, which [FileProvider] shares) with the app
     * for [mime]: an APK opens the system installer, which asks once to allow installs from this app.
     */
    private fun openFile(path: String, mime: String, result: MethodChannel.Result) {
        val activity = activity ?: return result.error("open", "The app isn't on screen", null)
        val uri = FileProvider.getUriForFile(this, "$packageName.files", File(path))
        val intent = Intent(Intent.ACTION_VIEW).setDataAndType(uri, mime).addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        try {
            activity.startActivity(intent)
            result.success(null)
        } catch (e: ActivityNotFoundException) {
            result.error("open", "No app on this phone opens $mime", null)
        }
    }

    /**
     * Shares a downloaded file (in the cache's deliveries folder, which [FileProvider] shares) with
     * another app via the system share sheet.
     */
    private fun shareFile(path: String, mime: String, result: MethodChannel.Result) {
        val activity = activity ?: return result.error("share", "The app isn't on screen", null)
        val uri = FileProvider.getUriForFile(this, "$packageName.files", File(path))
        val intent = Intent(Intent.ACTION_SEND)
            .setType(mime)
            .putExtra(Intent.EXTRA_STREAM, uri)
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        try {
            activity.startActivity(Intent.createChooser(intent, null))
            result.success(null)
        } catch (e: ActivityNotFoundException) {
            result.error("share", "No app on this phone accepts $mime", null)
        }
    }

    /** Shares [text] with another app via the system share sheet. */
    private fun shareText(text: String, result: MethodChannel.Result) {
        val activity = activity ?: return result.error("share", "The app isn't on screen", null)
        val intent = Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_TEXT, text)
        try {
            activity.startActivity(Intent.createChooser(intent, null))
            result.success(null)
        } catch (e: Exception) {
            result.error("share", e.message, null)
        }
    }

    /** Opens [url] in the system browser. */
    private fun openUrl(url: String, result: MethodChannel.Result) {
        val activity = activity ?: return result.error("openUrl", "The app isn't on screen", null)
        try {
            activity.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url)))
            result.success(null)
        } catch (e: ActivityNotFoundException) {
            result.error("openUrl", "No app on this phone opens this link", null)
        } catch (e: Exception) {
            result.error("openUrl", e.message, null)
        }
    }

    /**
     * One alert per [key] (machine/pane, or machine/delivery/id): a newer one replaces it. Tapping opens that
     * pane. [place] goes in the header, and the agent's logo is the large icon, the only one shown on the
     * collapsed row. A file an agent sent ([delivery]) has a button, [action], that opens it too. With [reply]
     * it can be answered in place. An [update] changes one still showing, without a sound. A lock screen that
     * hides what's sensitive shows only [title].
     */
    @Suppress("DEPRECATION")
    private fun alert(key: String, title: String, text: String, place: String, machine: String, pane: String,
                      urgent: Boolean, iconBytes: ByteArray?, delivery: String?, action: String?,
                      reply: Boolean, update: Boolean, speak: String? = null) {
        val id = key.hashCode()
        if (update && nm.activeNotifications.none { it.id == id }) {
            alerts.remove(key)
            return
        }
        val channel = if (delivery != null) FILES else if (urgent) BLOCKED else FINISHED
        val b = builder(channel)
            .setContentTitle(title)
            .setContentText(text.ifEmpty { null })
            .setStyle(Notification.BigTextStyle().bigText(text.ifEmpty { null }))
            .setOnlyAlertOnce(update)
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .setPublicVersion(builder(channel).setContentTitle(title).build())
            .setSubText(place)
            .setLargeIcon(iconBytes?.let { BitmapFactory.decodeByteArray(it, 0, it.size) })
            .setAutoCancel(true)
            .setCategory(Notification.CATEGORY_MESSAGE)
            .setContentIntent(openIntent(id, machine, pane))
        if (delivery != null && action != null) {
            b.addAction(Notification.Action.Builder(0, action, openIntent(id + 1, machine, pane, delivery)).build())
        }
        if (reply) {
            // Mutable, for Android to put the text in it.
            val send = PendingIntent.getService(this, id, Intent(this, StatusService::class.java).setAction(REPLY)
                .putExtra("machine", machine).putExtra("pane", pane),
                PendingIntent.FLAG_UPDATE_CURRENT or (if (Build.VERSION.SDK_INT >= 31) PendingIntent.FLAG_MUTABLE else 0))
            b.addAction(Notification.Action.Builder(0, label("reply", "Reply"), send)
                .addRemoteInput(RemoteInput.Builder(REPLY).setLabel(label("message", "Message")).build())
                // An agent runs commands: not from a locked phone.
                .apply { if (Build.VERSION.SDK_INT >= 31) setAuthenticationRequired(true) }
                .build())
        }
        if (speak != null) {
            alerts[key] = AlertRecord(key, title, text, place, machine, pane, urgent, iconBytes, delivery, action, reply, speak)
            val reading = speech?.first == key
            val intent = Intent(this, StatusService::class.java).setAction(if (reading) STOP_SPEAKING else SPEAK)
            if (!reading) intent.putExtra("key", key)
            val immutable = if (Build.VERSION.SDK_INT >= 23) PendingIntent.FLAG_IMMUTABLE else 0
            val speakIntent = PendingIntent.getService(this, id + 2, intent, PendingIntent.FLAG_UPDATE_CURRENT or immutable)
            b.addAction(Notification.Action.Builder(0, if (reading) label("stop", "Stop reading") else label("read", "Read aloud"), speakIntent).build())
        } else {
            alerts.remove(key)
        }
        nm.notify(id, b.build())
    }

    /** Plays the alert sound without posting a notification banner, respecting ringer mode, DND, and channel settings. */
    private fun playSound(urgent: Boolean) {
        if (audio?.ringerMode != AudioManager.RINGER_MODE_NORMAL) return
        if (Build.VERSION.SDK_INT >= 23 && nm.currentInterruptionFilter != NotificationManager.INTERRUPTION_FILTER_ALL) return
        if (Build.VERSION.SDK_INT >= 26) {
            val ch = nm.getNotificationChannel(if (urgent) BLOCKED else FINISHED)
            if (ch != null && (ch.importance == NotificationManager.IMPORTANCE_NONE || ch.sound == null)) return
        }
        val res = if (urgent) R.raw.herdr_blocked else R.raw.herdr_done
        val uri = Uri.parse("${ContentResolver.SCHEME_ANDROID_RESOURCE}://$packageName/$res")
        val ringtone = RingtoneManager.getRingtone(this, uri) ?: return
        ringtone.audioAttributes = AudioAttributes.Builder()
            .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
            .setUsage(AudioAttributes.USAGE_NOTIFICATION)
            .build()
        ringtone.play()
    }

    @Suppress("DEPRECATION")
    private fun builder(channel: String): Notification.Builder =
        (if (Build.VERSION.SDK_INT >= 26) Notification.Builder(this, channel) else Notification.Builder(this)
            .setPriority(when (channel) {
                BLOCKED, FINISHED, FILES -> Notification.PRIORITY_HIGH
                STATUS -> Notification.PRIORITY_MIN
                else -> Notification.PRIORITY_DEFAULT
            }))
            .setSmallIcon(R.drawable.ic_notification)

    private fun openIntent(code: Int, machine: String?, pane: String?, delivery: String? = null): PendingIntent {
        val intent = Intent(this, MainActivity::class.java)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        if (machine != null) intent.putExtra("machine", machine).putExtra("pane", pane).putExtra("delivery", delivery)
        val immutable = if (Build.VERSION.SDK_INT >= 23) PendingIntent.FLAG_IMMUTABLE else 0
        return PendingIntent.getActivity(this, code, intent, PendingIntent.FLAG_UPDATE_CURRENT or immutable)
    }

    /** Hands a tapped alert's pane (and file to open) to Dart, holding it until Dart has started listening. */
    fun open(machine: String, pane: String, delivery: String?) {
        pendingOpen = mapOf("machine" to machine, "pane" to pane, "delivery" to delivery)
        flushOpen()
    }

    private fun flushOpen() {
        val open = pendingOpen ?: return
        if (!dartReady) return
        pendingOpen = null
        channel.invokeMethod("open", open)
    }

    private var pendingShared: (() -> Unit)? = null

    /** Hands a file shared to the app (null: none to read) to Dart, holding it until Dart has started listening. */
    fun shared(file: Map<String, Any>?) {
        pendingShared = { channel.invokeMethod("shared", file) }
        flushShared()
    }

    private fun flushShared() {
        val send = pendingShared ?: return
        if (!dartReady) return
        pendingShared = null
        send()
    }

    private val pendingReplies = mutableListOf<Map<String, String?>>()

    /** Hands what was typed in an alert's Reply to Dart, holding it until Dart has started listening. */
    fun reply(intent: Intent) {
        val text = RemoteInput.getResultsFromIntent(intent)?.getCharSequence(REPLY)?.toString()
        if (text.isNullOrBlank()) return
        pendingReplies += mapOf("machine" to intent.getStringExtra("machine"), "pane" to intent.getStringExtra("pane"),
            "text" to text)
        flushReplies()
    }

    private fun flushReplies() {
        if (!dartReady) return
        pendingReplies.forEach { channel.invokeMethod("reply", it) }
        pendingReplies.clear()
    }

    /** Asks for the notification permission, then (from MainActivity) for leave to run in the background. */
    fun askPermissions() {
        val activity = activity ?: run { askPending = true; return }
        askPending = false
        if (Build.VERSION.SDK_INT >= 33 &&
            activity.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
            activity.requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 0)
        } else {
            askBattery()
        }
    }

    /** Without this exemption Doze cuts the bridge connection while the phone sleeps. */
    fun askBattery() {
        if (Build.VERSION.SDK_INT < 23) return
        if (getSystemService(PowerManager::class.java)?.isIgnoringBatteryOptimizations(packageName) == true) return
        try {
            activity?.startActivity(Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS, Uri.parse("package:$packageName")))
        } catch (_: Exception) {}
    }

    /** Opens the system notification settings for this application. */
    fun openNotificationSettings() {
        val target = activity ?: this
        val intent = if (Build.VERSION.SDK_INT >= 26) {
            Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).apply {
                putExtra(Settings.EXTRA_APP_PACKAGE, packageName)
            }
        } else {
            Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:$packageName"))
        }
        intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        try {
            target.startActivity(intent)
        } catch (_: Exception) {}
    }

    fun isIgnoringBatteryOptimizations(): Boolean {
        if (Build.VERSION.SDK_INT < 23) return true
        return getSystemService(PowerManager::class.java)?.isIgnoringBatteryOptimizations(packageName) == true
    }

    companion object {
        const val PICK_FILE = 0x4846 // a request code
        const val ENGINE = "main"
        const val STATUS_ID = 1
        const val STATUS = "status"
        const val BLOCKED = "blocked_v3"
        const val FINISHED = "finished_v3"
        const val FILES = "files"
        const val DISCONNECT = "disconnect"
        const val REPLY = "reply"
        const val SPEAK = "speak"
        const val STOP_SPEAKING = "stop_speaking"
    }

    @android.annotation.SuppressLint("NewApi")
    private fun systemPalette() = intArrayOf(
        getColor(android.R.color.system_accent1_1000),
        getColor(android.R.color.system_accent1_900),
        getColor(android.R.color.system_accent1_800),
        getColor(android.R.color.system_accent1_700),
        getColor(android.R.color.system_accent1_600),
        getColor(android.R.color.system_accent1_500),
        getColor(android.R.color.system_accent1_400),
        getColor(android.R.color.system_accent1_300),
        getColor(android.R.color.system_accent1_200),
        getColor(android.R.color.system_accent1_100),
        getColor(android.R.color.system_accent1_50),
        getColor(android.R.color.system_accent1_10),
        getColor(android.R.color.system_accent1_0),
        getColor(android.R.color.system_accent2_1000),
        getColor(android.R.color.system_accent2_900),
        getColor(android.R.color.system_accent2_800),
        getColor(android.R.color.system_accent2_700),
        getColor(android.R.color.system_accent2_600),
        getColor(android.R.color.system_accent2_500),
        getColor(android.R.color.system_accent2_400),
        getColor(android.R.color.system_accent2_300),
        getColor(android.R.color.system_accent2_200),
        getColor(android.R.color.system_accent2_100),
        getColor(android.R.color.system_accent2_50),
        getColor(android.R.color.system_accent2_10),
        getColor(android.R.color.system_accent2_0),
        getColor(android.R.color.system_accent3_1000),
        getColor(android.R.color.system_accent3_900),
        getColor(android.R.color.system_accent3_800),
        getColor(android.R.color.system_accent3_700),
        getColor(android.R.color.system_accent3_600),
        getColor(android.R.color.system_accent3_500),
        getColor(android.R.color.system_accent3_400),
        getColor(android.R.color.system_accent3_300),
        getColor(android.R.color.system_accent3_200),
        getColor(android.R.color.system_accent3_100),
        getColor(android.R.color.system_accent3_50),
        getColor(android.R.color.system_accent3_10),
        getColor(android.R.color.system_accent3_0),
        getColor(android.R.color.system_neutral1_1000),
        getColor(android.R.color.system_neutral1_900),
        getColor(android.R.color.system_neutral1_800),
        getColor(android.R.color.system_neutral1_700),
        getColor(android.R.color.system_neutral1_600),
        getColor(android.R.color.system_neutral1_500),
        getColor(android.R.color.system_neutral1_400),
        getColor(android.R.color.system_neutral1_300),
        getColor(android.R.color.system_neutral1_200),
        getColor(android.R.color.system_neutral1_100),
        getColor(android.R.color.system_neutral1_50),
        getColor(android.R.color.system_neutral1_10),
        getColor(android.R.color.system_neutral1_0),
        getColor(android.R.color.system_neutral2_1000),
        getColor(android.R.color.system_neutral2_900),
        getColor(android.R.color.system_neutral2_800),
        getColor(android.R.color.system_neutral2_700),
        getColor(android.R.color.system_neutral2_600),
        getColor(android.R.color.system_neutral2_500),
        getColor(android.R.color.system_neutral2_400),
        getColor(android.R.color.system_neutral2_300),
        getColor(android.R.color.system_neutral2_200),
        getColor(android.R.color.system_neutral2_100),
        getColor(android.R.color.system_neutral2_50),
        getColor(android.R.color.system_neutral2_10),
        getColor(android.R.color.system_neutral2_0)
    )
}

/** Exists only to keep the process, and with it the Dart connection, alive in the background. */
class StatusService : Service() {
    private val app get() = application as HerdrApp

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        // Disconnecting every machine leaves Dart no status to show, so it stops this service.
        if (intent?.action == HerdrApp.DISCONNECT) {
            if (app.dartReady) app.channel.invokeMethod("disconnect", null)
            return START_STICKY
        }
        if (intent?.action == HerdrApp.REPLY) {
            app.reply(intent)
            return START_STICKY
        }
        if (intent?.action == HerdrApp.SPEAK) {
            intent.getStringExtra("key")?.let { app.speakAlert(it) }
            return START_STICKY
        }
        if (intent?.action == HerdrApp.STOP_SPEAKING) {
            app.stopAlertSpeech()
            return START_STICKY
        }
        try {
            val notification = app.statusNotification()
            if (Build.VERSION.SDK_INT >= 34) {
                startForeground(HerdrApp.STATUS_ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_REMOTE_MESSAGING)
            } else {
                startForeground(HerdrApp.STATUS_ID, notification)
            }
            app.serviceRunning = true
        } catch (e: Exception) {
            // A sticky restart from the background can be refused; Dart restarts it from the foreground.
            stopSelf()
        }
        return START_STICKY
    }

    override fun onDestroy() {
        app.serviceRunning = false
        super.onDestroy()
    }
}
