package cc.lovelinuxalot.familygram

import androidx.media3.common.util.UnstableApi
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine

// FLAG_SECURE is set for every activity in FamilygramApplication.
// FragmentActivity is required by local_auth for the biometric/PIN prompt.
@UnstableApi
class MainActivity : FlutterFragmentActivity() {
    private var videoTools: VideoTools? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        videoTools = VideoTools(applicationContext, flutterEngine.dartExecutor.binaryMessenger)
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        videoTools?.dispose()
        videoTools = null
        super.cleanUpFlutterEngine(flutterEngine)
    }
}
