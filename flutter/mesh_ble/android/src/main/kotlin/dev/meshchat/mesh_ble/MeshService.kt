package dev.meshchat.mesh_ble

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder

/** Android stops Bluetooth work in apps that do not show a notice like this. */
internal class MeshService : Service() {
    private companion object {
        const val RUNNING = "mesh_running"
        const val MESSAGES = "mesh_messages"
    }

    private val notices by lazy { getSystemService(NotificationManager::class.java) }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        notices.createNotificationChannel(
            NotificationChannel(RUNNING, "Nearby messaging", NotificationManager.IMPORTANCE_LOW)
        )
        notices.createNotificationChannel(
            NotificationChannel(MESSAGES, "Messages", NotificationManager.IMPORTANCE_HIGH)
        )
        val notice = notice(RUNNING, "Nearby messaging is on")
        if (Build.VERSION.SDK_INT >= 29) {
            startForeground(1, notice, ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE)
        } else {
            startForeground(1, notice)
        }
        val core = MeshCore.get(this)
        // No text: a locked screen would show it to anyone.
        core.onUnseen = { isHelp ->
            notices.notify(if (isHelp) 3 else 2, notice(MESSAGES, if (isHelp) "Someone nearby calls for help" else "New message"))
        }
        // Android restarts the service without the app's screens.
        if (core.isSetUp) core.start("") { problem -> if (problem != null) stopSelf() }
        return START_STICKY
    }

    override fun onDestroy() {
        MeshCore.get(this).onUnseen = null
        super.onDestroy()
    }

    private fun notice(channel: String, text: String): Notification {
        val open = packageManager.getLaunchIntentForPackage(packageName)?.let {
            PendingIntent.getActivity(this, 0, it, PendingIntent.FLAG_IMMUTABLE)
        }
        return Notification.Builder(this, channel)
            .setSmallIcon(android.R.drawable.stat_sys_data_bluetooth)
            .setContentTitle(text)
            .setContentIntent(open)
            .setAutoCancel(channel == MESSAGES)
            .setOngoing(channel == RUNNING)
            .build()
    }
}
