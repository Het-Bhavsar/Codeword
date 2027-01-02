package dev.meshchat.mesh_ble

import android.Manifest
import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.PluginRegistry
import java.io.ByteArrayOutputStream
import kotlin.concurrent.thread

/** Connects Dart to [MeshCore]. Holds no state that outlives the screens. */
class MeshBlePlugin :
    FlutterPlugin, ActivityAware, MethodChannel.MethodCallHandler, EventChannel.StreamHandler,
    PluginRegistry.RequestPermissionsResultListener, PluginRegistry.ActivityResultListener {
    private companion object {
        const val REQUEST = 0x6D65
        const val EXPORT = 0x6D66
        const val IMPORT = 0x6D67
        const val BACKUP_BYTES = 4 * 1024 * 1024
    }

    private lateinit var context: Context
    private lateinit var methods: MethodChannel
    private lateinit var events: EventChannel
    private var activity: ActivityPluginBinding? = null
    private var asking: MethodChannel.Result? = null
    private var picking: MethodChannel.Result? = null

    override fun onAttachedToEngine(b: FlutterPlugin.FlutterPluginBinding) {
        context = b.applicationContext
        methods = MethodChannel(b.binaryMessenger, "mesh_ble").also { it.setMethodCallHandler(this) }
        events = EventChannel(b.binaryMessenger, "mesh_ble/events").also { it.setStreamHandler(this) }
    }

    override fun onDetachedFromEngine(b: FlutterPlugin.FlutterPluginBinding) {
        methods.setMethodCallHandler(null)
        events.setStreamHandler(null)
        MeshCore.get(context).onEvent = null
    }

    override fun onListen(arguments: Any?, sink: EventChannel.EventSink) {
        MeshCore.get(context).onEvent = { sink.success(it) }
    }

    override fun onCancel(arguments: Any?) {
        MeshCore.get(context).onEvent = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        val core = MeshCore.get(context)
        when (call.method) {
            "askPermissions" -> ask(result)
            "isSetUp" -> result.success(core.isSetUp)
            "start" -> {
                if (required().any { !granted(it) }) return result.error("NoPermission", null, null)
                core.start(call.arguments as? String ?: "") { problem ->
                    if (problem == null) {
                        context.startForegroundService(Intent(context, MeshService::class.java))
                        result.success(null)
                    } else {
                        result.error(problem, null, null)
                    }
                }
            }
            "stop" -> {
                context.stopService(Intent(context, MeshService::class.java))
                core.stop()
                result.success(null)
            }
            "command" -> core.command(call.arguments as String) { result.success(it) }
            "sendFile" -> {
                val (json, file) = call.arguments as List<*>
                core.sendFile(json as String, file as ByteArray) { result.success(it) }
            }
            "writeOut" -> {
                val (json, note) = call.arguments as List<*>
                val main = Handler(Looper.getMainLooper())
                thread {
                    val text = MeshNode.writeOut(json as String, note as ByteArray)
                    main.post { result.success(text) }
                }
            }
            "openFile" -> core.openFile((call.arguments as Number).toLong()) { result.success(it) }
            "deleteFile" -> {
                core.deleteFile((call.arguments as Number).toLong())
                result.success(null)
            }
            // The app keeps running here, so nobody has to wake it.
            "wakes" -> result.success(null)
            "stayAwake" -> {
                val flag = android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON
                activity?.activity?.window?.run { if (call.arguments == true) addFlags(flag) else clearFlags(flag) }
                result.success(null)
            }
            "biometrics" -> result.success(
                if (Biometric.available(context)) listOf("", core.biometricFile.exists()) else null
            )
            "saveBiometric", "biometricPin" -> {
                val screen = activity?.activity
                val a = call.arguments as List<*>
                if (Build.VERSION.SDK_INT < 30 || screen == null || !Biometric.available(context)) {
                    return result.error("Unavailable", null, null)
                }
                val b = Biometric(screen, core.biometricFile)
                // Android can report both an error and the button that caused it.
                var answered = false
                val answer = { value: String?, problem: String? ->
                    if (!answered) {
                        answered = true
                        if (problem == null) result.success(value) else result.error(problem, null, null)
                    }
                }
                if (call.method == "saveBiometric") {
                    b.save(a[2] as String, a[0] as String, a[1] as String) { answer(null, it) }
                } else {
                    b.read(a[0] as String, a[1] as String, answer)
                }
            }
            "clearBiometric" -> {
                Biometric.clear(core.biometricFile)
                result.success(null)
            }
            "hasBackup" -> result.success(core.hasBackup)
            "recover" -> {
                val (words, file) = call.arguments as List<*>
                core.recover(words as String, file as ByteArray?) { problem ->
                    if (problem == null) result.success(null) else result.error(problem, null, null)
                }
            }
            "exportBackup" -> {
                if (!core.hasBackup) return result.error("NoBackup", null, null)
                pick(result, EXPORT, Intent(Intent.ACTION_CREATE_DOCUMENT).putExtra(Intent.EXTRA_TITLE, "account.meshbackup"))
            }
            "pickBackup" -> pick(result, IMPORT, Intent(Intent.ACTION_OPEN_DOCUMENT))
            "log" -> core.readLog { result.success(it) }
            else -> result.notImplemented()
        }
    }

    // ---- The recovery file ----

    private fun pick(result: MethodChannel.Result, request: Int, intent: Intent) {
        val screen = activity?.activity
        if (screen == null || picking != null) return result.error("CannotAsk", null, null)
        picking = result
        try {
            screen.startActivityForResult(intent.addCategory(Intent.CATEGORY_OPENABLE).setType("*/*"), request)
        } catch (_: ActivityNotFoundException) {
            picking = null
            result.error("CannotAsk", null, null)
        }
    }

    /** Exporting gives whether it was saved, and importing what was in the file or null. */
    override fun onActivityResult(request: Int, code: Int, data: Intent?): Boolean {
        if (request != EXPORT && request != IMPORT) return false
        val result = picking ?: return true
        picking = null
        val place = data?.data?.takeIf { code == Activity.RESULT_OK }
        if (place == null) {
            result.success(if (request == EXPORT) false else null)
            return true
        }
        val main = Handler(Looper.getMainLooper())
        // The place can be a cloud drive, so this can take a while.
        thread {
            val answer: Any? = try {
                if (request == EXPORT) {
                    val file = MeshCore.get(context).readBackup()!!
                    context.contentResolver.openOutputStream(place, "wt")!!.use { it.write(file) }
                    true
                } else {
                    context.contentResolver.openInputStream(place)!!.use { from ->
                        val out = ByteArrayOutputStream()
                        val part = ByteArray(16 * 1024)
                        var n = from.read(part)
                        while (n >= 0 && out.size() <= BACKUP_BYTES) {
                            out.write(part, 0, n)
                            n = from.read(part)
                        }
                        out.toByteArray()
                    }
                }
            } catch (_: Exception) {
                // File providers are other apps, and can fail in any way.
                main.post { result.error("StorageFailed", null, null) }
                return@thread
            }
            main.post { result.success(answer) }
        }
        return true
    }

    // ---- Permissions ----

    private fun required() = if (Build.VERSION.SDK_INT >= 31) {
        listOf(
            Manifest.permission.BLUETOOTH_SCAN,
            Manifest.permission.BLUETOOTH_ADVERTISE,
            Manifest.permission.BLUETOOTH_CONNECT,
        )
    } else {
        // Before Android 12, scanning for Bluetooth counted as using location.
        listOf(Manifest.permission.ACCESS_FINE_LOCATION)
    }

    private fun granted(p: String) = context.checkSelfPermission(p) == PackageManager.PERMISSION_GRANTED

    private fun ask(result: MethodChannel.Result) {
        val wanted = required() +
            if (Build.VERSION.SDK_INT >= 33) listOf(Manifest.permission.POST_NOTIFICATIONS) else emptyList()
        val missing = wanted.filter { !granted(it) }
        val screen: Activity? = activity?.activity
        when {
            missing.isEmpty() -> result.success(true)
            screen == null || asking != null -> result.error("CannotAsk", null, null)
            else -> {
                asking = result
                screen.requestPermissions(missing.toTypedArray(), REQUEST)
            }
        }
    }

    override fun onRequestPermissionsResult(code: Int, permissions: Array<out String>, results: IntArray): Boolean {
        if (code != REQUEST) return false
        // Notifications are optional, so only the Bluetooth ones decide.
        asking?.success(required().all { granted(it) })
        asking = null
        return true
    }

    override fun onAttachedToActivity(b: ActivityPluginBinding) {
        activity = b
        b.addRequestPermissionsResultListener(this)
        b.addActivityResultListener(this)
    }

    override fun onDetachedFromActivity() {
        activity?.removeRequestPermissionsResultListener(this)
        activity?.removeActivityResultListener(this)
        activity = null
        asking?.error("CannotAsk", null, null)
        asking = null
    }

    override fun onReattachedToActivityForConfigChanges(b: ActivityPluginBinding) = onAttachedToActivity(b)
    override fun onDetachedFromActivityForConfigChanges() = onDetachedFromActivity()
}
