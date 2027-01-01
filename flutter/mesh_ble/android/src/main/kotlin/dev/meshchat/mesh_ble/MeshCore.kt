package dev.meshchat.mesh_ble

import android.app.ActivityManager
import android.content.Context
import android.content.Intent
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.os.SystemClock
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.AtomicFile
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.IOException
import java.net.HttpURLConnection
import java.net.InetSocketAddress
import java.net.Proxy
import java.net.URL
import java.security.GeneralSecurityException
import java.security.KeyStore
import java.security.SecureRandom
import java.util.concurrent.Executors
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * The engine and the radio, running with or without Flutter's screens. There
 * is one per app process, and [MeshService] keeps that process alive.
 */
internal class MeshCore private constructor(private val context: Context) : MeshRadio.Listener {
    companion object {
        /** Where Orbot, the Tor app, listens. Without it, requests fail. */
        private val TOR = Proxy(Proxy.Type.SOCKS, InetSocketAddress("127.0.0.1", 9050))
        private const val TICK_MS = 5_000L
        private const val LOG_BYTES = 512 * 1024L
        private const val ANSWER_BYTES = 17 * 1024 * 1024

        /** The relay answers a wait only when there is news, 230 seconds at most. */
        private const val WAIT_MILLIS = 260_000

        @Volatile private var instance: MeshCore? = null

        fun get(context: Context): MeshCore =
            instance ?: synchronized(this) {
                instance ?: MeshCore(context.applicationContext).also { instance = it }
            }
    }

    private val handler = Handler(HandlerThread("mesh").apply { start() }.looper)
    private val main = Handler(Looper.getMainLooper())
    private val radio = MeshRadio(context, handler, this)
    private val folder = File(context.noBackupFilesDir, "mesh").apply { mkdirs() }
    // One is nearly always held by the open wait for news.
    private val web = Executors.newFixedThreadPool(5)
    private val log = File(folder, "log.txt")
    private var node: MeshNode? = null
    private var lastTick = 0L

    /** Flutter, while its screens are running. Called on the main thread. */
    @Volatile var onEvent: ((String) -> Unit)? = null

    /** Shown by [MeshService] when a message arrives and the app is not in front. */
    @Volatile var onUnseen: ((isHelp: Boolean) -> Unit)? = null

    val isSetUp: Boolean get() = stored("state").baseFile.exists()

    /** The PIN, locked by face or fingerprint. Goes with everything else in a wipe. */
    val biometricFile: File get() = File(folder, "biometric")

    /**
     * The account, sealed with the recovery key. Outside [folder], because the
     * phone's own backup may take this file and nothing else.
     */
    private val backup = AtomicFile(File(File(context.filesDir, "backup").apply { mkdirs() }, "account.meshbackup"))

    /** Also true on a new phone, if the old one's backup was put back. */
    val hasBackup: Boolean get() = backup.baseFile.exists()

    fun readBackup(): ByteArray? = try {
        backup.readFully()
    } catch (_: IOException) {
        null
    }

    private fun stored(name: String) = AtomicFile(File(folder, name))

    /** [done] gets null if it worked, otherwise what went wrong. */
    fun start(name: String, done: (String?) -> Unit) = handler.post {
        val problem = try {
            load(name)
        } catch (e: GeneralSecurityException) {
            "KeyUnavailable"
        } catch (e: IOException) {
            "StorageFailed"
        }
        if (problem == null) {
            radio.start()
            handler.removeCallbacks(ticker)
            handler.post(ticker)
        }
        main.post { done(problem) }
    }

    /**
     * Brings an account back from [file], or from the backup on this phone.
     * Call [start] next. [done] gets null if it worked.
     */
    fun recover(words: String, file: ByteArray?, done: (String?) -> Unit) = handler.post {
        val data = file ?: readBackup()
        val problem = when {
            isSetUp || node != null -> "AlreadySetUp"
            data == null -> "NoBackup"
            else -> try {
                node = MeshNode.recover(storageKey(), words, data) { System.currentTimeMillis() / 1000 }
                if (node == null) "WrongWords" else null
            } catch (e: GeneralSecurityException) {
                "KeyUnavailable"
            } catch (e: IOException) {
                "StorageFailed"
            }
        }
        main.post { done(problem) }
    }

    fun stop() = handler.post {
        handler.removeCallbacks(ticker)
        radio.stop()
    }

    fun command(json: String, done: (String) -> Unit) = handler.post {
        val reply = node?.let { run(it.command(json)) } ?: """{"error":"NotStarted"}"""
        main.post { done(reply) }
    }

    fun sendFile(json: String, file: ByteArray, done: (String) -> Unit) = handler.post {
        val reply = node?.let { run(it.command(json, file)) } ?: """{"error":"NotStarted"}"""
        main.post { done(reply) }
    }

    /** Gives null if the file is gone or the app is locked. */
    fun openFile(number: Long, done: (ByteArray?) -> Unit) = handler.post {
        val sealed = try {
            stored("file_$number").readFully()
        } catch (_: IOException) {
            null
        }
        val data = sealed?.let { node?.openFile(it) }
        main.post { done(data) }
    }

    fun deleteFile(number: Long) = handler.post { stored("file_$number").delete() }

    fun readLog(done: (String) -> Unit) = handler.post {
        val text = if (log.exists()) log.readText() else ""
        main.post { done(text) }
    }

    private fun load(name: String): String? {
        if (node != null) return null
        val saved = if (isSetUp) {
            // Only the last one may be missing. It holds other people's messages.
            listOf(stored("state").readFully(), stored("vault").readFully(), optional("bulk"))
        } else {
            emptyList()
        }
        // Never replace a file that cannot be read: it holds the only keys.
        node = MeshNode.open(storageKey(), saved, name) { System.currentTimeMillis() / 1000 } ?: return "Damaged"
        return null
    }

    private fun optional(name: String) = try {
        stored(name).readFully()
    } catch (_: IOException) {
        ByteArray(0)
    }

    private val ticker = object : Runnable {
        override fun run() {
            tick()
            handler.postDelayed(this, TICK_MS)
        }
    }

    private fun tick() {
        lastTick = SystemClock.elapsedRealtime()
        radio.tick()
        node?.let { run(it.tick(online())) }
    }

    private val waiting = ArrayDeque<Action>()
    private var running = false

    /**
     * Carries out actions in the order the engine gave them, and returns the
     * reply if there was one. A failed write can bring more actions in the
     * middle, and those must wait or messages would arrive scrambled.
     */
    private fun run(actions: List<Action>): String? {
        waiting.addAll(actions)
        if (running) return null
        running = true
        var reply: String? = null
        while (true) {
            when (val a = waiting.removeFirstOrNull() ?: break) {
                is Action.Save -> if (!save(stored(a.name), a.data)) {
                    // Sending now could reuse a key after a restart.
                    note("save_failed")
                    waiting.clear()
                    reply = """{"error":"StorageFailed"}"""
                }
                // Not worth stopping for: the next change tries again.
                is Action.SaveBackup -> if (!save(backup, a.data)) note("backup_failed")
                is Action.Write -> radio.write(a.link, a.chunk)
                is Action.Close -> radio.close(a.link)
                is Action.Http -> request(a)
                is Action.Wipe -> wipe()
                is Action.Event -> announce(a.json)
                is Action.Reply -> reply = a.json
            }
        }
        running = false
        return reply
    }

    private fun save(file: AtomicFile, data: ByteArray): Boolean {
        val out = try {
            file.startWrite()
        } catch (_: IOException) {
            return false
        }
        return try {
            out.write(data)
            file.finishWrite(out)
            true
        } catch (_: IOException) {
            file.failWrite(out)
            false
        }
    }

    /** The hardware key goes first: without it, leftovers on the flash chip cannot be read. */
    private fun wipe() {
        try {
            val keys = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
            keys.deleteEntry("mesh")
            keys.deleteEntry(Biometric.KEY)
        } catch (_: GeneralSecurityException) {
            // The files still go.
        }
        backup.delete()
        folder.deleteRecursively()
        folder.mkdirs()
        waiting.removeAll { it !is Action.Reply }
        node?.close()
        node = null
        handler.removeCallbacks(ticker)
        radio.stop()
        context.stopService(Intent(context, MeshService::class.java))
    }

    // ---- Internet ----

    private fun online(): Boolean {
        val networks = context.getSystemService(ConnectivityManager::class.java)
        val now = networks.getNetworkCapabilities(networks.activeNetwork) ?: return false
        return now.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
    }

    private fun request(a: Action.Http) {
        val asker = node
        web.execute {
            val answer = try {
                fetch(a)
            } catch (_: IOException) {
                null
            }
            // After a wipe, a new engine reuses the same numbers.
            handler.post { if (node === asker) asker?.let { run(it.answered(a.id, answer)) } }
        }
    }

    private fun fetch(a: Action.Http): ByteArray? {
        val c = URL(a.url).openConnection(if (a.tor) TOR else Proxy.NO_PROXY) as HttpURLConnection
        var keep = false
        try {
            c.requestMethod = a.method
            c.connectTimeout = 15_000
            c.readTimeout = if (a.url.endsWith("/w")) WAIT_MILLIS else 30_000
            c.instanceFollowRedirects = false
            c.useCaches = false
            // The usual one names the phone's model.
            c.setRequestProperty("User-Agent", "mesh")
            if (a.method != "GET") {
                c.doOutput = true
                c.setFixedLengthStreamingMode(a.body.size)
                c.outputStream.use { it.write(a.body) }
            }
            if (c.responseCode != 200) return null
            val out = ByteArrayOutputStream()
            val part = ByteArray(16 * 1024)
            c.inputStream.use {
                var n = it.read(part)
                while (n >= 0 && out.size() <= ANSWER_BYTES) {
                    out.write(part, 0, n)
                    n = it.read(part)
                }
            }
            // Read to its end, so the next request can use this connection.
            keep = !a.tor && out.size() <= ANSWER_BYTES
            return if (out.size() <= ANSWER_BYTES) out.toByteArray() else null
        } finally {
            if (!keep) c.disconnect()
        }
    }

    private fun announce(json: String) {
        val parsed = JSONObject(json)
        val type = parsed.getString("type")
        note("event_$type")
        val listener = onEvent
        if (listener != null) main.post { listener(json) }
        // Flutter keeps listening when the app is behind another one.
        val isHelp = type == "help" && parsed.optString("what") == "call"
        // What this person wrote on another device is no news.
        val isNews = type == "message" && !parsed.optBoolean("mine") || type == "name" && parsed.optString("what") == "asked"
        if ((isHelp || isNews || type == "locked_message") && !inFront()) onUnseen?.invoke(isHelp)
    }

    private fun inFront(): Boolean {
        val me = ActivityManager.RunningAppProcessInfo()
        ActivityManager.getMyMemoryState(me)
        return me.importance == ActivityManager.RunningAppProcessInfo.IMPORTANCE_FOREGROUND
    }

    // ---- Radio ----
    // Timers pause while the phone sleeps, but Bluetooth wakes it, so catch up.

    private fun awake(f: (MeshNode) -> List<Action>) {
        node?.let { run(f(it)) }
        if (SystemClock.elapsedRealtime() - lastTick > TICK_MS) tick()
    }

    override fun onLinkUp(link: Long, dialer: Boolean, maxChunk: Int) {
        note("link_up_${link}_${if (dialer) "dialed" else "answered"}_$maxChunk")
        awake { it.linkUp(link, dialer, maxChunk) }
    }

    override fun onChunk(link: Long, data: ByteArray) = awake { it.chunk(link, data) }

    override fun onLinkDown(link: Long) {
        note("link_down_$link")
        awake { it.linkDown(link) }
    }

    override fun onRadio(what: String) {
        note(what)
        val listener = onEvent ?: return
        main.post { listener(JSONObject(mapOf("type" to "radio", "what" to what, "id" to 0)).toString()) }
    }

    /** Times of radio events, to study locked phones. Holds no message text. */
    private fun note(what: String) {
        try {
            if (log.length() > LOG_BYTES) log.delete()
            log.appendText("${System.currentTimeMillis()} $what\n")
        } catch (_: IOException) {
            // The log is not worth stopping for.
        }
    }

    // ---- Key ----

    /** A random key, itself encrypted by one that never leaves the phone's secure hardware. */
    private fun storageKey(): ByteArray {
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        val wrapped = File(folder, "key")
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        if (wrapped.exists()) {
            val hardware = store.getKey("mesh", null) as? SecretKey ?: throw GeneralSecurityException("gone")
            val raw = wrapped.readBytes()
            cipher.init(Cipher.DECRYPT_MODE, hardware, GCMParameterSpec(128, raw, 0, 12))
            return cipher.doFinal(raw, 12, raw.size - 12)
        }
        if (isSetUp) throw GeneralSecurityException("state without key")
        val maker = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
        maker.init(
            KeyGenParameterSpec.Builder("mesh", KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256)
                .build()
        )
        cipher.init(Cipher.ENCRYPT_MODE, maker.generateKey())
        val key = ByteArray(32).also { SecureRandom().nextBytes(it) }
        val out = AtomicFile(wrapped)
        val stream = out.startWrite()
        stream.write(cipher.iv + cipher.doFinal(key))
        out.finishWrite(stream)
        return key
    }

    init {
        System.loadLibrary("mesh_node")
    }
}
