package net.jamespate.winnow_native

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat

/**
 * Keeps Winnow running while it uploads (a "data sync" foreground service with a progress notification): without it
 * the phone freezes the app and cuts its network soon after it leaves the screen. The upload itself runs in Dart; this
 * only holds the app up and shows the progress. Cancel in the notification tells Dart to stop ([onCancel]).
 */
class UploadService : Service() {
    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_CANCEL) {
            onCancel?.invoke()
            stop()
            return START_NOT_STICKY
        }
        if (!starting && !running) { // hidden before it got here
            stopSelf()
            return START_NOT_STICKY
        }
        val type = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC else 0
        try {
            ServiceCompat.startForeground(this, ID, build(this), type)
            running = true
        } catch (e: Exception) {
            // Winnow left the screen before this ran (ForegroundServiceStartNotAllowedException) or the type isn't
            // allowed: no notification; the upload goes on as before, and the background task picks up if it stops.
            running = false
            stopSelf()
        } finally {
            starting = false
        }
        return START_NOT_STICKY
    }

    /** Android 15+: data sync gets 6 hours a day. Stop; the next sync (app or background task) carries on. */
    override fun onTimeout(startId: Int, fgsType: Int) = stop()

    private fun stop() {
        running = false
        ServiceCompat.stopForeground(this, ServiceCompat.STOP_FOREGROUND_REMOVE)
        stopSelf()
    }

    override fun onDestroy() {
        running = false
        super.onDestroy()
    }

    companion object {
        private const val ID = 7401
        private const val CHANNEL = "uploads"
        private const val ACTION_CANCEL = "net.jamespate.winnow_native.CANCEL_UPLOAD"

        @Volatile var running = false
        @Volatile private var starting = false
        var onCancel: (() -> Unit)? = null
        private var title = "Uploading"
        private var text = ""
        private var done = 0
        private var total = 0

        /** Starts the service, or updates its notification. False if Android won't start it (app not on screen). */
        fun show(context: Context, title: String, text: String, done: Int, total: Int): Boolean {
            this.title = title
            this.text = text
            this.done = done
            this.total = total
            if (running) {
                context.getSystemService(NotificationManager::class.java).notify(ID, build(context))
                return true
            }
            if (starting) return true
            // startService, not startForegroundService: Winnow is on screen when it asks, so a plain start is allowed,
            // and it has no deadline. startForegroundService kills the app if startForeground doesn't follow within
            // seconds, and the main thread (which Dart shares) can be busy that long during a big sync.
            return try {
                starting = true
                context.startService(Intent(context, UploadService::class.java))
                true
            } catch (e: Exception) {
                starting = false
                false // IllegalStateException: Winnow isn't on screen
            }
        }

        fun hide(context: Context) {
            if (!running && !starting) return
            running = false
            starting = false
            context.stopService(Intent(context, UploadService::class.java))
        }

        private fun build(context: Context): Notification {
            val nm = context.getSystemService(NotificationManager::class.java)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && nm.getNotificationChannel(CHANNEL) == null) {
                nm.createNotificationChannel(NotificationChannel(CHANNEL, "Uploads", NotificationManager.IMPORTANCE_LOW))
            }
            val open = context.packageManager.getLaunchIntentForPackage(context.packageName)?.let {
                PendingIntent.getActivity(context, 0, it, PendingIntent.FLAG_IMMUTABLE)
            }
            val cancel = PendingIntent.getService(
                context, 1, Intent(context, UploadService::class.java).setAction(ACTION_CANCEL),
                PendingIntent.FLAG_IMMUTABLE,
            )
            return NotificationCompat.Builder(context, CHANNEL)
                .setSmallIcon(android.R.drawable.stat_sys_upload)
                .setContentTitle(title)
                .setContentText(text)
                .setProgress(total, done, total == 0)
                .setOngoing(true)
                .setOnlyAlertOnce(true)
                .setSilent(true)
                .setContentIntent(open)
                .addAction(0, "Cancel", cancel)
                .setForegroundServiceBehavior(NotificationCompat.FOREGROUND_SERVICE_IMMEDIATE)
                .build()
        }
    }
}
