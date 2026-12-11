package net.jamespate.winnow

import android.content.Context
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterEngineCache
import io.flutter.embedding.engine.dart.DartExecutor

class MainActivity : FlutterActivity() {
    // One engine for the app's life, not the window's: closing Winnow from recents while it uploads (the upload
    // notification's foreground service keeps the app running) leaves the upload going, and opening Winnow again
    // shows the same state. Without an upload the app is stopped as usual when Android needs the memory.
    override fun provideFlutterEngine(context: Context): FlutterEngine {
        FlutterEngineCache.getInstance().get(ENGINE)?.let { return it }
        val engine = FlutterEngine(context.applicationContext)
        engine.dartExecutor.executeDartEntrypoint(DartExecutor.DartEntrypoint.createDefault())
        FlutterEngineCache.getInstance().put(ENGINE, engine)
        return engine
    }

    override fun shouldDestroyEngineWithHost() = false

    companion object {
        private const val ENGINE = "main"
    }
}
