package dev.meshchat.mesh_ble

import java.nio.ByteBuffer

/** The Rust engine. Its functions are in `node/src/ffi.rs`. */
internal object MeshNative {
    @JvmStatic external fun open(key: ByteArray, files: ByteArray, name: ByteArray, now: Long): Long
    @JvmStatic external fun recover(key: ByteArray, words: ByteArray, file: ByteArray, now: Long): Long
    @JvmStatic external fun call(handle: Long, op: Int, link: Long, now: Long, data: ByteArray): ByteArray
    @JvmStatic external fun close(handle: Long)
    @JvmStatic external fun writeOut(data: ByteArray): ByteArray
}

internal sealed interface Action {
    /** [name] is the file to replace, such as `state`. */
    class Save(val name: String, val data: ByteArray) : Action
    /** The sealed account, for a place that the phone backs up. */
    class SaveBackup(val data: ByteArray) : Action
    class Http(val id: Long, val method: String, val url: String, val body: ByteArray, val tor: Boolean) : Action
    object Wipe : Action
    class Write(val link: Long, val chunk: ByteArray) : Action
    class Close(val link: Long) : Action
    class Event(val json: String) : Action
    class Reply(val json: String) : Action
}

/** One engine. Call it from a single thread. */
internal class MeshNode private constructor(private val handle: Long, private val now: () -> Long) {
    companion object {
        val FILES = listOf("state", "vault", "bulk")

        /** No [files] makes a new identity. Null means they could not be read. */
        fun open(key: ByteArray, files: List<ByteArray>, name: String, now: () -> Long): MeshNode? {
            val packed = if (files.isEmpty()) ByteArray(0) else sized(files[0]) + sized(files[1]) + files[2]
            val h = MeshNative.open(key, packed, name.toByteArray(), now())
            return if (h == 0L) null else MeshNode(h, now)
        }

        /** Null if the words do not open this backup. */
        fun recover(key: ByteArray, words: String, file: ByteArray, now: () -> Long): MeshNode? {
            val h = MeshNative.recover(key, words.toByteArray(), file, now())
            return if (h == 0L) null else MeshNode(h, now)
        }

        /** Text of a voice note, as JSON. Takes seconds, so not on the main thread. */
        fun writeOut(json: String, note: ByteArray) =
            MeshNative.writeOut(sized(json.toByteArray()) + note).decodeToString()

        private fun sized(b: ByteArray) = ByteBuffer.allocate(4 + b.size).putInt(b.size).put(b).array()
    }

    fun linkUp(link: Long, dialer: Boolean, maxChunk: Int) =
        call(1, link, byteArrayOf(if (dialer) 1 else 0, (maxChunk shr 8).toByte(), maxChunk.toByte()))

    fun chunk(link: Long, data: ByteArray) = call(2, link, data)
    fun linkDown(link: Long) = call(3, link)
    fun tick(online: Boolean) = call(4, if (online) 1 else 0)
    fun command(json: String) = call(5, data = json.toByteArray())
    fun command(json: String, file: ByteArray) = call(8, data = sized(json.toByteArray()) + file)

    /** [answer] is null if the request failed. */
    fun answered(id: Long, answer: ByteArray?) =
        call(6, id, if (answer == null) byteArrayOf(0) else byteArrayOf(1) + answer)

    /** Null while the PIN has not been entered. */
    fun openFile(sealed: ByteArray): ByteArray? {
        val b = ByteBuffer.wrap(MeshNative.call(handle, 7, 0, now(), sealed))
        if (b.remaining() < 13) return null
        b.position(13)
        return ByteArray(b.remaining()).also { b.get(it) }
    }

    fun close() = MeshNative.close(handle)

    private fun call(op: Int, link: Long = 0, data: ByteArray = ByteArray(0)): List<Action> {
        val b = ByteBuffer.wrap(MeshNative.call(handle, op, link, now(), data))
        val out = mutableListOf<Action>()
        while (b.hasRemaining()) {
            val kind = b.get().toInt()
            val id = b.getLong()
            val body = ByteArray(b.getInt()).also { b.get(it) }
            out += when (kind) {
                1, 6, 7 -> Action.Save(FILES[if (kind == 1) 0 else kind - 5], body)
                2 -> Action.Write(id, body)
                3 -> Action.Close(id)
                4 -> Action.Event(body.decodeToString())
                5 -> Action.Reply(body.decodeToString())
                8 -> Action.Save("file_$id", body)
                9, 13 -> {
                    val r = ByteBuffer.wrap(body)
                    val method = ByteArray(r.get().toInt()).also { r.get(it) }.decodeToString()
                    val url = ByteArray(r.getShort().toInt() and 0xFFFF).also { r.get(it) }.decodeToString()
                    Action.Http(id, method, url, ByteArray(r.remaining()).also { r.get(it) }, kind == 13)
                }
                10 -> Action.Wipe
                12 -> Action.SaveBackup(body)
                else -> error("unknown action $kind")
            }
        }
        return out
    }
}
