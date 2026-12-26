package com.gentleai.r1plus.android

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch

class DownloadService : Service() {
    companion object {
        const val CHANNEL_ID = "r1plus_downloads"
        const val NOTIFICATION_ID = 4101
        fun ensureChannel(context: Context) {
            if (Build.VERSION.SDK_INT >= 26) {
                val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
                if (nm.getNotificationChannel(CHANNEL_ID) == null) {
                    nm.createNotificationChannel(NotificationChannel(CHANNEL_ID, "Descargas R1-Plus", NotificationManager.IMPORTANCE_LOW).apply {
                        description = "Descargas de grabaciones desde la microSD del intercom"
                    })
                }
            }
        }
        fun enqueue(context: Context, item: RemoteItem) {
            ensureChannel(context)
            val intent = Intent(context, DownloadService::class.java).setAction("DOWNLOAD")
            ContextCompat.startForegroundService(context, intent)
        }
    }

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private var job: Job? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val notification = buildNotification("Preparando descarga…", 0, null)
        if (Build.VERSION.SDK_INT >= 29) {
            startForeground(NOTIFICATION_ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
        } else startForeground(NOTIFICATION_ID, notification)
        if (job?.isActive != true) {
            job = scope.launch {
                try {
                    while (true) {
                        val item = R1App.get().nextQueuedDownload() ?: break
                        notifyProgress(item, 0.0)
                        R1App.get().performDownload(item)
                    }
                } finally {
                    stopForeground(STOP_FOREGROUND_REMOVE)
                    stopSelf()
                }
            }
        }
        return START_NOT_STICKY
    }

    private fun notifyProgress(item: RemoteItem, progress: Double) {
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        nm.notify(NOTIFICATION_ID, buildNotification("Descargando ${item.name}", (progress * 100).toInt(), item))
    }

    private fun buildNotification(text: String, progress: Int, item: RemoteItem?): Notification {
        val builder = NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(android.R.drawable.stat_sys_download)
            .setContentTitle("R1-Plus")
            .setContentText(text)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
        if (item != null) builder.setProgress(100, progress.coerceIn(0, 100), false)
        else builder.setProgress(0, 0, true)
        return builder.build()
    }

    override fun onDestroy() {
        job?.cancel()
        scope.cancel()
        super.onDestroy()
    }
}
