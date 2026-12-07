package com.histalabs.mymausbot

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.KeyguardManager
import android.app.RemoteInput
import android.content.Context
import android.content.Intent
import android.content.pm.ApplicationInfo
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.PorterDuff
import android.graphics.PorterDuffXfermode
import android.graphics.Rect
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodChannel
import java.util.UUID

class MainActivity : FlutterActivity() {
    companion object {
        const val NOTIFICATIONS = "mymaus/notifications"
        const val CHANNEL = "mymaus.chat"
        private const val REQUEST_CHANNEL = "mymaus.request"
        private const val ROUTINE_CHANNEL = "mymaus.routine"
        private const val WORK_CHANNEL = "mymaus.work"
        private const val WORK_TAG = "mymaus.work/"
        private const val SAMPLE_TAG = "mymaus.sample/"
        const val OPEN_CHAT = "com.histalabs.mymausbot.OPEN_CHAT"
        /// The app icon's star yellow, for the notification icon's tint.
        val BRAND_COLOR = 0xFFF2B01E.toInt()
        const val NOTIFICATION_PERMISSION = 931
        val targetFields = listOf("origin", "thread", "bot", "group")
        private val replyFields = targetFields + listOf("id", "request", "messageId", "preview")
        private val answering = mutableMapOf<String, Any>()
        private var sharedEngine: FlutterEngine? = null
        private var attached = false

        fun releaseDetachedEngine(context: Context) {
            if (attached || ConnectionService.running) return
            val engine = sharedEngine ?: return
            sharedEngine = null
            publishWork(context, emptyList<Any>())
            engine.destroy()
        }

        private fun publish(context: Context, data: Map<*, *>) {
            val id = data["id"] as? String ?: return
            val origin = data["origin"] as? String ?: return
            val manager = context.getSystemService(NotificationManager::class.java)
            if (manager.areNotificationsEnabled()) showNotification(context, manager, data, "$origin/$id")
        }

        private fun publishWork(context: Context, notices: List<*>) {
            val manager = context.getSystemService(NotificationManager::class.java)
            val active = manager.activeNotifications
                .filter { it.tag?.startsWith(WORK_TAG) == true }
                .associateBy { it.tag }
            val desired = mutableSetOf<String>()
            if (manager.areNotificationsEnabled()) {
                for (item in notices) {
                    val data = item as? Map<*, *> ?: continue
                    val origin = data["origin"] as? String ?: continue
                    val thread = data["thread"] as? String ?: continue
                    val title = data["title"] as? String ?: continue
                    val status = data["status"] as? String ?: continue
                    val tag = WORK_TAG + UUID.nameUUIDFromBytes("$origin\n$thread".toByteArray())
                    desired.add(tag)
                    val current = active[tag]?.notification?.extras
                    if (current?.getCharSequence(Notification.EXTRA_TITLE) == title &&
                        current.getCharSequence(Notification.EXTRA_TEXT) == status) continue
                    showNotification(context, manager, data, tag, status)
                }
            }
            for (tag in active.keys) {
                if (tag !in desired) manager.cancel(tag, 0)
            }
        }

        private fun publishWorkSamples(context: Context, statuses: List<*>): Boolean {
            if ((context.applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE) == 0) return false
            val manager = context.getSystemService(NotificationManager::class.java)
            manager.activeNotifications.filter { it.tag?.startsWith(SAMPLE_TAG) == true }
                .forEach { manager.cancel(it.tag, it.id) }
            if (statuses.isEmpty()) return true
            if (!manager.areNotificationsEnabled()) return false
            for ((index, status) in statuses.take(5).filterIsInstance<String>().withIndex()) {
                showNotification(context, manager, mapOf("title" to context.getString(R.string.notice_sample)),
                    "$SAMPLE_TAG$index", status, opensChat = false)
            }
            return true
        }

        private fun showNotification(
            context: Context, manager: NotificationManager, data: Map<*, *>, tag: String,
            status: String? = null, opensChat: Boolean = true, timeoutMillis: Long? = null
        ) {
            val title = data["title"] as? String ?: return
            val kind = if (status != null) "work" else data["channel"] as? String ?: "chat"
            val (channelId, channelName, importance) = when (kind) {
                "work" -> Triple(WORK_CHANNEL, context.getString(R.string.channel_work), NotificationManager.IMPORTANCE_LOW)
                "request" -> Triple(REQUEST_CHANNEL, context.getString(R.string.channel_request), NotificationManager.IMPORTANCE_DEFAULT)
                "routine" -> Triple(ROUTINE_CHANNEL, context.getString(R.string.channel_routine), NotificationManager.IMPORTANCE_DEFAULT)
                else -> Triple(CHANNEL, context.getString(R.string.channel_chat), NotificationManager.IMPORTANCE_DEFAULT)
            }
            @Suppress("DEPRECATION")
            val builder = if (Build.VERSION.SDK_INT >= 26) {
                if (manager.getNotificationChannel(channelId) == null) {
                    val previous = if (channelId == REQUEST_CHANNEL || channelId == ROUTINE_CHANNEL)
                        manager.getNotificationChannel(CHANNEL) else null
                    manager.createNotificationChannel(NotificationChannel(channelId, channelName, previous?.importance ?: importance).apply {
                        if (previous != null) {
                            setSound(previous.sound, previous.audioAttributes)
                            enableVibration(previous.shouldVibrate())
                        }
                    })
                }
                Notification.Builder(context, channelId)
            } else {
                Notification.Builder(context)
            }
            val sender = data["sender"] as? String
            val body = data["body"] as? String
            if (sender != null) builder.setSubText(sender)
            (data["avatar"] as? ByteArray)?.let(::roundAvatar)?.let { builder.setLargeIcon(it) }
            if (body != null) builder.setContentText(body).setStyle(Notification.BigTextStyle().bigText(body))
            if (status != null) builder.setContentText(status).setOngoing(true)
            if (opensChat) {
                val launch = Intent(context, MainActivity::class.java).apply {
                    action = OPEN_CHAT
                    this.data = Uri.Builder().scheme("mymaus-notice").authority("chat")
                        .appendPath(UUID.nameUUIDFromBytes(tag.toByteArray()).toString()).build()
                    addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP)
                    targetFields.forEach { key -> (data[key] as? String)?.let { putExtra(key, it) } }
                }
                val open = PendingIntent.getActivity(
                    context, tag.hashCode(), launch, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
                )
                builder.setContentIntent(open)
                if (data["review"] == true) builder.addAction(Notification.Action.Builder(
                    android.R.drawable.ic_dialog_info, context.getString(R.string.notice_review), open
                ).build())
                val reply = data["reply"] as? Map<*, *>
                if (reply != null) setInlineReply(context, builder, data, reply, tag)
            }
            if (timeoutMillis != null && Build.VERSION.SDK_INT >= 26) builder.setTimeoutAfter(timeoutMillis)
            @Suppress("DEPRECATION")
            val publicBuilder = if (Build.VERSION.SDK_INT >= 26) Notification.Builder(context, channelId)
                else Notification.Builder(context)
            manager.notify(tag, 0, builder
                .setSmallIcon(R.drawable.mymaus_status_icon)
                .setColor(BRAND_COLOR)
                .setContentTitle(title)
                .setCategory(when (kind) {
                    "request" -> Notification.CATEGORY_REMINDER
                    "routine", "work" -> Notification.CATEGORY_STATUS
                    else -> Notification.CATEGORY_MESSAGE
                })
                .setVisibility(Notification.VISIBILITY_PRIVATE)
                .setPublicVersion(publicBuilder
                    .setSmallIcon(R.drawable.mymaus_status_icon)
                    .setContentTitle("MyMausApp")
                    .setContentText(context.getString(R.string.notice_hidden))
                    .build())
                .setOnlyAlertOnce(true)
                .setAutoCancel(status == null)
                .build())
        }

        /// The bot's picture cut to a circle, small enough for a notification.
        private fun roundAvatar(bytes: ByteArray): Bitmap? {
            val source = BitmapFactory.decodeByteArray(bytes, 0, bytes.size) ?: return null
            val size = 192
            val side = minOf(source.width, source.height)
            val crop = Rect((source.width - side) / 2, (source.height - side) / 2,
                (source.width + side) / 2, (source.height + side) / 2)
            val out = Bitmap.createBitmap(size, size, Bitmap.Config.ARGB_8888)
            val canvas = Canvas(out)
            val paint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG)
            canvas.drawCircle(size / 2f, size / 2f, size / 2f, paint)
            paint.xfermode = PorterDuffXfermode(PorterDuff.Mode.SRC_IN)
            canvas.drawBitmap(source, crop, Rect(0, 0, size, size), paint)
            source.recycle()
            return out
        }

        private fun setInlineReply(
            context: Context, builder: Notification.Builder, data: Map<*, *>, reply: Map<*, *>, tag: String
        ) {
            val preview = reply["preview"] as? String ?: return
            val intent = Intent(context, NotificationAnswerReceiver::class.java).apply {
                action = NotificationAnswerReceiver.ACTION
                this.data = Uri.Builder().scheme("mymaus-notice").authority("answer")
                    .appendPath(UUID.nameUUIDFromBytes(tag.toByteArray()).toString()).build()
                replyFields.forEach { key -> ((reply[key] ?: data[key]) as? String)?.let { putExtra(key, it) } }
            }
            val pending = PendingIntent.getBroadcast(context, 0, intent, PendingIntent.FLAG_UPDATE_CURRENT or
                if (Build.VERSION.SDK_INT >= 31) PendingIntent.FLAG_MUTABLE else 0)
            val action = Notification.Action.Builder(android.R.drawable.ic_menu_send, context.getString(R.string.notice_answer), pending)
                .addRemoteInput(RemoteInput.Builder(NotificationAnswerReceiver.TEXT).setLabel(context.getString(R.string.notice_answer_hint)).build())
                .setAllowGeneratedReplies(false)
            if (Build.VERSION.SDK_INT >= 31) action.setAuthenticationRequired(true)
            builder.setContentText(preview).addAction(action.build())
        }

        fun answerNotification(context: Context, intent: Intent, answer: String, done: () -> Unit) {
            val target = replyFields.mapNotNull { key -> intent.getStringExtra(key)?.let { key to it } }.toMap()
            val id = target["id"]
            val origin = target["origin"]
            if (id == null || origin == null || target["request"] == null || target["thread"] == null) {
                done()
                return
            }
            val tag = "$origin/$id"
            if (answering.containsKey(tag)) {
                done()
                return
            }
            val operation = Any()
            answering[tag] = operation
            val channelEngine = sharedEngine
            val handler = Handler(Looper.getMainLooper())
            fun complete(success: Boolean) {
                if (answering[tag] !== operation) return
                answering.remove(tag)
                try {
                    val manager = context.getSystemService(NotificationManager::class.java)
                    if (success && manager.areNotificationsEnabled()) showNotification(context, manager,
                        target + ("title" to context.getString(R.string.notice_answer_sent)), tag, timeoutMillis = 3500L)
                    else if (success) manager.cancel(tag, 0)
                    else if (manager.areNotificationsEnabled()) showNotification(context, manager,
                        target + ("title" to context.getString(R.string.notice_answer_failed)), tag)
                } finally {
                    done()
                }
            }
            if (channelEngine == null || context.getSystemService(KeyguardManager::class.java).isDeviceLocked) {
                complete(false)
                return
            }
            val deadline = Runnable { complete(false) }
            handler.postDelayed(deadline, 9000)
            MethodChannel(channelEngine.dartExecutor.binaryMessenger, NOTIFICATIONS).invokeMethod(
                "answer", target + ("answer" to answer), object : MethodChannel.Result {
                    override fun success(result: Any?) { handler.removeCallbacks(deadline); complete(result == true) }
                    override fun error(code: String, message: String?, details: Any?) { handler.removeCallbacks(deadline); complete(false) }
                    override fun notImplemented() { handler.removeCallbacks(deadline); complete(false) }
                }
            )
        }
    }

    private val manager: NotificationManager
        get() = getSystemService(NotificationManager::class.java)
    private var channel: MethodChannel? = null
    private var permissionRequest: MethodChannel.Result? = null
    private var dartReady = false
    private val geminiAudio by lazy { GeminiAudio(this) }

    override fun provideFlutterEngine(context: Context): FlutterEngine {
        val existing = sharedEngine
        attached = true
        if (existing != null) {
            dartReady = true
            return existing
        }
        return FlutterEngine(context.applicationContext).also { sharedEngine = it }
    }

    override fun shouldDestroyEngineWithHost(): Boolean = false

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        DocumentPages.register(flutterEngine, applicationContext)
        ClipboardImages.register(flutterEngine, applicationContext)
        SavedFiles.register(flutterEngine, applicationContext)
        HomeStatusWidget.register(flutterEngine, applicationContext)
        Haptics.register(flutterEngine, applicationContext)
        geminiAudio.register(flutterEngine)
        AppLocale.register(flutterEngine, applicationContext)
        AppUpdates.register(flutterEngine, applicationContext)
        channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, NOTIFICATIONS)
        channel?.setMethodCallHandler { call, result ->
            when (call.method) {
                "enabled" -> result.success(manager.areNotificationsEnabled())
                "request" -> {
                    if (Build.VERSION.SDK_INT >= 33 &&
                        checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED &&
                        permissionRequest == null
                    ) {
                        permissionRequest = result
                        requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), NOTIFICATION_PERMISSION)
                    } else {
                        result.success(manager.areNotificationsEnabled())
                    }
                }
                "openSettings" -> {
                    val destination = if (Build.VERSION.SDK_INT >= 26) {
                        Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                            .putExtra(Settings.EXTRA_APP_PACKAGE, packageName)
                    } else {
                        Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", packageName, null))
                    }
                    try {
                        startActivity(destination)
                        result.success(true)
                    } catch (_: RuntimeException) {
                        result.success(false)
                    }
                }
                "show" -> {
                    val arguments = call.arguments as? Map<*, *>
                    if (arguments != null) publish(applicationContext, arguments)
                    result.success(null)
                }
                "syncWork" -> {
                    (call.arguments as? List<*>)?.let { publishWork(applicationContext, it) }
                    result.success(null)
                }
                "workSamples" -> result.success(publishWorkSamples(applicationContext, call.arguments as? List<*> ?: emptyList<Any>()))
                "keepConnected" -> {
                    val service = Intent(this, ConnectionService::class.java)
                    val enable = call.arguments == true
                    try {
                        if (!enable) stopService(service)
                        else if (Build.VERSION.SDK_INT >= 26) startForegroundService(service)
                        else startService(service)
                        result.success(true)
                    } catch (_: RuntimeException) {
                        result.success(false)
                    }
                }
                "takeInitial" -> {
                    dartReady = true
                    result.success(takeTarget(intent))
                }
                else -> result.notImplemented()
            }
        }
        if (!flutterEngine.dartExecutor.isExecutingDart) {
            flutterEngine.dartExecutor.executeDartEntrypoint(DartExecutor.DartEntrypoint.createDefault())
        }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        geminiAudio.close()
        val app = applicationContext
        channel?.setMethodCallHandler { call, result ->
            when (call.method) {
                "show" -> {
                    (call.arguments as? Map<*, *>)?.let { publish(app, it) }
                    result.success(null)
                }
                "syncWork" -> {
                    (call.arguments as? List<*>)?.let { publishWork(app, it) }
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
        channel = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun onDestroy() {
        publishWorkSamples(applicationContext, emptyList<Any>())
        super.onDestroy()
        attached = false
        releaseDetachedEngine(applicationContext)
    }

    override fun onResume() {
        super.onResume()
        AppUpdates.resumed(this)
    }

    override fun onPause() {
        AppUpdates.paused(this)
        super.onPause()
    }

    override fun onPostResume() {
        super.onPostResume()
        if (dartReady) takeTarget(intent)?.let { channel?.invokeMethod("open", it) }
    }

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        // The widget keeps the words it was drawn with until it is drawn again.
        HomeStatusWidget.refresh(applicationContext)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        if (dartReady) takeTarget(intent)?.let { channel?.invokeMethod("open", it) }
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == GeminiAudio.MIC_PERMISSION) geminiAudio.permissionResult()
        if (requestCode == NOTIFICATION_PERMISSION) {
            permissionRequest?.success(manager.areNotificationsEnabled())
            permissionRequest = null
        }
    }

    private fun takeTarget(intent: Intent): Map<String, String>? {
        val target = when (intent.action) {
            OPEN_CHAT -> (targetFields + "widgetOpen").mapNotNull { key ->
                intent.getStringExtra(key)?.let { key to it }
            }.toMap()
            HomeStatusWidget.CONFIGURE -> {
                val id = intent.getIntExtra(HomeStatusWidget.WIDGET_ID, -1)
                if (HomeStatusWidget.installed(applicationContext, id)) mapOf(HomeStatusWidget.WIDGET_ID to id.toString())
                else emptyMap()
            }
            HomeStatusWidget.OPEN_HOME -> mapOf("widgetHome" to "1")
            else -> return null
        }
        intent.action = Intent.ACTION_MAIN
        if (intent.data?.scheme == "mymaus-notice") intent.data = null
        (targetFields + listOf("widgetOpen", HomeStatusWidget.WIDGET_ID)).forEach(intent::removeExtra)
        return target.takeIf { it.isNotEmpty() }
    }

}
