package dev.meshchat.mesh_ble

import android.annotation.SuppressLint
import android.bluetooth.*
import android.bluetooth.le.*
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.Build
import android.os.Handler
import android.os.ParcelUuid
import android.os.SystemClock
import java.util.UUID

/** These must match `MeshRadio.swift`. */
internal object MeshUuids {
    val SERVICE: UUID = UUID.fromString("7c0e4b52-5d0f-4f0e-9a3c-3f6a8b21d9e4")
    /** The phone that dialled writes here. */
    val INBOX: UUID = UUID.fromString("7c0e4b53-5d0f-4f0e-9a3c-3f6a8b21d9e4")
    /** The phone that answered notifies here. */
    val OUTBOX: UUID = UUID.fromString("7c0e4b54-5d0f-4f0e-9a3c-3f6a8b21d9e4")
    /** Fixed by the Bluetooth standard: turns notifications on. */
    val NOTIFY_SWITCH: UUID = UUID.fromString("00002902-0000-1000-8000-00805f9b34fb")
}

/**
 * Finds nearby phones and keeps connections to them. It carries bytes and
 * knows nothing about messages. Everything runs on [handler]'s thread.
 *
 * Every phone advertises, scans, dials and answers. The engine drops the
 * spare link when two phones dial each other.
 */
@SuppressLint("MissingPermission") // MeshBlePlugin checks before starting.
internal class MeshRadio(
    private val context: Context,
    private val handler: Handler,
    private val listener: Listener,
) {
    interface Listener {
        fun onLinkUp(link: Long, dialer: Boolean, maxChunk: Int)
        fun onChunk(link: Long, data: ByteArray)
        fun onLinkDown(link: Long)
        fun onRadio(what: String)
    }

    private companion object {
        const val MAX_DIALS = 4
        const val DIAL_TIMEOUT_MS = 20_000L
        const val RETRY_MS = 30_000L
        /** After the engine closed a link, which is mostly for being a duplicate. */
        const val AFTER_CLOSE_MS = 10 * 60_000L
        /** Android quietly weakens scans that run for long, so start afresh. */
        const val RESCAN_MS = 8 * 60_000L
        const val MAX_QUEUED_BYTES = 256 * 1024
        /** The most one characteristic may hold, whatever the connection allows. */
        const val MAX_VALUE = 512
        const val DEFAULT_MTU = 23
    }

    private class Line(val id: Long, val device: BluetoothDevice, val gatt: BluetoothGatt?) {
        val queue = ArrayDeque<ByteArray>()
        var queued = 0
        var busy = false
    }

    private val manager = context.getSystemService(BluetoothManager::class.java)
    private val adapter: BluetoothAdapter? = manager?.adapter
    private val lines = mutableMapOf<Long, Line>()
    private val dialing = mutableMapOf<String, BluetoothGatt>()
    private val notBefore = mutableMapOf<String, Long>()
    /** Packet size agreed with phones that dialled us. */
    private val mtus = mutableMapOf<String, Int>()
    private var server: BluetoothGattServer? = null
    private var outbox: BluetoothGattCharacteristic? = null
    private var nextLink = 1L
    private var running = false
    private var scanStarted = 0L

    private val switch = object : BroadcastReceiver() {
        override fun onReceive(c: Context, i: Intent) {
            when (i.getIntExtra(BluetoothAdapter.EXTRA_STATE, -1)) {
                BluetoothAdapter.STATE_ON -> powerUp()
                BluetoothAdapter.STATE_TURNING_OFF, BluetoothAdapter.STATE_OFF -> powerDown("off")
            }
        }
    }

    fun start() {
        if (running) return
        running = true
        // Android sends this one itself, so no other app needs access.
        val filter = IntentFilter(BluetoothAdapter.ACTION_STATE_CHANGED)
        if (Build.VERSION.SDK_INT >= 33) {
            context.registerReceiver(switch, filter, null, handler, Context.RECEIVER_NOT_EXPORTED)
        } else {
            context.registerReceiver(switch, filter, null, handler)
        }
        when {
            adapter == null -> listener.onRadio("unsupported")
            adapter.isEnabled -> powerUp()
            else -> listener.onRadio("off")
        }
    }

    fun stop() {
        if (!running) return
        running = false
        context.unregisterReceiver(switch)
        powerDown("stopped")
    }

    /** Call every few seconds. */
    fun tick() {
        val now = SystemClock.elapsedRealtime()
        notBefore.values.removeAll { it <= now }
        if (running && server != null && now - scanStarted > RESCAN_MS) {
            stopScan()
            scan()
        }
    }

    fun write(link: Long, chunk: ByteArray) {
        val line = lines[link] ?: return
        if (line.queued + chunk.size > MAX_QUEUED_BYTES) {
            // The other phone has stopped reading.
            drop(line)
            return
        }
        line.queue.addLast(chunk)
        line.queued += chunk.size
        pump(line)
    }

    /** Hangs up because the engine asked. Reports nothing back. */
    fun close(link: Long) {
        val line = lines.remove(link) ?: return
        notBefore[line.device.address] = SystemClock.elapsedRealtime() + AFTER_CLOSE_MS
        line.gatt?.let { it.disconnect(); it.close() } ?: server?.cancelConnection(line.device)
    }

    // ---- Power ----

    private fun powerUp() {
        if (!running || server != null) return
        val s = manager?.openGattServer(context, serverEvents)
        if (s == null) {
            listener.onRadio("server_failed")
            return
        }
        server = s
        val inbox = BluetoothGattCharacteristic(
            MeshUuids.INBOX,
            BluetoothGattCharacteristic.PROPERTY_WRITE_NO_RESPONSE,
            BluetoothGattCharacteristic.PERMISSION_WRITE,
        )
        val out = BluetoothGattCharacteristic(MeshUuids.OUTBOX, BluetoothGattCharacteristic.PROPERTY_NOTIFY, 0)
        out.addDescriptor(
            BluetoothGattDescriptor(
                MeshUuids.NOTIFY_SWITCH,
                BluetoothGattDescriptor.PERMISSION_READ or BluetoothGattDescriptor.PERMISSION_WRITE,
            )
        )
        outbox = out
        val service = BluetoothGattService(MeshUuids.SERVICE, BluetoothGattService.SERVICE_TYPE_PRIMARY)
        service.addCharacteristic(inbox)
        service.addCharacteristic(out)
        s.addService(service) // Advertising starts once this is confirmed.
        scan()
        listener.onRadio("on")
    }

    private fun powerDown(why: String) {
        try {
            stopScan()
            adapter?.bluetoothLeAdvertiser?.stopAdvertising(advertiseEvents)
        } catch (_: IllegalStateException) {
            // Bluetooth is already off.
        }
        dialing.values.forEach { it.close() }
        dialing.clear()
        mtus.clear()
        lines.values.toList().forEach { drop(it) }
        server?.close()
        server = null
        listener.onRadio(why)
    }

    // ---- Being found ----

    private fun advertise() {
        val advertiser = adapter?.bluetoothLeAdvertiser
        if (advertiser == null) {
            listener.onRadio("cannot_advertise")
            return
        }
        val settings = AdvertiseSettings.Builder()
            .setAdvertiseMode(AdvertiseSettings.ADVERTISE_MODE_BALANCED)
            .setTxPowerLevel(AdvertiseSettings.ADVERTISE_TX_POWER_HIGH)
            .setConnectable(true)
            .build()
        // Only the service id. A name or a fixed value would identify the phone.
        val data = AdvertiseData.Builder().addServiceUuid(ParcelUuid(MeshUuids.SERVICE)).build()
        advertiser.startAdvertising(settings, data, advertiseEvents)
    }

    private val advertiseEvents = object : AdvertiseCallback() {
        override fun onStartSuccess(s: AdvertiseSettings) = post { listener.onRadio("advertising") }
        override fun onStartFailure(code: Int) = post { listener.onRadio("advertise_failed_$code") }
    }

    // ---- Finding others ----

    private fun scan() {
        val scanner = adapter?.bluetoothLeScanner ?: return
        scanStarted = SystemClock.elapsedRealtime()
        // Android stops scans without a filter when the screen is off.
        val filter = ScanFilter.Builder().setServiceUuid(ParcelUuid(MeshUuids.SERVICE)).build()
        val settings = ScanSettings.Builder().setScanMode(ScanSettings.SCAN_MODE_LOW_POWER).build()
        scanner.startScan(listOf(filter), settings, scanEvents)
    }

    private fun stopScan() {
        adapter?.bluetoothLeScanner?.stopScan(scanEvents)
    }

    private val scanEvents = object : ScanCallback() {
        override fun onScanResult(type: Int, r: ScanResult) = post { dial(r.device) }
        override fun onScanFailed(code: Int) = post { listener.onRadio("scan_failed_$code") }
    }

    private fun dial(device: BluetoothDevice) {
        val a = device.address
        val now = SystemClock.elapsedRealtime()
        if (!running || server == null || a in dialing || now < (notBefore[a] ?: 0)) return
        if (lines.values.any { it.device.address == a }) return
        if (dialing.size + lines.values.count { it.gatt != null } >= MAX_DIALS) return
        notBefore[a] = now + RETRY_MS
        listener.onRadio("dialing")
        val gatt = device.connectGatt(
            context, false, dialEvents, BluetoothDevice.TRANSPORT_LE, BluetoothDevice.PHY_LE_1M_MASK, handler,
        ) ?: return
        dialing[a] = gatt
        handler.postDelayed({ if (dialing[a] === gatt) hangUp(gatt, "dial_timeout") }, DIAL_TIMEOUT_MS)
    }

    private fun lineOf(g: BluetoothGatt) = lines.values.find { it.gatt === g }

    /** Ends a call that failed or that the other phone ended. */
    private fun hangUp(g: BluetoothGatt, why: String) {
        listener.onRadio(why)
        val line = lineOf(g)
        if (line != null) {
            drop(line)
        } else {
            if (dialing[g.device.address] === g) dialing.remove(g.device.address)
            g.disconnect()
            g.close()
        }
    }

    /** These already arrive on [handler], which was passed to `connectGatt`. */
    private val dialEvents = object : BluetoothGattCallback() {
        private val mtu = mutableMapOf<BluetoothGatt, Int>()

        override fun onConnectionStateChange(g: BluetoothGatt, status: Int, state: Int) {
            if (state == BluetoothProfile.STATE_CONNECTED && status == BluetoothGatt.GATT_SUCCESS) {
                if (!g.requestMtu(517)) g.discoverServices()
            } else {
                mtu.remove(g)
                hangUp(g, "hung_up_$status")
            }
        }

        override fun onMtuChanged(g: BluetoothGatt, size: Int, status: Int) {
            val first = g !in mtu
            mtu[g] = if (status == BluetoothGatt.GATT_SUCCESS) size else DEFAULT_MTU
            if (first && lineOf(g) == null) g.discoverServices()
        }

        override fun onServicesDiscovered(g: BluetoothGatt, status: Int) {
            val out = g.getService(MeshUuids.SERVICE)?.getCharacteristic(MeshUuids.OUTBOX)
            val switch = out?.getDescriptor(MeshUuids.NOTIFY_SWITCH)
            if (switch == null || !g.setCharacteristicNotification(out, true)) return hangUp(g, "no_service")
            val on = BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE
            if (Build.VERSION.SDK_INT >= 33) {
                g.writeDescriptor(switch, on)
            } else {
                @Suppress("DEPRECATION")
                switch.value = on
                @Suppress("DEPRECATION")
                g.writeDescriptor(switch)
            }
        }

        override fun onDescriptorWrite(g: BluetoothGatt, d: BluetoothGattDescriptor, status: Int) {
            if (status != BluetoothGatt.GATT_SUCCESS) return hangUp(g, "subscribe_failed_$status")
            if (dialing[g.device.address] !== g) return
            dialing.remove(g.device.address)
            val line = Line(nextLink++, g.device, g)
            lines[line.id] = line
            listener.onLinkUp(line.id, true, room(mtu[g] ?: DEFAULT_MTU))
        }

        override fun onCharacteristicWrite(g: BluetoothGatt, c: BluetoothGattCharacteristic, status: Int) {
            lineOf(g)?.let { sent(it, status) }
        }

        override fun onCharacteristicChanged(g: BluetoothGatt, c: BluetoothGattCharacteristic, value: ByteArray) {
            lineOf(g)?.let { listener.onChunk(it.id, value) }
        }

        @Deprecated("Android 12 and older call this one")
        override fun onCharacteristicChanged(g: BluetoothGatt, c: BluetoothGattCharacteristic) {
            @Suppress("DEPRECATION")
            if (Build.VERSION.SDK_INT < 33) lineOf(g)?.let { listener.onChunk(it.id, c.value.copyOf()) }
        }
    }

    // ---- Answering ----

    private fun answered(d: BluetoothDevice) = lines.values.find { it.gatt == null && it.device.address == d.address }

    /** These arrive on Bluetooth's own threads. */
    private val serverEvents = object : BluetoothGattServerCallback() {
        override fun onServiceAdded(status: Int, service: BluetoothGattService) = post {
            if (status == BluetoothGatt.GATT_SUCCESS) advertise() else listener.onRadio("service_failed_$status")
        }

        override fun onConnectionStateChange(d: BluetoothDevice, status: Int, state: Int) = post {
            if (state == BluetoothProfile.STATE_DISCONNECTED) {
                mtus.remove(d.address)
                answered(d)?.let { drop(it) }
            }
        }

        override fun onMtuChanged(d: BluetoothDevice, mtu: Int) = post { mtus[d.address] = mtu }

        override fun onDescriptorWriteRequest(
            d: BluetoothDevice, id: Int, desc: BluetoothGattDescriptor,
            prepared: Boolean, reply: Boolean, offset: Int, value: ByteArray,
        ) = post {
            if (reply) server?.sendResponse(d, id, BluetoothGatt.GATT_SUCCESS, 0, null)
            val on = value.contentEquals(BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE)
            val line = answered(d)
            if (on && line == null) {
                val new = Line(nextLink++, d, null)
                lines[new.id] = new
                listener.onLinkUp(new.id, false, room(mtus[d.address] ?: DEFAULT_MTU))
            } else if (!on && line != null) {
                drop(line)
            }
        }

        override fun onDescriptorReadRequest(d: BluetoothDevice, id: Int, offset: Int, desc: BluetoothGattDescriptor) =
            post {
                val v = if (answered(d) != null) {
                    BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE
                } else {
                    BluetoothGattDescriptor.DISABLE_NOTIFICATION_VALUE
                }
                server?.sendResponse(d, id, BluetoothGatt.GATT_SUCCESS, 0, v)
            }

        override fun onCharacteristicWriteRequest(
            d: BluetoothDevice, id: Int, c: BluetoothGattCharacteristic,
            prepared: Boolean, reply: Boolean, offset: Int, value: ByteArray,
        ) = post {
            if (reply) server?.sendResponse(d, id, BluetoothGatt.GATT_SUCCESS, 0, null)
            answered(d)?.let { listener.onChunk(it.id, value) }
        }

        override fun onNotificationSent(d: BluetoothDevice, status: Int) = post { answered(d)?.let { sent(it, status) } }
    }

    // ---- Writing ----
    // Android loses a write that starts before the last one was confirmed.

    private fun pump(line: Line) {
        if (line.busy) return
        val chunk = line.queue.firstOrNull() ?: return
        line.busy = true
        if (!put(line, chunk)) drop(line)
    }

    @Suppress("DEPRECATION") // The newer calls need Android 13.
    private fun put(line: Line, chunk: ByteArray): Boolean {
        val g = line.gatt
        if (g != null) {
            val c = g.getService(MeshUuids.SERVICE)?.getCharacteristic(MeshUuids.INBOX) ?: return false
            val type = BluetoothGattCharacteristic.WRITE_TYPE_NO_RESPONSE
            if (Build.VERSION.SDK_INT >= 33) {
                return g.writeCharacteristic(c, chunk, type) == BluetoothStatusCodes.SUCCESS
            }
            c.writeType = type
            c.value = chunk
            return g.writeCharacteristic(c)
        }
        val s = server ?: return false
        val c = outbox ?: return false
        if (Build.VERSION.SDK_INT >= 33) {
            return s.notifyCharacteristicChanged(line.device, c, false, chunk) == BluetoothStatusCodes.SUCCESS
        }
        c.value = chunk
        return s.notifyCharacteristicChanged(line.device, c, false)
    }

    private fun sent(line: Line, status: Int) {
        if (status != BluetoothGatt.GATT_SUCCESS) return drop(line)
        line.queue.removeFirstOrNull()?.let { line.queued -= it.size }
        line.busy = false
        pump(line)
    }

    /** Ends a link and tells the engine. */
    private fun drop(line: Line) {
        if (lines.remove(line.id) == null) return
        line.gatt?.let { it.disconnect(); it.close() } ?: server?.cancelConnection(line.device)
        listener.onLinkDown(line.id)
    }

    private fun room(mtu: Int) = minOf(mtu - 3, MAX_VALUE)

    private fun post(f: () -> Unit) {
        handler.post(f)
    }
}
