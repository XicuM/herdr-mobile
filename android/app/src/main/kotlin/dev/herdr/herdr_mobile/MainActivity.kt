package dev.herdr.herdr_mobile

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.provider.OpenableColumns
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterEngineCache
import kotlin.concurrent.thread

/** Shows the engine [HerdrApp] owns, which outlives this activity. */
class MainActivity : FlutterActivity() {
    private val app get() = application as HerdrApp

    override fun provideFlutterEngine(context: Context): FlutterEngine? = FlutterEngineCache.getInstance().get(HerdrApp.ENGINE)

    override fun shouldDestroyEngineWithHost() = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        androidx.core.view.WindowCompat.setDecorFitsSystemWindows(window, false)
        @Suppress("DEPRECATION")
        window.clearFlags(android.view.WindowManager.LayoutParams.FLAG_TRANSLUCENT_STATUS)
        window.addFlags(android.view.WindowManager.LayoutParams.FLAG_DRAWS_SYSTEM_BAR_BACKGROUNDS)
        @Suppress("DEPRECATION")
        window.statusBarColor = android.graphics.Color.TRANSPARENT
        @Suppress("DEPRECATION")
        window.navigationBarColor = android.graphics.Color.TRANSPARENT
        if (android.os.Build.VERSION.SDK_INT >= 29) {
            window.isStatusBarContrastEnforced = false
            window.isNavigationBarContrastEnforced = false
        }
        if (android.os.Build.VERSION.SDK_INT >= 28) {
            window.attributes = window.attributes.apply {
                layoutInDisplayCutoutMode =
                    if (android.os.Build.VERSION.SDK_INT >= 30) {
                        android.view.WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_ALWAYS
                    } else {
                        android.view.WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES
                    }
            }
        }
        app.activity = this
        open(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        open(intent)
    }

    override fun onResume() {
        super.onResume()
        // Only what Dart asked for with no activity up. Asking whenever it isn't granted would never end: once
        // Android refuses by itself, its answer resumes this again.
        if (app.askPending) app.askPermissions()
    }

    override fun onDestroy() {
        if (app.activity === this) app.activity = null
        super.onDestroy()
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        app.askBattery()
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode != HerdrApp.PICK_FILE) return super.onActivityResult(requestCode, resultCode, data)
        if (resultCode != RESULT_OK || data == null) {
            app.picked { it.success(emptyList<Any>()) }
            return
        }
        val uris = mutableListOf<Uri>()
        val clip = data.clipData
        if (clip != null) {
            for (i in 0 until clip.itemCount) {
                clip.getItemAt(i)?.uri?.let { uris.add(it) }
            }
        } else {
            data.data?.let { uris.add(it) }
        }
        if (uris.isEmpty()) {
            app.picked { it.success(emptyList<Any>()) }
            return
        }
        thread {
            val files = uris.map { readUri(it) }
            val allNull = files.all { it == null }
            runOnUiThread {
                app.picked {
                    if (allNull) it.error("pick", "it could not be read", null)
                    else it.success(files)
                }
            }
        }
    }

    /**
     * Reads [uri]'s name and bytes synchronously, returning null when it can't.
     * Past 8 MB it reads one byte more, enough for Dart to refuse it.
     */
    private fun readUri(uri: Uri): Map<String, Any>? = try {
        val name = contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use {
            if (it.moveToFirst()) it.getString(0) else null
        }
        contentResolver.openInputStream(uri)?.use {
            mapOf("name" to (name ?: uri.lastPathSegment ?: "file"), "bytes" to it.readNBytesCompat(8 * 1024 * 1024 + 1))
        }
    } catch (e: Exception) { null }

    /**
     * Reads [uri]'s name and bytes for Dart, off the main thread since it may have to be downloaded, and
     * gives [done] null when it can't. Past 8 MB it reads one byte more, enough for Dart to refuse it.
     */
    private fun read(uri: Uri, done: (Map<String, Any>?) -> Unit) = thread {
        val file = readUri(uri)
        runOnUiThread { done(file) }
    }

    /**
     * A tapped alert carries the machine and pane to open, and its button a file an agent sent.
     * A file shared from another app goes to Dart to attach, or null when it shared none (a link, text).
     */
    private fun open(intent: Intent) {
        if (intent.action == Intent.ACTION_SEND) {
            @Suppress("DEPRECATION")
            val uri = intent.getParcelableExtra<Uri>(Intent.EXTRA_STREAM)
            intent.action = null // a recreated activity doesn't attach it again
            if (uri == null) app.shared(null) else read(uri) { app.shared(it) }
            return
        }
        val machine = intent.getStringExtra("machine") ?: return
        intent.removeExtra("machine")
        app.open(machine, intent.getStringExtra("pane") ?: return, intent.getStringExtra("delivery"))
    }
}

private fun java.io.InputStream.readNBytesCompat(max: Int): ByteArray {
    val out = java.io.ByteArrayOutputStream()
    val buf = ByteArray(64 * 1024)
    while (out.size() < max) {
        val n = read(buf, 0, minOf(buf.size, max - out.size()))
        if (n < 0) break
        out.write(buf, 0, n)
    }
    return out.toByteArray()
}
