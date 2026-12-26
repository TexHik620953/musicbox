package com.example.musicbox

import android.net.wifi.WifiManager
import android.os.Bundle
import android.view.View
import androidx.core.view.ViewCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : AudioServiceActivity() {
    private var multicast: WifiManager.MulticastLock? = null
    private var downloads: Downloads? = null
    private var keyboardVisible = false
    private val hideNavigation = Runnable {
        if (hasWindowFocus() && !keyboardVisible) {
            val controller = WindowCompat.getInsetsController(window, window.decorView)
            controller.systemBarsBehavior =
                WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
            controller.hide(WindowInsetsCompat.Type.navigationBars())
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // Observe the content parent so Flutter still receives the original insets.
        val content = findViewById<View>(android.R.id.content)
        ViewCompat.setOnApplyWindowInsetsListener(content) { _, insets ->
            val visible = insets.isVisible(WindowInsetsCompat.Type.ime())
            if (keyboardVisible != visible) {
                keyboardVisible = visible
                window.decorView.removeCallbacks(hideNavigation)
                // Android temporarily blocks immersive mode after the IME closes.
                if (!visible) window.decorView.postDelayed(hideNavigation, 1100L)
            }
            insets
        }
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        window.decorView.removeCallbacks(hideNavigation)
        if (hasFocus) window.decorView.post(hideNavigation)
    }

    override fun onDestroy() {
        window.decorView.removeCallbacks(hideNavigation)
        super.onDestroy()
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        downloads = Downloads(applicationContext, flutterEngine.dartExecutor.binaryMessenger)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "musicbox/lan")
            .setMethodCallHandler { call, result ->
                if (call.method != "listen") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                if (call.arguments == true && multicast == null) {
                    val wifi = applicationContext.getSystemService(WIFI_SERVICE) as WifiManager
                    multicast = wifi.createMulticastLock("musicbox:discovery").apply { acquire() }
                } else if (call.arguments == false) {
                    releaseLock()
                }
                result.success(null)
            }
    }

    private fun releaseLock() {
        multicast?.release()
        multicast = null
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        downloads?.close()
        downloads = null
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "musicbox/lan")
            .setMethodCallHandler(null)
        releaseLock()
        super.cleanUpFlutterEngine(flutterEngine)
    }
}
